import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { RelayDatabase } from '../database';
import { HttpFault } from '../auth';
import { unitsPerYuan, type Billing } from './billing';

/** nekodot's own Alibaba Cloud Agent Sandbox account, for sandboxes charged to a balance. */
export interface HostedSandboxAccount {
  apiKey: string;
  region: string;
}

interface SandboxRow {
  sandbox_id: string;
  user_id: string;
  charged_until: number;
}

const template = 'code-interpreter-v1';
const activeSeconds = 86400;

/**
 * Sandboxes in nekodot's Agent Sandbox account for an account's balance. The app runs the
 * same steps as with its own key: it asks the Relay to create, look up, resume and delete a
 * sandbox (E2B-compatible paths under /api/hosted), and runs commands in it directly with the
 * sandbox's own envd token. Every minute the Relay charges the time each one ran and pauses
 * those of an account whose balance is used up.
 */
export class HostedSandboxes {
  private timer?: NodeJS.Timeout;
  constructor(
    private readonly database: RelayDatabase,
    private readonly billing: Billing,
    private readonly account: HostedSandboxAccount,
  ) {
    database.db.exec(
      'CREATE TABLE IF NOT EXISTS hosted_sandboxes(sandbox_id TEXT PRIMARY KEY,user_id TEXT NOT NULL,created_at INTEGER NOT NULL,charged_until INTEGER NOT NULL,deleted INTEGER NOT NULL DEFAULT 0);',
    );
  }

  private async upstream(method: string, path: string, body?: object) {
    const response = await fetch(
      `https://api.${this.account.region}.sandbox.aliyuncs.com/${path}`,
      {
        method,
        headers: {
          'X-API-Key': this.account.apiKey,
          ...(body ? { 'Content-Type': 'application/json' } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
        signal: AbortSignal.timeout(60_000),
      },
    ).catch(() => {
      throw new HttpFault('unavailable', 'Agent Sandbox is unreachable', 502);
    });
    const text = await response.text();
    if (!response.ok) {
      let message = 'HTTP ' + response.status;
      try {
        message = String((JSON.parse(text) as { message?: string }).message ?? message);
      } catch {
        // Not JSON: the status says enough.
      }
      throw new HttpFault(
        response.status === 404 ? 'not_found' : 'unavailable',
        'Agent Sandbox: ' + message,
        response.status === 404 ? 404 : 502,
      );
    }
    return text ? (JSON.parse(text) as Record<string, unknown>) : {};
  }

  private owned(userId: string, sandboxId: string) {
    const row = this.database.db
      .prepare('SELECT * FROM hosted_sandboxes WHERE sandbox_id=? AND user_id=? AND deleted=0')
      .get(sandboxId, userId) as SandboxRow | undefined;
    if (!row) throw new HttpFault('not_found', 'Sandbox not found', 404);
    return row;
  }

  private funded(userId: string) {
    if (this.billing.balance(userId) <= 0)
      throw new HttpFault(
        'payment_required',
        'nekodot balance is used up; top up to continue',
        402,
      );
  }

  register(
    app: FastifyInstance,
    authenticate: (request: FastifyRequest) => Promise<{ user_id: string }>,
  ) {
    app.post('/api/hosted/sandboxes', async (request) => {
      const user = await authenticate(request);
      this.funded(user.user_id);
      const sandbox = await this.upstream('POST', 'sandboxes', {
        templateID: template,
        timeout: activeSeconds,
        autoPause: true,
        secure: true,
        metadata: { app: 'nekodot', account: user.user_id },
      });
      this.database.db
        .prepare('INSERT INTO hosted_sandboxes VALUES(?,?,?,?,0)')
        .run(String(sandbox.sandboxID), user.user_id, Date.now(), Date.now());
      return sandbox;
    });
    app.get<{ Params: { id: string } }>('/api/hosted/sandboxes/:id', async (request) => {
      const user = await authenticate(request);
      this.owned(user.user_id, request.params.id);
      return this.upstream('GET', 'sandboxes/' + request.params.id);
    });
    app.post<{ Params: { id: string } }>('/api/hosted/sandboxes/:id/connect', async (request) => {
      const user = await authenticate(request);
      this.owned(user.user_id, request.params.id);
      this.funded(user.user_id);
      return this.upstream('POST', `sandboxes/${request.params.id}/connect`, {
        timeout: activeSeconds,
      });
    });
    app.delete<{ Params: { id: string } }>('/api/hosted/sandboxes/:id', async (request) => {
      const user = await authenticate(request);
      const row = this.owned(user.user_id, request.params.id);
      await this.upstream('DELETE', 'sandboxes/' + request.params.id).catch((error: unknown) => {
        if (!(error instanceof HttpFault && error.status === 404)) throw error;
      });
      this.charge(row, Date.now());
      this.database.db
        .prepare('UPDATE hosted_sandboxes SET deleted=1 WHERE sandbox_id=?')
        .run(row.sandbox_id);
      return {};
    });
    this.timer = setInterval(() => void this.meter(), 60_000);
    app.addHook('onClose', () => clearInterval(this.timer));
  }

  /** Charges the time since the last charge, by the minute, and moves the mark forward. */
  private charge(row: SandboxRow, now: number) {
    const minutes = Math.floor((now - row.charged_until) / 60_000);
    if (minutes <= 0) return;
    this.billing.charge(
      row.user_id,
      Math.ceil((minutes * this.billing.prices.sandbox * unitsPerYuan) / 60),
      'sandbox',
      { sandboxId: row.sandbox_id, minutes },
    );
    this.database.db
      .prepare('UPDATE hosted_sandboxes SET charged_until=? WHERE sandbox_id=?')
      .run(row.charged_until + minutes * 60_000, row.sandbox_id);
  }

  async meter(now = Date.now()) {
    const rows = this.database.db
      .prepare('SELECT * FROM hosted_sandboxes WHERE deleted=0')
      .all() as unknown as SandboxRow[];
    for (const row of rows) {
      try {
        const state = await this.upstream('GET', 'sandboxes/' + row.sandbox_id).catch(
          (error: unknown) => {
            if (error instanceof HttpFault && error.status === 404) return undefined;
            throw error;
          },
        );
        if (!state) {
          this.database.db
            .prepare('UPDATE hosted_sandboxes SET deleted=1 WHERE sandbox_id=?')
            .run(row.sandbox_id);
          continue;
        }
        if (state.state !== 'running') {
          // Paused time is not charged.
          this.database.db
            .prepare('UPDATE hosted_sandboxes SET charged_until=? WHERE sandbox_id=?')
            .run(now, row.sandbox_id);
          continue;
        }
        this.charge(row, now);
        if (this.billing.balance(row.user_id) <= 0)
          await this.upstream('POST', `sandboxes/${row.sandbox_id}/pause`);
      } catch {
        // Tried again in a minute.
      }
    }
  }
}

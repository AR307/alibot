import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { Readable } from 'node:stream';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import type { RelayDatabase } from '../database';
import { HttpFault } from '../auth';
import type { AlipayPayments, PayChannel } from './alipay';
import type { HostedSandboxAccount } from './sandboxes';

/** Balances and charges are kept in units of 0.00001 yuan. */
export const unitsPerYuan = 100_000;

export const pricesSchema = z.strictObject({
  /** The top-up amounts offered, in whole yuan. */
  topups: z.array(z.number().int().positive()).min(1),
  /** Hosted Model Studio models, in yuan per million tokens. */
  models: z.record(
    z.string(),
    z.strictObject({ input: z.number().nonnegative(), output: z.number().nonnegative() }),
  ),
  /** Hosted web search, in yuan per call. */
  search: z.number().nonnegative(),
  /** Hosted sandboxes, in yuan per hour. */
  sandbox: z.number().nonnegative(),
});
export type Prices = z.infer<typeof pricesSchema>;

export interface BillingOptions {
  prices: Prices;
  alipay: AlipayPayments;
  /** nekodot's own Model Studio key, for hosted models and search. */
  dashscopeKey: string;
  /** nekodot's own Agent Sandbox account, for hosted sandboxes. */
  sandbox: HostedSandboxAccount;
}

const dashscope = 'https://dashscope.aliyuncs.com';
const orderMinutes = 15;
type Kind = 'topup' | 'model' | 'search' | 'sandbox';
interface OrderRow {
  order_id: string;
  user_id: string;
  amount: number;
  status: 'pending' | 'paid' | 'closed';
  expires_at: number;
}
const usageSchema = z.looseObject({
  prompt_tokens: z.number().int().nonnegative(),
  completion_tokens: z.number().int().nonnegative(),
});
const hash = (token: string) => createHash('sha256').update(token).digest('hex');

/** An OpenAI-style error, which Hermes shows to the user as the provider's words. */
function modelError(reply: FastifyReply, status: number, code: string, message: string) {
  return reply.code(status).send({ error: { message, type: code, code } });
}

/**
 * What nekodot charges for: a prepaid balance topped up with Alipay, spent on hosted Model
 * Studio models (per token), hosted web search (per call) and hosted sandboxes (per minute).
 */
export class Billing {
  constructor(
    private readonly database: RelayDatabase,
    private readonly options: BillingOptions,
  ) {
    database.db.exec(`
      CREATE TABLE IF NOT EXISTS billing_orders(order_id TEXT PRIMARY KEY,user_id TEXT NOT NULL,amount INTEGER NOT NULL,channel TEXT NOT NULL,status TEXT NOT NULL,trade_no TEXT,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS billing_ledger(entry_id TEXT PRIMARY KEY,user_id TEXT NOT NULL,amount INTEGER NOT NULL,kind TEXT NOT NULL,detail TEXT NOT NULL,at INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS billing_ledger_user ON billing_ledger(user_id,at);
      CREATE TABLE IF NOT EXISTS hosted_tokens(token_hash TEXT PRIMARY KEY,user_id TEXT NOT NULL,node_id TEXT UNIQUE NOT NULL);`);
  }

  get prices() {
    return this.options.prices;
  }

  balance(userId: string): number {
    const row = this.database.db
      .prepare('SELECT COALESCE(SUM(amount),0) AS total FROM billing_ledger WHERE user_id=?')
      .get(userId) as { total: number };
    return row.total;
  }

  /** Takes [units] from the balance; it may go below zero by the cost of the last use. */
  charge(userId: string, units: number, kind: Exclude<Kind, 'topup'>, detail: object) {
    if (units <= 0) return;
    this.database.db
      .prepare('INSERT INTO billing_ledger VALUES(?,?,?,?,?,?)')
      .run(randomUUID(), userId, -units, kind, JSON.stringify(detail), Date.now());
  }

  /** Credits a paid order once, however many times Alipay or the app report it. */
  private credit(order: OrderRow, tradeNo: string) {
    this.database.db.exec('BEGIN');
    try {
      const changed = this.database.db
        .prepare(
          "UPDATE billing_orders SET status='paid',trade_no=? WHERE order_id=? AND status!='paid'",
        )
        .run(tradeNo, order.order_id);
      if (changed.changes)
        this.database.db
          .prepare('INSERT INTO billing_ledger VALUES(?,?,?,?,?,?)')
          .run(
            'topup:' + order.order_id,
            order.user_id,
            order.amount * unitsPerYuan,
            'topup',
            JSON.stringify({ orderId: order.order_id, tradeNo }),
            Date.now(),
          );
      this.database.db.exec('COMMIT');
    } catch (error) {
      this.database.db.exec('ROLLBACK');
      throw error;
    }
  }

  private order(orderId: string) {
    return this.database.db
      .prepare('SELECT * FROM billing_orders WHERE order_id=?')
      .get(orderId) as OrderRow | undefined;
  }

  /** Asks Alipay how a pending order stands and records what it says. */
  private async settle(order: OrderRow) {
    if (order.status !== 'pending') return order.status;
    const payment = await this.options.alipay.state(order.order_id);
    if (payment.state === 'paid' && payment.amount === order.amount) {
      this.credit(order, payment.tradeNo);
      return 'paid';
    }
    if (
      payment.state === 'closed' ||
      (payment.state === 'missing' && Date.now() > order.expires_at + 60_000)
    ) {
      this.database.db
        .prepare("UPDATE billing_orders SET status='closed' WHERE order_id=? AND status='pending'")
        .run(order.order_id);
      return 'closed';
    }
    return 'pending';
  }

  /** The account a hosted-service token belongs to; the node it was made for must still be paired. */
  private hostedOwner(request: FastifyRequest) {
    const token = request.headers.authorization?.replace(/^Bearer /, '') ?? '';
    const row = this.database.db
      .prepare('SELECT user_id,node_id FROM hosted_tokens WHERE token_hash=?')
      .get(hash(token)) as { user_id: string; node_id: string } | undefined;
    return row && this.database.owns(row.user_id, row.node_id) ? row.user_id : undefined;
  }

  register(
    app: FastifyInstance,
    authenticate: (request: FastifyRequest) => Promise<{ user_id: string }>,
  ) {
    app.get('/api/billing', async (request) => {
      const user = await authenticate(request);
      const entries = this.database.db
        .prepare(
          'SELECT amount,kind,detail,at FROM billing_ledger WHERE user_id=? ORDER BY at DESC LIMIT 50',
        )
        .all(user.user_id) as { amount: number; kind: Kind; detail: string; at: number }[];
      return {
        balance: this.balance(user.user_id),
        unitsPerYuan,
        topups: this.prices.topups,
        models: Object.keys(this.prices.models),
        entries: entries.map((entry) => ({
          ...entry,
          detail: JSON.parse(entry.detail) as unknown,
        })),
      };
    });

    const orderSchema = z.strictObject({
      amount: z.number().int().positive(),
      channel: z.enum(['page', 'app']),
    });
    app.post('/api/billing/orders', async (request) => {
      const user = await authenticate(request);
      const parsed = orderSchema.safeParse(request.body);
      if (!parsed.success || !this.prices.topups.includes(parsed.data.amount))
        throw new HttpFault('invalid_request', 'Choose one of the offered amounts', 400);
      const orderId = randomUUID().replaceAll('-', '');
      const expiresAt = Date.now() + orderMinutes * 60_000;
      this.database.db
        .prepare('INSERT INTO billing_orders VALUES(?,?,?,?,?,NULL,?,?)')
        .run(
          orderId,
          user.user_id,
          parsed.data.amount,
          parsed.data.channel,
          'pending',
          Date.now(),
          expiresAt,
        );
      const pay = this.options.alipay.create({
        outTradeNo: orderId,
        amount: parsed.data.amount,
        subject: 'nekodot 余额充值 ' + parsed.data.amount + ' 元',
        channel: parsed.data.channel as PayChannel,
        expiresAt: new Date(expiresAt),
      });
      return { orderId, pay };
    });

    app.get<{ Params: { orderId: string } }>('/api/billing/orders/:orderId', async (request) => {
      const user = await authenticate(request);
      const order = this.order(request.params.orderId);
      if (!order || order.user_id !== user.user_id)
        throw new HttpFault('not_found', 'Order not found', 404);
      return { status: await this.settle(order), balance: this.balance(user.user_id) };
    });

    // Alipay's asynchronous notification: form-encoded, answered with "success" once handled.
    void app.register(async (scope) => {
      scope.addContentTypeParser(
        'application/x-www-form-urlencoded',
        { parseAs: 'string' },
        (_request, body, done) =>
          done(null, Object.fromEntries(new URLSearchParams(body as string))),
      );
      scope.post('/api/billing/alipay/notify', async (request, reply) => {
        const form = request.body as Record<string, string>;
        if (!this.options.alipay.verify(form))
          return reply.code(400).type('text/plain').send('fail');
        const order = this.order(form.out_trade_no ?? '');
        if (
          order &&
          Number(form.total_amount) === order.amount &&
          (form.trade_status === 'TRADE_SUCCESS' || form.trade_status === 'TRADE_FINISHED')
        )
          this.credit(order, form.trade_no ?? '');
        return reply.type('text/plain').send('success');
      });
    });

    const tokenSchema = z.strictObject({ nodeId: z.string().min(1) });
    app.post('/api/billing/hosted-token', async (request) => {
      const user = await authenticate(request);
      const parsed = tokenSchema.safeParse(request.body);
      if (!parsed.success || !this.database.owns(user.user_id, parsed.data.nodeId))
        throw new HttpFault('not_found', 'Computer not found', 404);
      const token = 'ndh_' + randomBytes(32).toString('hex');
      this.database.db.prepare('DELETE FROM hosted_tokens WHERE node_id=?').run(parsed.data.nodeId);
      this.database.db
        .prepare('INSERT INTO hosted_tokens VALUES(?,?,?)')
        .run(hash(token), user.user_id, parsed.data.nodeId);
      return { token };
    });

    // ---------- hosted Model Studio, OpenAI-compatible ----------
    app.get('/api/hosted/v1/models', async (request, reply) => {
      if (!this.hostedOwner(request))
        return modelError(reply, 401, 'invalid_api_key', 'Invalid nekodot hosted key');
      return {
        object: 'list',
        data: Object.keys(this.prices.models).map((id) => ({
          id,
          object: 'model',
          owned_by: 'nekodot',
        })),
      };
    });

    const chatSchema = z.looseObject({ model: z.string(), stream: z.boolean().optional() });
    app.post(
      '/api/hosted/v1/chat/completions',
      { bodyLimit: 32 * 1024 * 1024 },
      async (request, reply) => {
        const owner = this.hostedOwner(request);
        if (!owner) return modelError(reply, 401, 'invalid_api_key', 'Invalid nekodot hosted key');
        const body = chatSchema.safeParse(request.body);
        if (!body.success) return modelError(reply, 400, 'invalid_request', 'Invalid request');
        const price = this.prices.models[body.data.model];
        if (!price) return modelError(reply, 400, 'model_not_found', 'This model is not offered');
        if (this.balance(owner) <= 0)
          return modelError(
            reply,
            402,
            'insufficient_balance',
            'nekodot balance is used up; top up to continue',
          );
        const abort = new AbortController();
        request.raw.once('close', () => {
          if (!reply.raw.writableEnded) abort.abort();
        });
        const upstream = await fetch(dashscope + '/compatible-mode/v1/chat/completions', {
          method: 'POST',
          headers: {
            Authorization: 'Bearer ' + this.options.dashscopeKey,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify(
            body.data.stream
              ? { ...body.data, stream_options: { include_usage: true } }
              : body.data,
          ),
          signal: abort.signal,
        }).catch(() => undefined);
        if (!upstream)
          return modelError(reply, 502, 'upstream_unavailable', 'Model Studio is unreachable');
        const charge = (usage: unknown) => {
          const tokens = usageSchema.safeParse(usage);
          if (!tokens.success) return;
          this.charge(
            owner,
            Math.ceil(
              ((tokens.data.prompt_tokens * price.input +
                tokens.data.completion_tokens * price.output) *
                unitsPerYuan) /
                1_000_000,
            ),
            'model',
            {
              model: body.data.model,
              input: tokens.data.prompt_tokens,
              output: tokens.data.completion_tokens,
            },
          );
        };
        if (!upstream.ok || !body.data.stream || !upstream.body) {
          const text = await upstream.text();
          if (upstream.ok) charge((JSON.parse(text) as { usage?: unknown }).usage);
          return reply.code(upstream.status).type('application/json').send(text);
        }
        // Passed through as it comes; the usage in the last chunk is charged when the stream ends.
        let usage: unknown;
        let pending = '';
        const decoder = new TextDecoder();
        const scan = new TransformStream<Uint8Array, Uint8Array>({
          transform(chunk, controller) {
            controller.enqueue(chunk);
            pending += decoder.decode(chunk, { stream: true });
            for (let end = pending.indexOf('\n'); end >= 0; end = pending.indexOf('\n')) {
              const line = pending.slice(0, end).trim();
              pending = pending.slice(end + 1);
              if (!line.startsWith('data:') || line === 'data: [DONE]') continue;
              try {
                usage = (JSON.parse(line.slice(5)) as { usage?: unknown }).usage ?? usage;
              } catch {
                // A partial or non-JSON line carries no usage.
              }
            }
          },
          flush: () => charge(usage),
        });
        return reply
          .code(200)
          .header('Content-Type', 'text/event-stream; charset=utf-8')
          .header('Cache-Control', 'no-cache')
          .send(Readable.fromWeb(upstream.body.pipeThrough(scan) as never));
      },
    );

    // ---------- hosted web search: Model Studio's WebSearch MCP ----------
    const rpcSchema = z.looseObject({ method: z.string() });
    app.post('/api/hosted/mcps/WebSearch/mcp', async (request, reply) => {
      const owner = this.hostedOwner(request);
      if (!owner) return reply.code(401).send({ error: { message: 'Invalid nekodot hosted key' } });
      const call = rpcSchema.safeParse(request.body);
      if (!call.success) return reply.code(400).send({ error: { message: 'Invalid request' } });
      if (call.data.method === 'tools/call' && this.balance(owner) <= 0)
        return reply
          .code(402)
          .send({ error: { message: 'nekodot balance is used up; top up to continue' } });
      const upstream = await fetch(dashscope + '/api/v1/mcps/WebSearch/mcp', {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + this.options.dashscopeKey,
          'Content-Type': 'application/json',
          Accept: 'application/json, text/event-stream',
        },
        body: JSON.stringify(call.data),
      }).catch(() => undefined);
      if (!upstream)
        return reply.code(502).send({ error: { message: 'Model Studio is unreachable' } });
      const text = await upstream.text();
      if (upstream.ok && call.data.method === 'tools/call')
        this.charge(owner, Math.ceil(this.prices.search * unitsPerYuan), 'search', {});
      return reply
        .code(upstream.status)
        .type(upstream.headers.get('content-type') ?? 'application/json')
        .send(text);
    });
  }
}

import { rm } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { join, resolve, sep } from 'node:path';
import type { Bot, RpcResult } from '@nekodot/protocol';
import type { NodeDatabase } from './database';
import type { HermesRuntime } from './hermes/runtime';
import type { Routines } from './routines';
import type { ConversationExecution } from './execution/sessions';
import type { BackgroundJobs } from './jobs';
import type { NodeUsage } from './usage';
import { NodeFault } from './fault';

type Entry = RpcResult<'recycle.list'>['entries'][number];
const retention = 30 * 24 * 60 * 60 * 1000;

/** Logical recycle bin: retain the profile in place, parked by Hermes, until expiry. */
export class RecycleBin {
  private timer?: ReturnType<typeof setTimeout>;
  private cleaning?: Promise<void>;
  private closed = false;
  constructor(
    private readonly db: NodeDatabase,
    private readonly hermes: HermesRuntime,
    private readonly routines: Routines,
    private readonly execution: ConversationExecution,
    private readonly jobs: BackgroundJobs,
    private readonly usage: NodeUsage,
  ) {
    db.db.exec(
      'CREATE TABLE IF NOT EXISTS recycle_bin(bot_id TEXT PRIMARY KEY,expires_at TEXT NOT NULL,data TEXT NOT NULL)',
    );
  }
  list() {
    return {
      entries: this.db.db
        .prepare('SELECT data FROM recycle_bin ORDER BY expires_at DESC')
        .all()
        .map((row) => JSON.parse(String(row.data)) as Entry),
    };
  }
  async move(botId: string) {
    if (this.list().entries.some((entry) => entry.bot.botId === botId)) return {};
    const bot = this.db.bot(botId);
    if (!bot || bot.archived) throw new NodeFault('not_found', 'Bot not found');
    const { routines } = await this.routines.list(botId);
    // Flush usage while this profile is still served; never wake a parked Dot to poll it.
    await this.usage.sync().catch((error) => this.usage.onError(error.message));
    // Archive first so new messages and webhook deliveries cannot start more work.
    this.db.putBot({ ...bot, archived: true });
    try {
      await this.routines.drain();
      await this.execution.stopObservingBot(botId);
      await this.jobs.stopBot(botId);
      this.execution.retireBot(botId);
      await this.hermes.gateway(botId).closeViewers();
      await this.hermes.cli(botId, ['gateway', 'stop', '--interrupt']);
    } catch (error) {
      this.db.putBot(bot);
      throw error;
    }
    const entry = this.describe(
      bot,
      routines.map((r) => ({ routineId: r.routineId, name: r.name })),
    );
    this.db.db
      .prepare('INSERT INTO recycle_bin VALUES(?,?,?)')
      .run(botId, entry.expiresAt, JSON.stringify(entry));
    void this.routines.syncRoutes().catch((error) => this.routines.onError(error.message));
    return {};
  }
  private describe(bot: Bot, routines: Entry['routines']): Entry {
    const conversations = this.db
      .conversations()
      .filter((c) => c.kind === 'dm' && c.botId === bot.botId);
    const ids = new Set(conversations.map((c) => c.conversationId));
    const files = this.db.db
      .prepare('SELECT data FROM attachments')
      .all()
      .map(
        (row) =>
          JSON.parse(String(row.data)) as { fileId: string; name: string; conversationId: string },
      )
      .filter((file) => ids.has(file.conversationId));
    const messageCount = conversations.reduce(
      (total, c) =>
        total +
        Number(
          this.db.db
            .prepare('SELECT COUNT(*) AS n FROM messages WHERE conversation_id=?')
            .get(c.conversationId)!.n,
        ),
      0,
    );
    const now = Date.now();
    return {
      bot,
      deletedAt: new Date(now).toISOString(),
      expiresAt: new Date(now + retention).toISOString(),
      messageCount,
      files: files.map(({ fileId, name }) => ({ fileId, name })),
      routines,
    };
  }
  async restore(botId: string) {
    const row = this.db.db
      .prepare('SELECT data,expires_at FROM recycle_bin WHERE bot_id=?')
      .get(botId);
    if (!row || String(row.expires_at) <= new Date().toISOString())
      throw new NodeFault('not_found', 'Bot is no longer in the Recycle Bin');
    const { bot } = JSON.parse(String(row.data)) as Entry;
    await this.hermes.cli(botId, ['gateway', 'start']);
    this.db.putBot({ ...bot, archived: false });
    for (const space of this.db.spaces().filter((space) => space.botId === botId))
      this.db.putSpace(space);
    this.db.db.prepare('DELETE FROM recycle_bin WHERE bot_id=?').run(botId);
    void this.routines.syncRoutes().catch((error) => this.routines.onError(error.message));
    return {};
  }
  start() {
    if (this.closed || this.cleaning || this.timer) return;
    this.cleaning = this.expire()
      .catch((error) => console.warn('Recycle Bin cleanup failed:', error.message))
      .finally(() => {
        this.cleaning = undefined;
        if (!this.closed)
          this.timer = setTimeout(
            () => {
              this.timer = undefined;
              this.start();
            },
            60 * 60 * 1000,
          );
      });
  }
  async close() {
    this.closed = true;
    clearTimeout(this.timer);
    await this.cleaning;
  }
  async expire(now = new Date()) {
    for (const entry of this.list().entries.filter((e) => e.expiresAt <= now.toISOString())) {
      const id = entry.bot.botId;
      // Native deletion handles this profile only, including its browser and credential stores.
      if (existsSync(this.hermes.profileHome(id)))
        await this.hermes.management.request('/api/profiles/' + id, undefined, {
          method: 'DELETE',
        });
      await this.routines.purgeBot(
        id,
        entry.routines.map((routine) => routine.routineId),
      );
      const conversations = this.db
        .conversations()
        .filter((c) => c.kind === 'dm' && c.botId === id);
      for (const c of conversations) {
        const attachments = this.db.db
          .prepare(
            "SELECT file_id,reference FROM attachments WHERE json_extract(data,'$.conversationId')=?",
          )
          .all(c.conversationId);
        for (const file of attachments) {
          const shared = this.db.db
            .prepare(
              "SELECT 1 FROM messages,json_each(messages.data,'$.content.files') f WHERE messages.conversation_id<>? AND f.value=? LIMIT 1",
            )
            .get(c.conversationId, String(file.file_id));
          if (shared) continue;
          // Never use the original attachment path: it may be a user's external file.
          await rm(join(this.db.directory, 'library', String(file.file_id)), { force: true });
          if (String(file.reference).startsWith('upload:')) {
            const root = resolve(this.db.directory, 'imports');
            const source = resolve(root, String(file.reference).slice(7));
            if (source.startsWith(root + sep)) await rm(source, { force: true });
          }
          this.db.db.prepare('DELETE FROM attachments WHERE file_id=?').run(String(file.file_id));
        }
        this.db.db
          .prepare(
            'DELETE FROM task_executions WHERE task_id IN (SELECT task_id FROM dot_tasks WHERE conversation_id=?)',
          )
          .run(c.conversationId);
        this.db.db.prepare('DELETE FROM dot_tasks WHERE conversation_id=?').run(c.conversationId);
        this.db.db.prepare('DELETE FROM messages WHERE conversation_id=?').run(c.conversationId);
        this.db.db.prepare('DELETE FROM runs WHERE conversation_id=?').run(c.conversationId);
        this.db.db
          .prepare('DELETE FROM conversations WHERE conversation_id=?')
          .run(c.conversationId);
        this.db.db
          .prepare("DELETE FROM events WHERE json_extract(data,'$.conversationId')=?")
          .run(c.conversationId);
        this.db.db
          .prepare("DELETE FROM settings WHERE json_extract(value,'$.conversationId')=?")
          .run(c.conversationId);
        this.db.db
          .prepare("DELETE FROM notification_outbox WHERE json_extract(data,'$.conversationId')=?")
          .run(c.conversationId);
        this.db.deleteSetting('dot-session:' + c.conversationId);
      }
      for (const session of this.db.hermesSessions().filter((s) => s.botId === id))
        this.db.deleteSetting('native-events:' + session.storedSessionId);
      for (const table of ['secret_requests', 'bot_credentials', 'hermes_sessions'])
        this.db.db.prepare(`DELETE FROM ${table} WHERE bot_id=?`).run(id);
      this.db.db
        .prepare("DELETE FROM connector_requests WHERE json_extract(data,'$.botId')=?")
        .run(id);
      for (const prefix of ['routine-schedules:', 'workplace:', 'usage-cursor:'])
        this.db.deleteSetting(prefix + id);
      for (const table of ['space_records', 'space_mutations', 'space_publications'])
        this.db.db
          .prepare(
            `DELETE FROM ${table} WHERE space_id IN (SELECT space_id FROM spaces WHERE bot_id=?)`,
          )
          .run(id);
      this.db.db.prepare('DELETE FROM spaces WHERE bot_id=?').run(id);
      await rm(join(this.db.directory, 'private', 'bot-secrets', id + '.json'), { force: true });
      this.db.db.prepare('DELETE FROM bots WHERE bot_id=?').run(id);
      this.db.db
        .prepare("DELETE FROM events WHERE kind='bot.upserted' AND json_extract(data,'$.botId')=?")
        .run(id);
      this.db.db.prepare('DELETE FROM recycle_bin WHERE bot_id=?').run(id);
    }
  }
}

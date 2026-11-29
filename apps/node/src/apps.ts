import { createHash } from 'node:crypto';
import type { RpcParams, RpcResult } from '@nekodot/protocol';
import type { BotService } from './bots';
import type { NodeDatabase } from './database';
import type { HermesRuntime } from './hermes/runtime';
import { NodeFault } from './fault';

/**
 * An app's own official MCP server, reached with the user's own credential: a personal URL
 * with its key inside (one URL per service where the app has several), a key placed in the
 * app's URL, or a token in the app's own header.
 */
export interface OfficialApp {
  appId: string;
  name: string;
  nameEn: string;
  /** Where the user gets the credential. */
  setupUrl: string;
  credential:
    | { kind: 'url'; hosts: string[]; multiple: boolean }
    | { kind: 'query'; url: string }
    | { kind: 'header'; url: string; header: string };
}

/** The apps offered, each checked against its vendor's documentation on 2026-11-29. */
export const officialApps: OfficialApp[] = [
  {
    appId: 'dingtalk',
    name: '钉钉',
    nameEn: 'DingTalk',
    // aihub.dingtalk.com → MCP → a service → 获取MCP Server配置 → StreamableHttp URL.
    setupUrl: 'https://aihub.dingtalk.com/',
    credential: { kind: 'url', hosts: ['mcp-gw.dingtalk.com'], multiple: true },
  },
  {
    appId: 'wecom',
    name: '企业微信',
    nameEn: 'WeCom',
    // In the WeCom client: 智能机器人 → API 模式 → 可使用权限 → each permission's MCP URL.
    setupUrl: 'https://open.work.weixin.qq.com/help2/pc/21676',
    credential: { kind: 'url', hosts: ['qyapi.weixin.qq.com'], multiple: true },
  },
  {
    appId: 'feishu',
    name: '飞书',
    nameEn: 'Feishu',
    // The personal MCP link: 云文档 tools, valid for 7 days until re-authorized.
    setupUrl: 'https://open.feishu.cn/page/mcp',
    credential: { kind: 'url', hosts: ['mcp.larkoffice.com'], multiple: false },
  },
  {
    appId: 'tencent-docs',
    name: '腾讯文档',
    nameEn: 'Tencent Docs',
    setupUrl: 'https://docs.qq.com/open/auth/mcp.html',
    // The token alone, without "Bearer".
    credential: { kind: 'header', url: 'https://docs.qq.com/openapi/mcp', header: 'Authorization' },
  },
  {
    appId: 'tencent-meeting',
    name: '腾讯会议',
    nameEn: 'Tencent Meeting',
    setupUrl: 'https://meeting.tencent.com/ai-skill',
    credential: {
      kind: 'header',
      url: 'https://mcp.meeting.tencent.com/mcp/wemeet-open/v1',
      header: 'X-Tencent-Meeting-Token',
    },
  },
  {
    appId: 'amap',
    name: '高德地图',
    nameEn: 'Amap',
    // A key for the Web 服务 platform.
    setupUrl: 'https://console.amap.com/dev/key/app',
    credential: { kind: 'query', url: 'https://mcp.amap.com/mcp?key={key}' },
  },
  {
    appId: 'baidu-map',
    name: '百度地图',
    nameEn: 'Baidu Maps',
    // A server-side AK.
    setupUrl: 'https://lbsyun.baidu.com/apiconsole/key',
    credential: { kind: 'query', url: 'https://mcp.map.baidu.com/mcp?ak={key}' },
  },
  {
    appId: 'tencent-map',
    name: '腾讯位置服务',
    nameEn: 'Tencent Maps',
    // A key with WebServiceAPI enabled.
    setupUrl: 'https://lbs.qq.com/dev/console/application/mine',
    credential: { kind: 'query', url: 'https://mcp.map.qq.com/mcp?key={key}&format=0' },
  },
];

/** The MCP server for one credential: one per app, or one per service URL where an app has several. */
function serverName(app: OfficialApp, credential: string) {
  if (app.credential.kind !== 'url' || !app.credential.multiple) return 'app-' + app.appId;
  const url = new URL(credential);
  const service = createHash('sha256')
    .update(url.origin + url.pathname)
    .digest('hex')
    .slice(0, 8);
  return 'app-' + app.appId + '-' + service;
}
const secretName = (server: string) => 'MCP_' + server.toUpperCase().replace(/-/g, '_');
const belongs = (app: OfficialApp, server: string) =>
  server === 'app-' + app.appId || server.startsWith('app-' + app.appId + '-');

/**
 * Connections to apps through their official MCP servers, per Dot. A credential lives only in
 * the Dot's .env; its MCP config holds ${MCP_APP_…} instead, so no list shows it.
 */
export class AppConnections {
  constructor(
    private readonly database: NodeDatabase,
    private readonly bots: BotService,
    private readonly hermes: HermesRuntime,
  ) {}

  private app(appId: string) {
    const app = officialApps.find((row) => row.appId === appId);
    if (!app) throw new NodeFault('not_found', 'Unknown app');
    return app;
  }

  private async servers(botId: string) {
    const result = await this.hermes.management.rpc<{ servers: { name: string }[] }>(
      'mcp.servers.list',
      { profile: botId },
    );
    return result.servers.map((server) => server.name);
  }

  async list(): Promise<RpcResult<'apps.list'>> {
    const bots = this.database.bots().filter((bot) => !bot.archived);
    const servers = await Promise.all(
      bots.map(async (bot) => [bot.botId, await this.servers(bot.botId)] as const),
    );
    return {
      apps: officialApps.map((app) => ({
        appId: app.appId,
        name: app.name,
        nameEn: app.nameEn,
        setupUrl: app.setupUrl,
        credential: app.credential.kind === 'url' ? ('url' as const) : ('token' as const),
        botIds: servers
          .filter(([, names]) => names.some((name) => belongs(app, name)))
          .map(([id]) => id),
      })),
    };
  }

  /** Checked once here: a URL only on the app's own hosts, a key or token on one line. */
  private check(app: OfficialApp, credential: string) {
    if (app.credential.kind === 'url') {
      let url: URL;
      try {
        url = new URL(credential);
      } catch {
        throw new NodeFault('invalid_params', 'Not a URL');
      }
      if (url.protocol !== 'https:' || !app.credential.hosts.includes(url.hostname))
        throw new NodeFault('invalid_params', "Not this app's MCP address");
    } else if (!/^[\x21-\x7e]+$/.test(credential))
      throw new NodeFault('invalid_params', 'Not a key or token');
  }

  async connect({ appId, credential, botIds }: RpcParams<'apps.connect'>) {
    const app = this.app(appId);
    this.check(app, credential);
    const server = serverName(app, credential);
    const secret = '${' + secretName(server) + '}';
    const config =
      app.credential.kind === 'url'
        ? { url: secret }
        : app.credential.kind === 'query'
          ? { url: app.credential.url.replace('{key}', secret) }
          : { url: app.credential.url, headers: { [app.credential.header]: secret } };
    for (const botId of botIds) {
      this.bots.get(botId);
      await this.hermes.management.request('/api/env', botId, {
        method: 'PUT',
        body: JSON.stringify({ key: secretName(server), value: credential }),
      });
      // A new credential for the same service replaces its server.
      if ((await this.servers(botId)).includes(server))
        await this.hermes.management.rpc('mcp.servers.remove', { profile: botId, name: server });
      await this.hermes.management.rpc('mcp.servers.add', { profile: botId, name: server, config });
    }
    return { botIds };
  }

  async disconnect({ appId, botIds }: RpcParams<'apps.disconnect'>) {
    const app = this.app(appId);
    for (const botId of botIds) {
      this.bots.get(botId);
      for (const server of (await this.servers(botId)).filter((name) => belongs(app, name))) {
        await this.hermes.management.rpc('mcp.servers.remove', { profile: botId, name: server });
        await this.hermes.management
          .request('/api/env', botId, {
            method: 'DELETE',
            body: JSON.stringify({ key: secretName(server) }),
          })
          .catch((error: unknown) => {
            // Already gone from .env is what disconnecting wants.
            if (!(error instanceof NodeFault && error.code === 'not_found')) throw error;
          });
      }
    }
    return { botIds };
  }
}

import { z } from 'zod';
import type { RpcParams, RpcResult } from '@nekodot/protocol';
import type { NodeDatabase } from './database';
import type { HermesRuntime } from './hermes/runtime';
import type { McpServers } from './mcp';
import type { Providers } from './providers';
import { NodeFault } from './fault';

const modelscopeApi = 'https://modelscope.cn/openapi/v1';
const modelscopeHosted = 'mcp.api-inference.modelscope.net';
const modelscopeTokenKey = 'MODELSCOPE_API_TOKEN';
const workspaceSetting = 'bailian-workspace';

const bailianListSchema = z.looseObject({
  success: z.boolean(),
  error_msg: z.string().nullish(),
  data: z
    .looseObject({
      items: z.array(
        z.looseObject({
          mcp_code: z.string(),
          server_name: z.string(),
          description: z.string().nullish(),
          server_status: z.string(),
          dashscope_endpoint: z.string().nullish(),
          meta_info: z
            .looseObject({
              icon: z.string().nullish(),
              is_onekey: z.boolean().nullish(),
              console_detail_url: z.string().nullish(),
            })
            .nullish(),
        }),
      ),
    })
    .nullish(),
});
type BailianServer = NonNullable<z.infer<typeof bailianListSchema>['data']>['items'][number];

/** ModelScope answers `success`/`data`, or `Success`/`Data`. */
const modelscopeEnvelopeSchema = z
  .looseObject({
    success: z.boolean().optional(),
    Success: z.boolean().optional(),
    data: z.unknown().optional(),
    Data: z.unknown().optional(),
    message: z.string().nullish(),
    Message: z.string().nullish(),
  })
  .transform((body) => ({
    success: body.success ?? body.Success ?? false,
    data: body.data ?? body.Data,
    message: body.message ?? body.Message ?? '',
  }));
const modelscopeListSchema = z.looseObject({
  mcp_server_list: z.array(
    z.looseObject({ id: z.string(), name: z.string(), description: z.string().nullish() }),
  ),
});
const envSchemaSchema = z.looseObject({
  properties: z.record(z.string(), z.looseObject({ description: z.string().nullish() })),
  required: z.array(z.string()).nullish(),
});
const modelscopeDetailSchema = z.looseObject({
  id: z.string(),
  operational_urls: z.array(z.looseObject({ url: z.string() })).nullish(),
  env_schema: z
    .union([
      envSchemaSchema,
      z.string().transform((text) => envSchemaSchema.parse(JSON.parse(text))),
    ])
    .nullish(),
});
const modelscopeDeploySchema = z.looseObject({ url: z.string() });

/** A Hermes MCP server name from a market id. */
const serverName = (prefix: string, id: string) =>
  prefix +
  '-' +
  id
    .replace(/^@/, '')
    .replace(/[^A-Za-z0-9_-]+/g, '-')
    .toLowerCase();

/**
 * MCP servers a Dot can add in one step: Model Studio's MCP services with the key of the
 * Model Studio source, and the hosted servers of ModelScope's MCP plaza with the user's
 * ModelScope token. Keys stay on this node; only URLs these markets list get them.
 */
export class McpMarket {
  constructor(
    private readonly database: NodeDatabase,
    private readonly hermes: HermesRuntime,
    private readonly providers: Providers,
    private readonly mcp: McpServers,
  ) {}

  async list({
    market,
    query,
  }: RpcParams<'mcp.market.list'>): Promise<RpcResult<'mcp.market.list'>> {
    if (market === 'bailian') {
      const key = await this.providers.bailianKey();
      if (!key) return { setup: 'source', servers: [] };
      const workspace = this.database.setting<string>(workspaceSetting);
      if (!workspace) return { setup: 'workspace', servers: [] };
      return {
        servers: (await this.bailianServers(key, workspace, query)).map((server) => ({
          id: server.mcp_code,
          name: server.server_name,
          description: server.description ?? '',
          ...(server.meta_info?.icon ? { icon: server.meta_info.icon } : {}),
          ready: this.bailianEndpoint(server, workspace) !== undefined,
          ...(server.meta_info?.console_detail_url
            ? { page: server.meta_info.console_detail_url }
            : {}),
        })),
      };
    }
    const token = await this.modelscopeToken();
    if (!token) return { setup: 'token', servers: [] };
    const data = modelscopeListSchema.parse(
      await this.modelscope(token, 'PUT', '/mcp/servers', {
        search: query,
        page_number: 1,
        page_size: 50,
        filter: { is_hosted: true },
      }),
    );
    return {
      servers: data.mcp_server_list.map((server) => ({
        id: server.id,
        name: server.name,
        description: server.description ?? '',
        ready: true,
        page: 'https://modelscope.cn/mcp/servers/' + server.id,
      })),
    };
  }

  async configure({ market, value }: RpcParams<'mcp.market.configure'>) {
    if (market === 'bailian') {
      if (!/^[A-Za-z0-9-]{3,64}$/.test(value))
        throw new NodeFault('invalid_params', 'Not a workspace ID');
      this.database.setSetting(workspaceSetting, value);
    } else {
      await this.hermes.management.request('/api/env', 'default', {
        method: 'PUT',
        body: JSON.stringify({ key: modelscopeTokenKey, value }),
      });
    }
    return { saved: true as const };
  }

  async detail({
    market,
    id,
  }: RpcParams<'mcp.market.detail'>): Promise<RpcResult<'mcp.market.detail'>> {
    if (market === 'bailian') return { env: [] };
    const token = await this.modelscopeToken();
    if (!token) throw new NodeFault('invalid_params', 'Add a ModelScope token first');
    const schema = (await this.modelscopeDetail(token, id)).env_schema;
    if (!schema) return { env: [] };
    return {
      env: Object.entries(schema.properties).map(([key, field]) => ({
        key,
        description: field.description ?? '',
        required: schema.required?.includes(key) ?? false,
      })),
    };
  }

  async add({ botId, market, id, env }: RpcParams<'mcp.market.add'>) {
    if (market === 'bailian') {
      const key = await this.providers.bailianKey();
      const workspace = this.database.setting<string>(workspaceSetting);
      if (!key || !workspace) throw new NodeFault('invalid_params', 'Set up Model Studio first');
      const server = (await this.bailianServers(key, workspace, id)).find(
        (row) => row.mcp_code === id,
      );
      const url = server && this.bailianEndpoint(server, workspace);
      if (!url) throw new NodeFault('invalid_params', 'Enable this service in Model Studio first');
      return this.mcp.add({
        botId,
        name: serverName('bailian', id),
        config: { url },
        bearerToken: key,
      });
    }
    const token = await this.modelscopeToken();
    if (!token) throw new NodeFault('invalid_params', 'Add a ModelScope token first');
    const hosted =
      (await this.modelscopeDetail(token, id)).operational_urls?.map((row) => row.url) ?? [];
    const url =
      hosted.find((row) => row.endsWith('/streamable_http')) ??
      modelscopeDeploySchema.parse(
        await this.modelscope(token, 'POST', '/mcp/servers/' + id + '/deploy', {
          transport_type: 'streamable_http',
          auth_check: true,
          expiration_minutes: -1,
          ...(env && Object.keys(env).length ? { env_info: env } : {}),
        }),
      ).url;
    // The token goes only to ModelScope's own hosting.
    if (new URL(url).hostname !== modelscopeHosted)
      throw new NodeFault('unavailable', 'ModelScope returned an unexpected server address');
    return this.mcp.add({
      botId,
      name: serverName('modelscope', id),
      config: { url },
      bearerToken: token,
    });
  }

  /** Model Studio's official MCP services; One Key services work without being enabled. */
  private async bailianServers(key: string, workspace: string, keywords: string) {
    const url = new URL(
      `https://${workspace}.cn-beijing.maas.aliyuncs.com/api/v1/mcp/servers/list`,
    );
    url.search = new URLSearchParams({
      type: 'OFFICIAL',
      pageNo: '1',
      pageSize: '100',
      ...(keywords.trim() ? { keywords: keywords.trim() } : {}),
    }).toString();
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + key },
      signal: AbortSignal.timeout(20_000),
    }).catch(() => {
      throw new NodeFault('unavailable', 'Model Studio is unreachable');
    });
    const body = bailianListSchema.parse(await response.json().catch(() => ({})));
    if (!response.ok || !body.success)
      throw new NodeFault(
        'unavailable',
        'Model Studio: ' + (body.error_msg ?? 'HTTP ' + response.status),
      );
    return body.data?.items ?? [];
  }

  private bailianEndpoint(server: BailianServer, workspace: string) {
    if (server.dashscope_endpoint) return server.dashscope_endpoint;
    if (server.meta_info?.is_onekey)
      return `https://${workspace}.cn-beijing.maas.aliyuncs.com/api/v1/mcps/${server.mcp_code}/mcp`;
    return undefined;
  }

  private async modelscopeToken() {
    return (await this.hermes.environment('default'))[modelscopeTokenKey] || undefined;
  }

  private async modelscopeDetail(token: string, id: string) {
    return modelscopeDetailSchema.parse(
      await this.modelscope(token, 'GET', '/mcp/servers/' + id + '?get_operational_url=true'),
    );
  }

  private async modelscope(token: string, method: string, path: string, body?: unknown) {
    const response = await fetch(modelscopeApi + path, {
      method,
      headers: {
        Authorization: 'Bearer ' + token,
        Cookie: `m_session_id=${token}; modelscope_session=${token}`,
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
      },
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      signal: AbortSignal.timeout(30_000),
    }).catch(() => {
      throw new NodeFault('unavailable', 'ModelScope is unreachable');
    });
    const envelope = modelscopeEnvelopeSchema.parse(await response.json().catch(() => ({})));
    if (!response.ok || !envelope.success)
      throw new NodeFault(
        response.status === 401 || response.status === 403 ? 'forbidden' : 'unavailable',
        'ModelScope: ' + (envelope.message || 'HTTP ' + response.status),
      );
    return envelope.data;
  }
}

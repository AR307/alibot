import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import type { FastifyInstance, FastifyReply } from 'fastify';
import { nodeReleaseSchema } from '@nekodot/protocol';

export async function latestNodeRelease(
  directory: string,
  log: Pick<FastifyInstance['log'], 'warn'>,
) {
  try {
    return nodeReleaseSchema.parse(
      JSON.parse(await readFile(join(directory, 'nekodot-node.json'), 'utf8')),
    );
  } catch (error) {
    if (!(error instanceof Error && 'code' in error && error.code === 'ENOENT'))
      log.warn('Published Node manifest is invalid or unreadable');
    return undefined;
  }
}

/**
 * Downloads. The manifests and the installer template stay with the Relay; every file a client,
 * node or sandbox downloads is in the Alibaba Cloud OSS bucket at [storage], at the same path it
 * has in [directory], and the Relay sends clients there.
 */
export function registerDownloads(
  app: FastifyInstance,
  directory: string,
  publicUrl: string,
  storage: string,
) {
  const stored = (reply: FastifyReply, path: string) =>
    reply.header('Cache-Control', 'no-store').redirect(storage.replace(/\/+$/, '') + '/' + path);
  app.get<{ Params: { version: string; file: string } }>(
    '/downloads/hermes/:version/:file',
    async (request, reply) => {
      const { version, file } = request.params;
      if (
        !/^v\d+\.\d+\.\d+-r\d+$/.test(version) ||
        !/^(win32-x64|darwin-arm64|linux-x64)\.(json|tar\.gz)$/.test(file)
      )
        return reply.code(404).send();
      return stored(reply, `hermes/${version}/${file}`);
    },
  );
  // The private Node runtime the installer sets up.
  app.get<{ Params: { file: string } }>('/downloads/node/:file', async (request, reply) => {
    if (!/^node-v\d+\.\d+\.\d+-linux-x64\.tar\.gz$/.test(request.params.file))
      return reply.code(404).send();
    return stored(reply, 'node/' + request.params.file);
  });
  app.get('/downloads/nekodot-node.json', async (_request, reply) => {
    reply.header('Cache-Control', 'no-store');
    const release = await latestNodeRelease(directory, app.log);
    if (!release)
      return reply
        .code(404)
        .send({ error: { code: 'not_found', message: 'No Node release published' } });
    return release;
  });
  for (const name of ['nekodot-windows-x64.exe', 'nekodot-android-arm64.apk', 'nekodot-node.cjs'])
    app.get('/downloads/' + name, async (_request, reply) => stored(reply, name));
  app.get('/install.sh', async (_request, reply) => {
    const script = await readFile(join(directory, 'install.sh'), 'utf8');
    return reply
      .header('Cache-Control', 'no-store')
      .type('text/x-shellscript; charset=utf-8')
      .send(script.replaceAll('__NEKODOT_RELAY_URL__', publicUrl.replace(/\/$/, '')));
  });
}

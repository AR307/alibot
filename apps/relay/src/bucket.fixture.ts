import Fastify from 'fastify';
import { readFile } from 'node:fs/promises';
import { join, normalize } from 'node:path';

/** A stand-in for the OSS bucket with the downloads: the files of [directory] at their paths. */
export async function bucket(directory: string) {
  const app = Fastify();
  app.get('/*', async (request, reply) => {
    const path = normalize((request.params as { '*': string })['*']);
    if (path.startsWith('..')) return reply.code(404).send();
    try {
      return reply.send(await readFile(join(directory, path)));
    } catch {
      return reply.code(404).send();
    }
  });
  const url = await app.listen({ host: '127.0.0.1', port: 0 });
  return { url, close: () => app.close() };
}

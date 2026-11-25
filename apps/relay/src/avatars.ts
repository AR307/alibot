import type { FastifyInstance, FastifyRequest } from 'fastify';
import { z } from 'zod';
import type { RelayDatabase } from './database';
import { HttpFault } from './auth';

/** Small account-owned display assets, never conversation attachments. */
export class AccountAvatars {
  constructor(private readonly database: RelayDatabase) {
    database.db.exec(`CREATE TABLE IF NOT EXISTS avatars(
      user_id TEXT NOT NULL, image_id TEXT NOT NULL, png BLOB NOT NULL,
      PRIMARY KEY(user_id,image_id)
    )`);
  }

  owns(userId: string, imageId: string) {
    return !!this.database.db
      .prepare('SELECT 1 FROM avatars WHERE user_id=? AND image_id=?')
      .get(userId, imageId);
  }

  register(
    app: FastifyInstance,
    authenticate: (request: FastifyRequest) => Promise<{ user_id: string }>,
  ) {
    const params = z.strictObject({ imageId: z.uuid() });
    app.addContentTypeParser(
      'image/png',
      { parseAs: 'buffer', bodyLimit: 2 * 1024 * 1024 },
      (_request, body, done) => done(null, body),
    );
    app.put('/api/avatars/:imageId', { bodyLimit: 2 * 1024 * 1024 }, async (request) => {
      const user = await authenticate(request);
      const parsed = params.safeParse(request.params);
      const png = request.body;
      if (
        !parsed.success ||
        !Buffer.isBuffer(png) ||
        png.length < 45 ||
        !png.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])) ||
        png.toString('ascii', 12, 16) !== 'IHDR' ||
        png.readUInt32BE(16) !== 512 ||
        png.readUInt32BE(20) !== 512
      )
        throw new HttpFault('invalid_params', 'Expected a 512 by 512 PNG');
      const { imageId } = parsed.data;
      // A retry of the same editor draft keeps the same immutable resource.
      this.database.db
        .prepare('INSERT OR IGNORE INTO avatars(user_id,image_id,png) VALUES(?,?,?)')
        .run(user.user_id, imageId, png);
      return { imageId };
    });
    app.get('/api/avatars/:imageId', async (request, reply) => {
      const user = await authenticate(request);
      const parsed = params.safeParse(request.params);
      if (!parsed.success) throw new HttpFault('invalid_params', 'Invalid avatar reference');
      const row = this.database.db
        .prepare('SELECT png FROM avatars WHERE user_id=? AND image_id=?')
        .get(user.user_id, parsed.data.imageId) as { png: Uint8Array } | undefined;
      if (!row) throw new HttpFault('not_found', 'Avatar not found', 404);
      return reply
        .type('image/png')
        .header('Cache-Control', 'private, max-age=31536000, immutable')
        .header('X-Content-Type-Options', 'nosniff')
        .send(Buffer.from(row.png));
    });
  }
}

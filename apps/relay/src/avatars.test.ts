import { randomUUID } from 'node:crypto';
import { mkdtemp } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';
import { expect, it } from 'vitest';
import { seedVerifiedAccount } from '../../../tests/support/account';
import { createRelay } from './server';

function png() {
  const chunk = (type: string, data: Buffer) => {
    const payload = Buffer.concat([Buffer.from(type), data]);
    let crc = 0xffffffff;
    for (const byte of payload) {
      crc ^= byte;
      for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
    }
    const head = Buffer.alloc(4),
      tail = Buffer.alloc(4);
    head.writeUInt32BE(data.length);
    tail.writeUInt32BE((crc ^ 0xffffffff) >>> 0);
    return Buffer.concat([head, payload, tail]);
  };
  const header = Buffer.alloc(13);
  header.writeUInt32BE(512);
  header.writeUInt32BE(512, 4);
  header[8] = 8;
  header[9] = 6;
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', header),
    chunk('IDAT', deflateSync(Buffer.alloc(512 * (512 * 4 + 1)))),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

it('uploads once, reads across sessions and restart, and isolates avatar accounts', async () => {
  const dataDir = await mkdtemp(join(tmpdir(), 'nekodot-avatars-'));
  const options = { dataDir, jwtSecret: 'avatar-test-secret', publicUrl: 'http://127.0.0.1' };
  let relay = await createRelay(options);
  const login = async (email: string) => {
    const response = await relay.app.inject({
      method: 'POST',
      url: '/api/auth/login',
      payload: { email, password: 'avatar-password' },
    });
    return { authorization: 'Bearer ' + response.json().token };
  };
  try {
    await seedVerifiedAccount(relay.database, 'avatar@example.test', 'avatar-password');
    await seedVerifiedAccount(relay.database, 'other-avatar@example.test', 'avatar-password');
    const owner = await login('avatar@example.test');
    const stranger = await login('other-avatar@example.test');
    const imageId = randomUUID(),
      url = '/api/avatars/' + imageId,
      bytes = png();
    for (let i = 0; i < 2; i++) {
      const upload = await relay.app.inject({
        method: 'PUT',
        url,
        headers: { ...owner, 'content-type': 'image/png' },
        payload: bytes,
      });
      expect(upload.statusCode).toBe(200);
      expect(upload.json()).toEqual({ imageId });
    }
    expect(relay.database.db.prepare('SELECT COUNT(*) AS count FROM avatars').get()?.count).toBe(1);
    const result = await relay.app.inject({ url, headers: await login('avatar@example.test') });
    expect(result.statusCode).toBe(200);
    expect(result.rawPayload).toEqual(bytes);
    expect((await relay.app.inject({ url, headers: stranger })).statusCode).toBe(404);
    expect((await relay.app.inject({ url })).statusCode).toBe(401);
    expect(
      (
        await relay.app.inject({
          method: 'PUT',
          url: '/api/avatars/' + randomUUID(),
          headers: { ...owner, 'content-type': 'image/png' },
          payload: Buffer.from('not an image'),
        })
      ).statusCode,
    ).toBe(400);
    await relay.app.close();
    relay = await createRelay(options);
    expect((await relay.app.inject({ url, headers: owner })).rawPayload).toEqual(bytes);
  } finally {
    await relay.app.close();
  }
});

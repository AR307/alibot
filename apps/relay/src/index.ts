import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { createRelay } from './server';
import { readFile } from 'node:fs/promises';
import { smtpSchema } from './email';
import { github, google, type OAuthClient } from './oauth';
import { pricesSchema, type BillingOptions } from './billing/billing';
import { AlipayPayments } from './billing/alipay';
const port = Number(process.env.PORT ?? 4319);
// A sign-in provider is offered only when both its client id and secret are set.
function oauthClient(name: string): OAuthClient | undefined {
  const clientId = process.env[`${name}_OAUTH_CLIENT_ID`];
  const clientSecret = process.env[`${name}_OAUTH_CLIENT_SECRET`];
  if (!clientId !== !clientSecret)
    throw new Error(`Set both ${name}_OAUTH_CLIENT_ID and ${name}_OAUTH_CLIENT_SECRET, or neither`);
  return clientId && clientSecret ? { clientId, clientSecret } : undefined;
}
// Charging needs nekodot's Alipay app, its prices and its own Model Studio key: all or none.
async function billing(publicUrl: string): Promise<BillingOptions | undefined> {
  const names = [
    'BILLING_PRICES',
    'DASHSCOPE_API_KEY',
    'ALIPAY_APP_ID',
    'ALIPAY_PRIVATE_KEY_FILE',
    'ALIPAY_PUBLIC_KEY_FILE',
    'ALIPAY_GATEWAY',
    'HOSTED_SANDBOX_KEY',
    'HOSTED_SANDBOX_REGION',
  ] as const;
  const set = names.filter((name) => process.env[name]);
  if (!set.length) return undefined;
  if (set.length !== names.length) throw new Error(`Set all of ${names.join(', ')}, or none`);
  const env = (name: (typeof names)[number]) => process.env[name]!;
  return {
    prices: pricesSchema.parse(JSON.parse(await readFile(env('BILLING_PRICES'), 'utf8'))),
    dashscopeKey: env('DASHSCOPE_API_KEY'),
    sandbox: { apiKey: env('HOSTED_SANDBOX_KEY'), region: env('HOSTED_SANDBOX_REGION') },
    alipay: new AlipayPayments(
      {
        appId: env('ALIPAY_APP_ID'),
        privateKey: await readFile(env('ALIPAY_PRIVATE_KEY_FILE'), 'utf8'),
        alipayPublicKey: await readFile(env('ALIPAY_PUBLIC_KEY_FILE'), 'utf8'),
        gateway: env('ALIPAY_GATEWAY'),
      },
      publicUrl.replace(/\/$/, '') + '/api/billing/alipay/notify',
    ),
  };
}
const publicUrl = process.env.PUBLIC_URL ?? `http://127.0.0.1:${port}`;
const googleClient = oauthClient('GOOGLE');
const githubClient = oauthClient('GITHUB');
if (!process.env.JWT_SECRET) throw new Error('Set JWT_SECRET before starting Relay');
if (!process.env.DOWNLOADS_URL)
  throw new Error('Set DOWNLOADS_URL to the public URL of the OSS bucket with the downloads');
const { app } = await createRelay({
  dataDir: process.env.DATA_DIR ?? join(homedir(), '.nekodot-relay'),
  jwtSecret: process.env.JWT_SECRET,
  publicUrl,
  billing: await billing(publicUrl),
  logger: true,
  distributionDirectory: resolve(process.env.DISTRIBUTION_DIR ?? 'dist/distribution'),
  downloadsUrl: process.env.DOWNLOADS_URL,
  clientOrigins: (process.env.CLIENT_ORIGINS ?? '').split(',').filter(Boolean),
  firebaseCredentials: process.env.GOOGLE_APPLICATION_CREDENTIALS,
  composioApiKey: process.env.COMPOSIO_API_KEY,
  smtp: process.env.SMTP_CONFIG
    ? smtpSchema.parse(JSON.parse(await readFile(process.env.SMTP_CONFIG, 'utf8')))
    : undefined,
  trustedProxy: (process.env.TRUSTED_PROXY ?? '').split(',').filter(Boolean),
  oauth: {
    ...(googleClient ? { google: google(googleClient) } : {}),
    ...(githubClient ? { github: github(githubClient) } : {}),
  },
});
await app.listen({ host: process.env.HOST ?? '127.0.0.1', port });
for (const signal of ['SIGINT', 'SIGTERM'] as const)
  process.once(signal, () => {
    void app.close();
  });

// Uploads a staged distribution directory to the Alibaba Cloud OSS bucket that clients, nodes and
// sandboxes download from, at the same paths the Relay redirects to. The Relay keeps the
// manifests (latest.json, nekodot-node.json) and the installer template; copy those to it after
// this upload, latest.json last.
//
// node scripts/release-oss.mjs --dir dist/distribution [--node node-v24.22.1-linux-x64.tar.gz]
// Env: OSS_REGION (e.g. oss-cn-hongkong), OSS_BUCKET, OSS_ACCESS_KEY_ID, OSS_ACCESS_KEY_SECRET.
import { readdir, stat } from 'node:fs/promises';
import { basename, join, relative, resolve, sep } from 'node:path';
import OSS from 'ali-oss';

const args = process.argv.slice(2);
const option = (name) => {
  const index = args.indexOf('--' + name);
  return index === -1 ? undefined : args[index + 1];
};
const directory = resolve(option('dir') ?? 'dist/distribution');
const env = (name) => {
  const value = process.env[name];
  if (!value) throw new Error('Set ' + name);
  return value;
};
const client = new OSS({
  region: env('OSS_REGION'),
  bucket: env('OSS_BUCKET'),
  accessKeyId: env('OSS_ACCESS_KEY_ID'),
  accessKeySecret: env('OSS_ACCESS_KEY_SECRET'),
  authorizationV4: true,
  secure: true,
});
// Kept by the Relay, never downloaded from the bucket.
const relayOnly = new Set(['latest.json', 'nekodot-node.json', 'install.sh']);

async function files(folder) {
  const found = [];
  for (const entry of await readdir(folder, { withFileTypes: true })) {
    const path = join(folder, entry.name);
    if (entry.isDirectory()) found.push(...(await files(path)));
    else if (entry.isFile()) found.push(path);
  }
  return found;
}

const uploads = (await files(directory))
  .map((path) => ({ path, key: relative(directory, path).split(sep).join('/') }))
  .filter(({ key }) => !relayOnly.has(key) && !key.endsWith('.next'));
const node = option('node');
if (node) {
  if (!/^node-v\d+\.\d+\.\d+-linux-x64\.tar\.gz$/.test(basename(node)))
    throw new Error('--node takes node-v<version>-linux-x64.tar.gz');
  uploads.push({ path: resolve(node), key: 'node/' + basename(node) });
}

for (const { path, key } of uploads) {
  const { size } = await stat(path);
  // Release paths are immutable: a file already there with the same size is the same release.
  const existing = await client.head(key).catch((error) => {
    if (error.status === 404) return undefined;
    throw error;
  });
  if (Number(existing?.res.headers['content-length']) === size) {
    console.log('Already uploaded ' + key);
    continue;
  }
  if (size > 64 * 1024 * 1024)
    await client.multipartUpload(key, path, { parallel: 4, partSize: 16 * 1024 * 1024 });
  else await client.put(key, path);
  console.log('Uploaded ' + key + ' (' + size + ' bytes)');
}
console.log('OSS upload complete: ' + uploads.length + ' files from ' + directory);

import { spawn, execFileSync } from 'node:child_process';
import { resolve, delimiter } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const sdk = process.env.FLUTTER_ROOT ?? resolve(root, '.runtime/side-phase-3/flutter');
// One machine-wide SDK location, also when the current shell predates its configuration.
const firebaseSdk =
  process.platform === 'win32'
    ? process.env.FIREBASE_CPP_SDK_DIR ||
      execFileSync(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          "[Environment]::GetEnvironmentVariable('FIREBASE_CPP_SDK_DIR','User')",
        ],
        { encoding: 'utf8', windowsHide: true },
      ).trim()
    : undefined;
const env = {
  ...process.env,
  ...(firebaseSdk ? { FIREBASE_CPP_SDK_DIR: firebaseSdk } : {}),
  FLUTTER_ROOT: sdk,
  PUB_CACHE: process.env.PUB_CACHE ?? resolve(root, '.runtime/side-phase-3/pub-cache'),
  FLUTTER_SUPPRESS_ANALYTICS: 'true',
  CI: 'true',
  RUSTUP_TOOLCHAIN: process.env.RUSTUP_TOOLCHAIN ?? '1.90.0',
  ...(process.platform === 'win32'
    ? {
        JAVA_HOME: process.env.JAVA_HOME ?? 'D:/Android studio/jbr',
        ANDROID_HOME: process.env.ANDROID_HOME ?? resolve(process.env.LOCALAPPDATA, 'Android/Sdk'),
      }
    : {}),
  PATH: [
    resolve(root, '.runtime/tools'),
    resolve(sdk, 'bin'),
    resolve(sdk, 'bin/cache/dart-sdk/bin'),
    process.env.PATH,
  ].join(delimiter),
};
const [tool = 'flutter', ...args] = process.argv.slice(2);
if (process.platform === 'win32' && args.includes('windows') && !firebaseSdk)
  throw new Error(
    'Set FIREBASE_CPP_SDK_DIR to the shared Firebase C++ SDK before building Windows.',
  );
const command =
  tool === 'bridge'
    ? resolve(
        root,
        '.runtime/side-phase-3/rust-tools/bin',
        'flutter_rust_bridge_codegen' + (process.platform === 'win32' ? '.exe' : ''),
      )
    : resolve(sdk, 'bin', process.platform === 'win32' ? `${tool}.bat` : tool);
const child = spawn(command, args, {
  cwd: resolve(root, 'apps/native'),
  env,
  stdio: 'inherit',
  shell: process.platform === 'win32' && tool !== 'bridge',
});
child.on('error', (error) => {
  console.error(error.message);
  process.exitCode = 1;
});
child.on('exit', (code) => {
  process.exitCode = code ?? 1;
});

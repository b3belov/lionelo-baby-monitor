import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const GO2RTC_VERSION = 'v1.11.0';
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT_DIR = path.resolve(__dirname, '..');
const BIN_DIR = path.join(ROOT_DIR, 'bin');

export function getGo2rtcBinaryPath() {
  const filename = process.platform === 'win32' ? 'go2rtc.exe' : 'go2rtc';
  return path.join(BIN_DIR, filename);
}

function getAssetName() {
  const { platform, arch } = process;
  if (platform === 'darwin') {
    if (arch === 'arm64') return 'go2rtc_darwin_arm64.tar.gz';
    if (arch === 'x64') return 'go2rtc_darwin_amd64.tar.gz';
  } else if (platform === 'win32') {
    if (arch === 'arm64') return 'go2rtc_win_arm64.zip';
    if (arch === 'x64') return 'go2rtc_win64.zip';
    if (arch === 'ia32') return 'go2rtc_win32.zip';
  } else if (platform === 'linux') {
    if (arch === 'arm64') return 'go2rtc_linux_arm64';
    if (arch === 'x64') return 'go2rtc_linux_amd64';
  }
  throw new Error(`Unsupported platform/arch: ${platform}/${arch}`);
}

export async function ensureGo2rtc() {
  const binPath = getGo2rtcBinaryPath();
  if (fs.existsSync(binPath)) {
    return binPath;
  }

  fs.mkdirSync(BIN_DIR, { recursive: true });
  const asset = getAssetName();
  const url = `https://github.com/AlexxIT/go2rtc/releases/download/${GO2RTC_VERSION}/${asset}`;
  console.log(`Downloading go2rtc ${GO2RTC_VERSION} (${asset})...`);

  const res = await fetch(url, { redirect: 'follow' });
  if (!res.ok) {
    throw new Error(`Failed to download ${url}: HTTP ${res.status}`);
  }
  const buffer = Buffer.from(await res.arrayBuffer());

  if (asset.endsWith('.tar.gz')) {
    const archivePath = path.join(BIN_DIR, asset);
    fs.writeFileSync(archivePath, buffer);
    try {
      execFileSync('tar', ['-xzf', archivePath, '-C', BIN_DIR], { stdio: 'inherit' });
    } finally {
      fs.rmSync(archivePath, { force: true });
    }
  } else if (asset.endsWith('.zip')) {
    const archivePath = path.join(BIN_DIR, asset);
    fs.writeFileSync(archivePath, buffer);
    try {
      if (process.platform === 'win32') {
        execFileSync(
          'powershell',
          [
            '-NoProfile',
            '-Command',
            `Expand-Archive -Force -Path '${archivePath.replace(/'/g, "''")}' -DestinationPath '${BIN_DIR.replace(/'/g, "''")}'`
          ],
          { stdio: 'inherit' }
        );
      } else {
        execFileSync('unzip', ['-o', archivePath, '-d', BIN_DIR], { stdio: 'inherit' });
      }
    } finally {
      fs.rmSync(archivePath, { force: true });
    }
  } else {
    fs.writeFileSync(binPath, buffer, { mode: 0o755 });
  }

  // Release archives may extract as platform-suffixed names (e.g. go2rtc_darwin_arm64)
  if (!fs.existsSync(binPath)) {
    const entries = fs.readdirSync(BIN_DIR);
    const extracted = entries.find((name) => name.startsWith('go2rtc') && !name.endsWith('.tar.gz') && !name.endsWith('.zip'));
    if (extracted) {
      fs.renameSync(path.join(BIN_DIR, extracted), binPath);
    }
  }

  if (!fs.existsSync(binPath)) {
    throw new Error(`go2rtc binary not found after extraction at ${binPath}`);
  }
  if (process.platform !== 'win32') {
    fs.chmodSync(binPath, 0o755);
  }
  console.log(`go2rtc installed at ${binPath}`);
  return binPath;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  ensureGo2rtc().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

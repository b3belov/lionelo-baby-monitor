import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { ensureGo2rtc, getGo2rtcBinaryPath } from './scripts/install-go2rtc.mjs';
import { discoverLocalTuyaDevices } from './lib/lan-discover.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC_DIR = path.join(__dirname, 'public');
const DATA_DIR = process.env.DATA_DIR ? path.resolve(process.env.DATA_DIR) : __dirname;
fs.mkdirSync(DATA_DIR, { recursive: true });
const GO2RTC_CONFIG_PATH = path.join(DATA_DIR, 'go2rtc.yaml');
const LOCAL_STATE_PATH = path.join(DATA_DIR, '.local-cameras.json');

const APP_HOST = '127.0.0.1';
const APP_PORT = Number(process.env.PORT ?? 3840);
const GO2RTC_HOST = '127.0.0.1';
const GO2RTC_API_PORT = Number(process.env.GO2RTC_PORT || 1984);
const GO2RTC_RTSP_PORT = Number(process.env.GO2RTC_RTSP_PORT || 8554);
let activeAppPort = APP_PORT;

const TUYA_REGIONS = [
  { id: 'eu-central', host: 'protect-eu.ismartlife.me', label: 'Central Europe (protect-eu.ismartlife.me)' },
  { id: 'eu-east', host: 'protect-we.ismartlife.me', label: 'East Europe (protect-we.ismartlife.me)' },
  { id: 'us-west', host: 'protect-us.ismartlife.me', label: 'West America (protect-us.ismartlife.me)' },
  { id: 'us-east', host: 'protect-ue.ismartlife.me', label: 'East America (protect-ue.ismartlife.me)' },
  { id: 'india', host: 'protect-in.ismartlife.me', label: 'India (protect-in.ismartlife.me)' },
  { id: 'singapore', host: 'protect-sg.ismartlife.me', label: 'Singapore (protect-sg.ismartlife.me)' },
  { id: 'china', host: 'protect.ismartlife.me', label: 'China (protect.ismartlife.me)' }
];

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon'
};

let go2rtcChild = null;
let go2rtcReady = false;
let shuttingDown = false;
let expectedGo2rtcStop = false;

function buildGo2rtcConfig(streamsMap = {}) {
  const lines = [
    'api:',
    `  listen: "${GO2RTC_HOST}:${GO2RTC_API_PORT}"`,
    'rtsp:',
    `  listen: "${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}"`,
    'webrtc:',
    '  listen: ":8555"',
    'log:',
    '  level: info'
  ];

  const entries = Object.entries(streamsMap);
  if (entries.length > 0) {
    lines.push('streams:');
    for (const [name, srcUrl] of entries) {
      // JSON.stringify produces a valid YAML 1.2 double-quoted scalar for any URL/password chars
      lines.push(`  ${name}: ${JSON.stringify(srcUrl)}`);
    }
  }

  lines.push('');
  return lines.join('\n');
}

function tightenPermissions(filePath) {
  if (process.platform !== 'win32' && fs.existsSync(filePath)) {
    try {
      fs.chmodSync(filePath, 0o600);
    } catch {
      // ignore chmod failures on filesystems that do not support POSIX modes
    }
  }
}

function ensureGo2rtcConfig() {
  if (!fs.existsSync(GO2RTC_CONFIG_PATH)) {
    fs.writeFileSync(GO2RTC_CONFIG_PATH, buildGo2rtcConfig(), { mode: 0o600 });
  } else {
    // Keep api/rtsp listen ports in sync when launched with dynamically assigned ports
    const current = fs.readFileSync(GO2RTC_CONFIG_PATH, 'utf8');
    const updated = current
      .replace(/(api:\s*\n\s*listen:\s*)"[^"]*"/, `$1"${GO2RTC_HOST}:${GO2RTC_API_PORT}"`)
      .replace(/(rtsp:\s*\n\s*listen:\s*)"[^"]*"/, `$1"${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}"`);
    if (updated !== current) {
      fs.writeFileSync(GO2RTC_CONFIG_PATH, updated, { mode: 0o600 });
    }
  }
  tightenPermissions(GO2RTC_CONFIG_PATH);
}

function readLocalState() {
  if (!fs.existsSync(LOCAL_STATE_PATH)) {
    return { region: null, cameras: [] };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(LOCAL_STATE_PATH, 'utf8'));
    return {
      region: parsed.region || null,
      cameras: Array.isArray(parsed.cameras) ? parsed.cameras : []
    };
  } catch {
    return { region: null, cameras: [] };
  }
}

function writeLocalState(state) {
  fs.writeFileSync(LOCAL_STATE_PATH, JSON.stringify(state, null, 2) + '\n', { mode: 0o600 });
  tightenPermissions(LOCAL_STATE_PATH);
}

function slugify(input, fallback) {
  const slug = String(input || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '');
  return slug || fallback;
}

async function waitForGo2rtc(maxWaitMs = 10000) {
  const start = Date.now();
  while (Date.now() - start < maxWaitMs) {
    try {
      const res = await fetch(`http://${GO2RTC_HOST}:${GO2RTC_API_PORT}/api`);
      if (res.ok) {
        go2rtcReady = true;
        return true;
      }
    } catch {
      // keep polling until startup finishes
    }
    await new Promise((r) => setTimeout(r, 200));
  }
  return false;
}

async function startGo2rtc() {
  const binPath = process.env.GO2RTC_BIN && fs.existsSync(process.env.GO2RTC_BIN)
    ? process.env.GO2RTC_BIN
    : await ensureGo2rtc();
  ensureGo2rtcConfig();

  go2rtcChild = spawn(binPath, ['-config', GO2RTC_CONFIG_PATH], {
    cwd: DATA_DIR,
    stdio: ['ignore', 'pipe', 'pipe']
  });

  go2rtcChild.stdout.on('data', (chunk) => {
    process.stdout.write(`[go2rtc] ${chunk}`);
  });
  go2rtcChild.stderr.on('data', (chunk) => {
    process.stderr.write(`[go2rtc] ${chunk}`);
  });
  go2rtcChild.on('exit', (code, signal) => {
    go2rtcReady = false;
    go2rtcChild = null;
    if (!shuttingDown && !expectedGo2rtcStop) {
      console.error(`[go2rtc] exited unexpectedly (code=${code}, signal=${signal})`);
    }
  });

  const ok = await waitForGo2rtc(10000);
  if (!ok) {
    throw new Error('go2rtc did not respond on local API port within 10s');
  }
}

async function stopGo2rtc() {
  if (!go2rtcChild) return;
  const child = go2rtcChild;
  go2rtcChild = null;
  go2rtcReady = false;
  expectedGo2rtcStop = true;

  await new Promise((resolve) => {
    const timer = setTimeout(() => {
      try {
        child.kill('SIGKILL');
      } catch {
        // ignore
      }
      resolve();
    }, 3000);

    child.once('exit', () => {
      clearTimeout(timer);
      resolve();
    });

    try {
      child.kill('SIGTERM');
    } catch {
      clearTimeout(timer);
      resolve();
    }
  });
  expectedGo2rtcStop = false;
}

async function restartGo2rtc() {
  await stopGo2rtc();
  await startGo2rtc();
}

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff'
  });
  res.end(body);
}

function readJsonBody(req, maxBytes = 32 * 1024) {
  return new Promise((resolve, reject) => {
    let total = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('Request body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid JSON payload'));
      }
    });
    req.on('error', reject);
  });
}

function sanitizeStreamsInfo(info) {
  if (!info || typeof info !== 'object') return {};
  const clean = {};
  for (const [name, stream] of Object.entries(info)) {
    const producers = Array.isArray(stream?.producers)
      ? stream.producers.map((p) => {
          const copy = { ...p };
          if (typeof copy.url === 'string') {
            try {
              const u = new URL(copy.url);
              if (u.searchParams.has('password')) u.searchParams.set('password', '***');
              if (u.searchParams.has('email')) u.searchParams.set('email', '***');
              if (u.searchParams.has('client_secret')) u.searchParams.set('client_secret', '***');
              copy.url = u.toString();
            } catch {
              copy.url = '[redacted]';
            }
          }
          return copy;
        })
      : [];
    clean[name] = { ...stream, producers };
  }
  return clean;
}
async function fetchLiveStreams() {
  try {
    const res = await fetch(`http://${GO2RTC_HOST}:${GO2RTC_API_PORT}/api/streams`);
    if (!res.ok) return {};
    return await res.json();
  } catch {
    return {};
  }
}

async function tryTuyaRegion(regionHost, email, password) {
  const qs = new URLSearchParams({
    region: regionHost,
    email,
    password
  });
  const res = await fetch(`http://${GO2RTC_HOST}:${GO2RTC_API_PORT}/api/tuya?${qs.toString()}`);
  const text = await res.text();

  if (res.ok) {
    const data = JSON.parse(text);
    const sources = Array.isArray(data?.sources) ? data.sources : [];
    return { status: 'ok', sources };
  }
  if (res.status === 404) {
    // Login succeeded on this region, but Tuya camera category filter returned 0 items
    return { status: 'no_cameras', message: text.trim() };
  }
  return { status: 'error', httpStatus: res.status, message: text.trim() };
}

async function handleTuyaConnect(req, res) {
  if (!go2rtcReady) {
    return sendJson(res, 503, { error: 'go2rtc is still starting. Retry in a moment.' });
  }

  let body;
  try {
    body = await readJsonBody(req);
  } catch (err) {
    return sendJson(res, 400, { error: err.message });
  }

  const email = String(body.email || '').trim();
  const password = String(body.password || '');
  const requestedRegion = String(body.region || 'auto').trim();
  const manualDeviceId = String(body.deviceId || '').trim();

  if (!email || !password) {
    return sendJson(res, 400, { error: 'Email and password are required.' });
  }

  const allHosts = TUYA_REGIONS.map((r) => r.host);
  const candidateHosts =
    requestedRegion === 'auto'
      ? allHosts
      : allHosts.includes(requestedRegion)
        ? [requestedRegion, ...allHosts.filter((h) => h !== requestedRegion)]
        : null;

  if (!candidateHosts) {
    return sendJson(res, 400, { error: `Unsupported region: ${requestedRegion}` });
  }

  let matchedRegion = null;
  let discoveredSources = [];
  let noCameraRegion = null;
  let lastError = 'Login failed';

  for (const host of candidateHosts) {
    const attempt = await tryTuyaRegion(host, email, password);
    if (attempt.status === 'ok' && attempt.sources.length > 0) {
      matchedRegion = host;
      discoveredSources = attempt.sources;
      break;
    }
    if (attempt.status === 'no_cameras') {
      if (!noCameraRegion) noCameraRegion = host;
    } else if (attempt.message) {
      lastError = attempt.message;
    }
  }

  // Fallback: login succeeded, but Babyline category wasn't in go2rtc's default filter -> use manual or LAN-detected deviceId
  if (!matchedRegion && noCameraRegion) {
    let fallbackId = manualDeviceId;
    if (!fallbackId) {
      const lanDevices = await discoverLocalTuyaDevices(4500);
      if (lanDevices.length > 0) {
        fallbackId = lanDevices[0].deviceId;
      }
    }
    if (fallbackId) {
      const q = new URLSearchParams({
        device_id: fallbackId,
        email,
        password
      });
      matchedRegion = noCameraRegion;
      discoveredSources = [
        {
          name: 'Babyline 8.4',
          url: `tuya://${noCameraRegion}?${q.toString()}`
        }
      ];
    } else {
      return sendJson(res, 404, {
        error:
          'Logged in to Tuya Smart, but no cameras were listed. Ensure the camera is paired in the Tuya Smart app (not Smart Life) and powered on.'
      });
    }
  }

  if (!matchedRegion || discoveredSources.length === 0) {
    return sendJson(res, 401, {
      error: `${lastError}. Double-check that you used your Tuya Smart email & password (not Smart Life or Lionelo Smart).`
    });
  }

  const usedSlugs = new Set();
  const cameras = [];
  const streamsMap = {};

  for (let i = 0; i < discoveredSources.length; i++) {
    const src = discoveredSources[i];
    const parsedUrl = new URL(src.url);
    const deviceId = parsedUrl.searchParams.get('device_id') || `cam_${i + 1}`;
    let baseSlug = slugify(src.name, `baby_cam_${i + 1}`);
    if (usedSlugs.has(baseSlug)) {
      baseSlug = `${baseSlug}_${i + 1}`;
    }
    usedSlugs.add(baseSlug);

    const hdName = `${baseSlug}_hd`;
    const sdName = `${baseSlug}_sd`;

    const sdUrl = new URL(src.url);
    sdUrl.searchParams.set('resolution', 'sd');

    streamsMap[hdName] = src.url;
    streamsMap[sdName] = sdUrl.toString();

    cameras.push({
      name: src.name || 'Babyline 8.4',
      slug: baseSlug,
      deviceId,
      region: matchedRegion,
      hdStream: hdName,
      sdStream: sdName,
      rtspHd: `rtsp://${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}/${hdName}`,
      rtspSd: `rtsp://${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}/${sdName}`
    });
  }

  fs.writeFileSync(GO2RTC_CONFIG_PATH, buildGo2rtcConfig(streamsMap), { mode: 0o600 });
  tightenPermissions(GO2RTC_CONFIG_PATH);
  await restartGo2rtc();

  writeLocalState({ region: matchedRegion, cameras });

  return sendJson(res, 200, {
    ok: true,
    region: matchedRegion,
    cameras
  });
}

async function handleTuyaDisconnect(res) {
  fs.writeFileSync(GO2RTC_CONFIG_PATH, buildGo2rtcConfig(), { mode: 0o600 });
  tightenPermissions(GO2RTC_CONFIG_PATH);
  if (fs.existsSync(LOCAL_STATE_PATH)) {
    fs.rmSync(LOCAL_STATE_PATH, { force: true });
  }
  await restartGo2rtc();
  return sendJson(res, 200, { ok: true });
}

function proxyHttpToGo2rtc(req, res, targetPath) {
  const headers = { ...req.headers, host: `${GO2RTC_HOST}:${GO2RTC_API_PORT}` };
  delete headers['accept-encoding']; // avoid double-encoding quirks on small local responses

  const proxyReq = http.request(
    {
      hostname: GO2RTC_HOST,
      port: GO2RTC_API_PORT,
      path: targetPath,
      method: req.method,
      headers
    },
    (proxyRes) => {
      res.writeHead(proxyRes.statusCode || 502, proxyRes.headers);
      proxyRes.pipe(res);
    }
  );

  proxyReq.on('error', (err) => {
    if (!res.headersSent) {
      sendJson(res, 502, { error: `go2rtc proxy error: ${err.message}` });
    }
  });

  req.pipe(proxyReq);
}

function serveStaticFile(reqPath, res) {
  const cleanRel = reqPath === '/' ? 'index.html' : reqPath.replace(/^\/+/, '');
  const resolved = path.resolve(PUBLIC_DIR, cleanRel);
  if (!resolved.startsWith(PUBLIC_DIR + path.sep) && resolved !== PUBLIC_DIR) {
    res.writeHead(403);
    res.end('Forbidden');
    return;
  }

  if (!fs.existsSync(resolved) || fs.statSync(resolved).isDirectory()) {
    res.writeHead(404);
    res.end('Not found');
    return;
  }

  const ext = path.extname(resolved).toLowerCase();
  res.writeHead(200, {
    'Content-Type': MIME_TYPES[ext] || 'application/octet-stream',
    'Cache-Control': 'no-cache',
    'X-Content-Type-Options': 'nosniff'
  });
  fs.createReadStream(resolved).pipe(res);
}

const server = http.createServer(async (req, res) => {
  try {
    const urlObj = new URL(req.url || '/', `http://${APP_HOST}:${activeAppPort}`);
    const pathname = urlObj.pathname;

    // Local app APIs
    if (pathname === '/api/status' && req.method === 'GET') {
      const state = readLocalState();
      const liveStreams = go2rtcReady ? await fetchLiveStreams() : {};
      const streamNames = Object.keys(liveStreams);

      // Reconcile if go2rtc.yaml already has streams configured outside .local-cameras.json
      let cameras = state.cameras;
      if (cameras.length === 0 && streamNames.length > 0) {
        cameras = streamNames.map((name) => ({
          name,
          slug: name,
          deviceId: '',
          region: state.region || '',
          hdStream: name,
          sdStream: name,
          rtspHd: `rtsp://${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}/${name}`,
          rtspSd: `rtsp://${GO2RTC_HOST}:${GO2RTC_RTSP_PORT}/${name}`
        }));
      }

      return sendJson(res, 200, {
        go2rtcReady,
        configured: cameras.length > 0,
        region: state.region,
        regions: TUYA_REGIONS,
        cameras
      });
    }

    if (pathname === '/api/lan-discover' && req.method === 'GET') {
      const devices = await discoverLocalTuyaDevices(4500);
      return sendJson(res, 200, { devices });
    }

    if (pathname === '/api/tuya/connect' && req.method === 'POST') {
      return await handleTuyaConnect(req, res);
    }

    if (pathname === '/api/tuya/disconnect' && req.method === 'POST') {
      return await handleTuyaDisconnect(res);
    }

    if (pathname === '/api/streams/info' && req.method === 'GET') {
      const info = go2rtcReady ? await fetchLiveStreams() : {};
      return sendJson(res, 200, sanitizeStreamsInfo(info));
    }

    // Proxy safe read/media paths to local go2rtc (never expose raw /api/config to browser)
    if (pathname.startsWith('/go2rtc/')) {
      const subPath = pathname.slice('/go2rtc'.length) + urlObj.search;
      if (
        subPath.startsWith('/video-rtc.js') ||
        subPath.startsWith('/api/webrtc') ||
        subPath.startsWith('/api/frame.jpeg') ||
        subPath.startsWith('/api/stream.') ||
        subPath.startsWith('/api/ws')
      ) {
        return proxyHttpToGo2rtc(req, res, subPath);
      }
      res.writeHead(403);
      res.end('Blocked');
      return;
    }

    if (req.method !== 'GET' && req.method !== 'HEAD') {
      res.writeHead(405);
      res.end('Method not allowed');
      return;
    }

    serveStaticFile(pathname, res);
  } catch (err) {
    console.error('[server]', err);
    if (!res.headersSent) {
      sendJson(res, 500, { error: 'Internal server error' });
    }
  }
});

// Proxy WebSocket upgrade for /go2rtc/api/ws -> go2rtc 127.0.0.1:1984/api/ws
server.on('upgrade', (req, clientSocket, head) => {
  const rawUrl = req.url || '/';
  if (!rawUrl.startsWith('/go2rtc/api/ws')) {
    clientSocket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
    clientSocket.destroy();
    return;
  }

  // Enforce local origin before rewriting Origin header for go2rtc's same-origin WS check
  const reqOrigin = req.headers.origin;
  const allowedOrigins = new Set([
    `http://${APP_HOST}:${activeAppPort}`,
    `http://localhost:${activeAppPort}`
  ]);
  if (reqOrigin && !allowedOrigins.has(reqOrigin)) {
    clientSocket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
    clientSocket.destroy();
    return;
  }

  const targetPath = rawUrl.slice('/go2rtc'.length);
  const upstream = net.connect(GO2RTC_API_PORT, GO2RTC_HOST, () => {
    const headerLines = [`${req.method} ${targetPath} HTTP/${req.httpVersion}`];
    for (let i = 0; i < req.rawHeaders.length; i += 2) {
      const key = req.rawHeaders[i];
      const val = req.rawHeaders[i + 1];
      const lower = key.toLowerCase();
      if (lower === 'host') {
        headerLines.push(`Host: ${GO2RTC_HOST}:${GO2RTC_API_PORT}`);
      } else if (lower === 'origin') {
        headerLines.push(`Origin: http://${GO2RTC_HOST}:${GO2RTC_API_PORT}`);
      } else {
        headerLines.push(`${key}: ${val}`);
      }
    }
    headerLines.push('', '');
    upstream.write(headerLines.join('\r\n'));
    if (head && head.length > 0) {
      upstream.write(head);
    }
    upstream.pipe(clientSocket);
    clientSocket.pipe(upstream);
  });

  upstream.on('error', () => {
    clientSocket.destroy();
  });
  clientSocket.on('error', () => {
    upstream.destroy();
  });
});

async function shutdown() {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log('\nShutting down Baby Monitor app...');
  server.close();
  await stopGo2rtc();
  process.exit(0);
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);

async function main() {
  await startGo2rtc();
  server.listen(APP_PORT, APP_HOST, () => {
    const addr = server.address();
    activeAppPort = typeof addr === 'object' && addr ? addr.port : APP_PORT;
    console.log(`READY_URL=http://${APP_HOST}:${activeAppPort}`);
    console.log(`Baby Monitor app running at http://${APP_HOST}:${activeAppPort}`);
  });
}

main().catch((err) => {
  console.error('Startup failed:', err.message);
  process.exit(1);
});

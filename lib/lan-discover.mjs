import dgram from 'node:dgram';
import crypto from 'node:crypto';

const TUYA_UDP_KEY = crypto.createHash('md5').update('yGAdlopoPVldABfn').digest();

function decryptBroadcast(buf) {
  // Standard Tuya 0x000055aa frame: 20-byte header, encrypted payload, 8-byte CRC+suffix
  if (buf.length < 36) return null;
  if (buf.readUInt32BE(0) !== 0x000055aa) return null;
  const payload = buf.subarray(20, buf.length - 8);
  if (payload.length === 0 || payload.length % 16 !== 0) return null;

  try {
    const decipher = crypto.createDecipheriv('aes-128-ecb', TUYA_UDP_KEY, null);
    decipher.setAutoPadding(true);
    const decrypted = Buffer.concat([decipher.update(payload), decipher.final()]).toString('utf8');
    return JSON.parse(decrypted);
  } catch {
    try {
      const decipher = crypto.createDecipheriv('aes-128-ecb', TUYA_UDP_KEY, null);
      decipher.setAutoPadding(false);
      const raw = Buffer.concat([decipher.update(payload), decipher.final()]).toString('utf8');
      const start = raw.indexOf('{');
      const end = raw.lastIndexOf('}');
      if (start !== -1 && end > start) {
        return JSON.parse(raw.slice(start, end + 1));
      }
    } catch {
      return null;
    }
  }
  return null;
}

/**
 * Passively listen for Tuya UDP 6667 beacons on the local LAN.
 * Returns deduplicated list of discovered Tuya devices.
 */
export function discoverLocalTuyaDevices(timeoutMs = 5500) {
  return new Promise((resolve) => {
    const found = new Map();
    const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
    let done = false;

    const finish = () => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      try {
        sock.close();
      } catch {
        // ignore close errors
      }
      resolve(Array.from(found.values()));
    };

    const timer = setTimeout(finish, timeoutMs);

    sock.on('error', () => finish());
    sock.on('message', (msg, rinfo) => {
      const parsed = decryptBroadcast(msg);
      if (parsed && parsed.gwId) {
        found.set(parsed.gwId, {
          deviceId: parsed.gwId,
          ip: parsed.ip || rinfo.address,
          productKey: parsed.productKey || '',
          version: parsed.version || ''
        });
      }
    });

    try {
      sock.bind(6667);
    } catch {
      finish();
    }
  });
}

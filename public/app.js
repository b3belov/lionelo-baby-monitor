import { VideoRTC } from '/go2rtc/video-rtc.js';

class BabyMonitorPlayer extends VideoRTC {
  constructor() {
    super();
    // Keep video and audio running when window is hidden or floating
    this.background = true;
    this.visibilityCheck = false;
    this.mode = 'webrtc,mse,hls,mjpeg';
    this.media = 'video,audio';
    this.onStateChange = null;
    this.onMediaStream = null;
  }

  oninit() {
    super.oninit();
    this.video.controls = false;
    this.video.playsInline = true;
    this.video.autoplay = true;
  }

  onconnect() {
    const started = super.onconnect();
    if (started && this.onStateChange) {
      this.onStateChange('connecting', 'Connecting…');
    }
    return started;
  }

  onopen() {
    const ok = super.onopen();
    this.onmessage.monitor = (msg) => {
      if (msg.type === 'error' && this.onStateChange) {
        this.onStateChange('error', msg.value || 'Stream error');
      } else if (
        (msg.type === 'mse' || msg.type === 'hls' || msg.type === 'mp4' || msg.type === 'mjpeg') &&
        this.onStateChange
      ) {
        this.onStateChange('live', `Live · ${msg.type.toUpperCase()}`);
      }
    };
    return ok;
  }

  onpcvideo(ev) {
    super.onpcvideo(ev);
    if (this.pcState !== WebSocket.CLOSED && this.onStateChange) {
      this.onStateChange('live', 'Live · WebRTC');
    }
    if (this.video?.srcObject && this.onMediaStream) {
      this.onMediaStream(this.video.srcObject);
    }
  }

  onclose() {
    if (this.onStateChange && this.wsURL) {
      this.onStateChange('connecting', 'Reconnecting…');
    }
    return super.onclose();
  }
}

if (!customElements.get('baby-monitor-player')) {
  customElements.define('baby-monitor-player', BabyMonitorPlayer);
}

const el = {
  topbar: document.getElementById('topbar'),
  statusDot: document.getElementById('status-dot'),
  statusText: document.getElementById('status-text'),
  cameraTitle: document.getElementById('camera-title'),
  cameraSelect: document.getElementById('camera-select'),
  btnHd: document.getElementById('btn-hd'),
  btnSd: document.getElementById('btn-sd'),
  stageShell: document.getElementById('stage-shell'),
  videoHost: document.getElementById('video-host'),
  emptyState: document.getElementById('empty-state'),
  lanHint: document.getElementById('lan-hint'),
  unmutePill: document.getElementById('unmute-pill'),
  alertBanner: document.getElementById('alert-banner'),
  miniHud: document.getElementById('mini-hud'),
  btnMiniMute: document.getElementById('btn-mini-mute'),
  miniMuteIconOn: document.getElementById('mini-mute-icon-on'),
  miniMuteIconOff: document.getElementById('mini-mute-icon-off'),
  btnMute: document.getElementById('btn-mute'),
  muteLabel: document.getElementById('mute-label'),
  muteIconOn: document.getElementById('mute-icon-on'),
  muteIconOff: document.getElementById('mute-icon-off'),
  volumeSlider: document.getElementById('volume-slider'),
  audioMeter: document.getElementById('audio-meter'),
  meterThresholdMark: document.getElementById('meter-threshold-mark'),
  alertGroup: document.getElementById('alert-group'),
  alertToggle: document.getElementById('alert-toggle'),
  alertThreshold: document.getElementById('alert-threshold'),
  btnMini: document.getElementById('btn-mini'),
  miniRestorePill: document.getElementById('mini-restore-pill'),
  btnPip: document.getElementById('btn-pip'),
  pipLabel: document.getElementById('pip-label'),
  btnSnapshot: document.getElementById('btn-snapshot'),
  btnFullscreen: document.getElementById('btn-fullscreen'),
  btnReconnect: document.getElementById('btn-reconnect'),
  btnCopyRtsp: document.getElementById('btn-copy-rtsp'),
  rtspLabel: document.getElementById('rtsp-label'),
  dialog: document.getElementById('connect-dialog'),
  connectForm: document.getElementById('connect-form'),
  tuyaEmail: document.getElementById('tuya-email'),
  tuyaPassword: document.getElementById('tuya-password'),
  btnTogglePw: document.getElementById('btn-toggle-pw'),
  tuyaRegion: document.getElementById('tuya-region'),
  tuyaDeviceId: document.getElementById('tuya-device-id'),
  connectError: document.getElementById('connect-error'),
  btnDisconnect: document.getElementById('btn-disconnect'),
  btnConnectSubmit: document.getElementById('btn-connect-submit')
};

const nativeBridge = window.webkit?.messageHandlers?.nativeApp || null;
const isNativeMac = Boolean(nativeBridge);

const state = {
  cameras: [],
  activeIndex: 0,
  quality: 'hd',
  player: null,
  audioCtx: null,
  analyser: null,
  meterRaf: 0,
  loudSince: 0,
  lastNotifiedAt: 0,
  statusKind: 'idle',
  statusText: 'Checking streamer…',
  alwaysOnTop: false,
  miniMode: false,
  soundAlertActive: false
};

function notifyNative(payload) {
  if (!nativeBridge) return;
  try {
    nativeBridge.postMessage(payload);
  } catch {
    // ignore native bridge errors
  }
}

function pushNativeState() {
  if (!isNativeMac) return;
  const video = state.player?.video;
  const muted = Boolean(!video || video.muted || video.volume === 0);
  notifyNative({
    type: 'state',
    configured: state.cameras.length > 0,
    cameraName: activeCamera()?.name || 'Babyline 8.4',
    statusKind: state.statusKind,
    statusText: state.statusText,
    quality: state.quality,
    muted,
    alwaysOnTop: state.alwaysOnTop,
    miniMode: state.miniMode,
    soundAlertActive: state.soundAlertActive
  });
}

function syncSliderFill(input) {
  const min = Number(input.min || 0);
  const max = Number(input.max || 100);
  const val = Number(input.value || 0);
  const pct = max > min ? ((val - min) / (max - min)) * 100 : 0;
  input.style.setProperty('--slider-pct', `${pct}%`);
}

function setStatus(kind, message) {
  state.statusKind = kind;
  state.statusText = message;
  el.statusDot.dataset.state = kind;
  el.statusText.textContent = message;
  pushNativeState();
}

function activeCamera() {
  return state.cameras[state.activeIndex] || null;
}

function activeStreamName() {
  const cam = activeCamera();
  if (!cam) return null;
  return state.quality === 'sd' ? cam.sdStream : cam.hdStream;
}

function activeRtspUrl() {
  const cam = activeCamera();
  if (!cam) return '';
  return state.quality === 'sd' ? cam.rtspSd : cam.rtspHd;
}

function setControlsEnabled(enabled) {
  const buttons = [
    el.btnHd,
    el.btnSd,
    el.btnMute,
    el.volumeSlider,
    el.btnMini,
    el.btnPip,
    el.btnSnapshot,
    el.btnFullscreen,
    el.btnReconnect,
    el.btnCopyRtsp
  ];
  for (const b of buttons) {
    b.disabled = !enabled;
  }
}

function syncAudioUi() {
  const video = state.player?.video;
  if (!video) return;
  const muted = video.muted || video.volume === 0;
  el.btnMute.setAttribute('aria-pressed', String(muted));
  el.btnMiniMute.setAttribute('aria-pressed', String(muted));
  el.muteLabel.textContent = muted ? 'Muted' : 'Mute';
  // SVGElement does not implement HTMLElement.hidden in WebKit; toggle class explicitly
  el.muteIconOn.classList.toggle('is-hidden', muted);
  el.muteIconOff.classList.toggle('is-hidden', !muted);
  el.miniMuteIconOn.classList.toggle('is-hidden', muted);
  el.miniMuteIconOff.classList.toggle('is-hidden', !muted);
  el.unmutePill.hidden = !muted;
  pushNativeState();
}

function stopAudioMeter() {
  if (state.meterRaf) {
    cancelAnimationFrame(state.meterRaf);
    state.meterRaf = 0;
  }
  if (state.audioCtx) {
    state.audioCtx.close().catch(() => {});
    state.audioCtx = null;
    state.analyser = null;
  }
  el.audioMeter.value = 0;
  el.audioMeter.classList.remove('hot');
  el.stageShell.classList.remove('sound-alert-active');
  el.alertBanner.hidden = true;
}

function startAudioMeter(mediaStream) {
  stopAudioMeter();
  if (!mediaStream || mediaStream.getAudioTracks().length === 0) return;

  const AudioCtx = window.AudioContext || window.webkitAudioContext;
  if (!AudioCtx) return;

  try {
    const ctx = new AudioCtx();
    const source = ctx.createMediaStreamSource(mediaStream);
    const analyser = ctx.createAnalyser();
    analyser.fftSize = 256;
    source.connect(analyser);
    state.audioCtx = ctx;
    state.analyser = analyser;

    const bins = new Uint8Array(analyser.frequencyBinCount);
    const tick = () => {
      if (!state.analyser) return;
      state.analyser.getByteTimeDomainData(bins);
      let sum = 0;
      for (let i = 0; i < bins.length; i++) {
        const norm = (bins[i] - 128) / 128;
        sum += norm * norm;
      }
      const rms = Math.sqrt(sum / bins.length);
      const level = Math.min(100, Math.round(rms * 320));
      const threshold = Number(el.alertThreshold.value);
      el.audioMeter.value = level;
      el.audioMeter.textContent = `${level}%`;
      el.audioMeter.classList.toggle('hot', level >= threshold);

      if (el.alertToggle.checked) {
        const now = Date.now();
        if (level >= threshold) {
          if (!state.loudSince) state.loudSince = now;
          if (now - state.loudSince >= 1200) {
            const wasActive = state.soundAlertActive;
            state.soundAlertActive = true;
            el.stageShell.classList.add('sound-alert-active');
            el.alertBanner.hidden = false;
            if (!wasActive) pushNativeState();
            if (now - state.lastNotifiedAt > 20000) {
              state.lastNotifiedAt = now;
              if (isNativeMac) {
                notifyNative({
                  type: 'soundAlert',
                  title: activeCamera()?.name || 'Babyline 8.4',
                  body: 'Sound detected in nursery'
                });
              } else if ('Notification' in window && Notification.permission === 'granted') {
                new Notification(`${activeCamera()?.name || 'Babyline 8.4'}`, {
                  body: 'Sound detected in nursery'
                });
              }
            }
          }
        } else {
          state.loudSince = 0;
          if (state.soundAlertActive) {
            state.soundAlertActive = false;
            pushNativeState();
          }
          el.stageShell.classList.remove('sound-alert-active');
          el.alertBanner.hidden = true;
        }
      } else {
        state.loudSince = 0;
        if (state.soundAlertActive) {
          state.soundAlertActive = false;
          pushNativeState();
        }
        el.stageShell.classList.remove('sound-alert-active');
        el.alertBanner.hidden = true;
      }

      state.meterRaf = requestAnimationFrame(tick);
    };
    state.meterRaf = requestAnimationFrame(tick);
  } catch {
    // Web Audio meter is optional; video/audio playback continues unaffected
  }
}

function mountPlayer() {
  const streamName = activeStreamName();
  const cam = activeCamera();
  stopAudioMeter();
  if (state.player) {
    state.player.ondisconnect();
    state.player = null;
  }
  el.videoHost.replaceChildren();

  if (!streamName || !cam) {
    el.emptyState.hidden = false;
    el.unmutePill.hidden = true;
    setControlsEnabled(false);
    setStatus('idle', 'Not connected');
    return;
  }

  el.emptyState.hidden = true;
  el.cameraTitle.textContent = cam.name || 'Babyline 8.4';
  setControlsEnabled(true);

  const player = document.createElement('baby-monitor-player');
  player.onStateChange = (kind, text) => {
    const qualityTag = state.quality.toUpperCase();
    setStatus(kind, kind === 'live' ? `${text} · ${qualityTag}` : text);
  };
  player.onMediaStream = (mediaStream) => {
    startAudioMeter(mediaStream);
  };

  el.videoHost.appendChild(player);
  state.player = player;

  player.video.volume = Number(el.volumeSlider.value) / 100;
  player.video.addEventListener('volumechange', syncAudioUi);
  player.video.addEventListener('playing', () => {
    syncAudioUi();
    if (state.audioCtx && state.audioCtx.state === 'suspended') {
      state.audioCtx.resume().catch(() => {});
    }
  });

  player.src = `/go2rtc/api/ws?src=${encodeURIComponent(streamName)}`;
  syncAudioUi();
}

function renderCameraSelector() {
  el.cameraSelect.replaceChildren();
  if (state.cameras.length <= 1) {
    el.cameraSelect.hidden = true;
    return;
  }
  state.cameras.forEach((cam, idx) => {
    const opt = document.createElement('option');
    opt.value = String(idx);
    opt.textContent = cam.name || `Camera ${idx + 1}`;
    el.cameraSelect.appendChild(opt);
  });
  el.cameraSelect.value = String(state.activeIndex);
  el.cameraSelect.hidden = false;
}

async function refreshStatus() {
  try {
    const res = await fetch('/api/status');
    const data = await res.json();
    state.cameras = data.cameras || [];
    state.activeIndex = 0;
    el.btnDisconnect.hidden = !data.configured;
    renderCameraSelector();
    if (data.configured) {
      mountPlayer();
    } else {
      mountPlayer();
      setStatus('idle', 'Sign in to Tuya Smart');
      discoverLanCamera();
    }
  } catch (err) {
    setStatus('error', `Local server error: ${err.message}`);
  }
}

async function discoverLanCamera() {
  try {
    const res = await fetch('/api/lan-discover');
    const data = await res.json();
    const first = data.devices?.[0];
    if (first) {
      el.lanHint.textContent = `Camera detected on Wi-Fi: ${first.ip} (Tuya v${first.version || '3.4'})`;
      if (!el.tuyaDeviceId.value) {
        el.tuyaDeviceId.value = first.deviceId;
      }
    } else {
      el.lanHint.textContent = 'Ready to connect via your Tuya Smart account.';
    }
  } catch {
    el.lanHint.textContent = 'Ready to connect via your Tuya Smart account.';
  }
}

function setQuality(q) {
  if (state.quality === q) return;
  state.quality = q;
  el.btnHd.setAttribute('aria-pressed', String(q === 'hd'));
  el.btnSd.setAttribute('aria-pressed', String(q === 'sd'));
  mountPlayer();
}

function enableSound() {
  const video = state.player?.video;
  if (!video) return;
  video.muted = false;
  if (video.volume === 0) {
    video.volume = 0.85;
    el.volumeSlider.value = '85';
    syncSliderFill(el.volumeSlider);
  }
  video.play().catch(() => {});
  if (state.audioCtx && state.audioCtx.state === 'suspended') {
    state.audioCtx.resume().catch(() => {});
  }
  syncAudioUi();
}

function toggleMuteState() {
  const video = state.player?.video;
  if (!video) return;
  if (video.muted || video.volume === 0) {
    enableSound();
  } else {
    video.muted = true;
    syncAudioUi();
  }
}

function setMiniMode(enabled) {
  state.miniMode = Boolean(enabled);
  document.documentElement.classList.toggle('mini-mode', state.miniMode);
  el.btnMini.setAttribute('aria-pressed', String(state.miniMode));
  el.miniHud.hidden = !state.miniMode;
  if (isNativeMac) {
    notifyNative({ type: 'setMiniMode', enabled: state.miniMode });
  }
  pushNativeState();
}

function setAlwaysOnTop(enabled) {
  state.alwaysOnTop = Boolean(enabled);
  if (isNativeMac) {
    el.btnPip.setAttribute('aria-pressed', String(state.alwaysOnTop));
    el.pipLabel.textContent = state.alwaysOnTop ? 'Pinned' : 'Float';
    notifyNative({ type: 'setAlwaysOnTop', enabled: state.alwaysOnTop });
  }
  pushNativeState();
}

// Button & control handlers
el.btnHd.addEventListener('click', () => setQuality('hd'));
el.btnSd.addEventListener('click', () => setQuality('sd'));
el.cameraSelect.addEventListener('change', () => {
  state.activeIndex = Number(el.cameraSelect.value) || 0;
  mountPlayer();
});

el.unmutePill.addEventListener('click', enableSound);
el.btnMute.addEventListener('click', toggleMuteState);
el.btnMiniMute.addEventListener('click', toggleMuteState);

el.volumeSlider.addEventListener('input', (e) => {
  syncSliderFill(e.target);
  const val = Number(e.target.value);
  const video = state.player?.video;
  if (!video) return;
  video.volume = val / 100;
  video.muted = val === 0;
  syncAudioUi();
});

el.alertThreshold.addEventListener('input', (e) => {
  syncSliderFill(e.target);
  el.meterThresholdMark.style.left = `${e.target.value}%`;
});

el.alertToggle.addEventListener('change', () => {
  el.alertGroup.classList.toggle('alert-enabled', el.alertToggle.checked);
  if (el.alertToggle.checked && !isNativeMac && 'Notification' in window && Notification.permission === 'default') {
    Notification.requestPermission().catch(() => {});
  }
  if (state.audioCtx && state.audioCtx.state === 'suspended') {
    state.audioCtx.resume().catch(() => {});
  }
});

el.btnMini.addEventListener('click', () => setMiniMode(!state.miniMode));
el.miniRestorePill.addEventListener('click', () => setMiniMode(false));

el.btnPip.addEventListener('click', async () => {
  if (isNativeMac) {
    setAlwaysOnTop(!state.alwaysOnTop);
    return;
  }
  const video = state.player?.video;
  if (!video) return;
  try {
    if (document.pictureInPictureElement) {
      await document.exitPictureInPicture();
    } else if (document.pictureInPictureEnabled && video.requestPictureInPicture) {
      await video.requestPictureInPicture();
    } else if (typeof video.webkitSetPresentationMode === 'function') {
      const next = video.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
      video.webkitSetPresentationMode(next);
    }
  } catch (err) {
    setStatus('error', `PiP unavailable: ${err.message}`);
  }
});

el.btnSnapshot.addEventListener('click', () => {
  const video = state.player?.video;
  if (!video || !video.videoWidth) return;
  const canvas = document.createElement('canvas');
  canvas.width = video.videoWidth;
  canvas.height = video.videoHeight;
  const ctx = canvas.getContext('2d');
  ctx.drawImage(video, 0, 0);
  const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
  const filename = `babyline-${stamp}.png`;
  const dataUrl = canvas.toDataURL('image/png');
  if (isNativeMac) {
    notifyNative({ type: 'snapshot', filename, dataUrl });
    el.btnSnapshot.setAttribute('aria-pressed', 'true');
    setTimeout(() => {
      el.btnSnapshot.setAttribute('aria-pressed', 'false');
    }, 900);
    return;
  }
  const a = document.createElement('a');
  a.href = dataUrl;
  a.download = filename;
  a.click();
});

el.btnFullscreen.addEventListener('click', async () => {
  try {
    if (document.fullscreenElement) {
      await document.exitFullscreen();
    } else if (el.stageShell.requestFullscreen) {
      await el.stageShell.requestFullscreen();
    } else if (state.player?.video?.webkitEnterFullscreen) {
      state.player.video.webkitEnterFullscreen();
    }
  } catch {
    // ignore fullscreen cancellation
  }
});

el.btnReconnect.addEventListener('click', () => mountPlayer());

el.btnCopyRtsp.addEventListener('click', async () => {
  const url = activeRtspUrl();
  if (!url) return;
  try {
    await navigator.clipboard.writeText(url);
    el.rtspLabel.textContent = 'Copied';
    setTimeout(() => {
      el.rtspLabel.textContent = 'RTSP';
    }, 1500);
  } catch {
    window.prompt('Local RTSP URL (VLC / IINA / OBS):', url);
  }
});

// Show/hide password toggle
el.btnTogglePw.addEventListener('click', () => {
  const showing = el.tuyaPassword.type === 'text';
  el.tuyaPassword.type = showing ? 'password' : 'text';
  el.btnTogglePw.setAttribute('aria-pressed', String(!showing));
  el.btnTogglePw.textContent = showing ? 'Show' : 'Hide';
});

// Reset dialog returnValue on close
el.dialog.addEventListener('close', () => {
  el.dialog.returnValue = '';
  el.connectError.hidden = true;
});

// Progressive enhancement fallbacks
if (!('switch' in HTMLInputElement.prototype)) {
  el.alertToggle.classList.add('switch-fallback');
  el.alertToggle.setAttribute('role', 'switch');
}

if (!('commandForElement' in HTMLButtonElement.prototype)) {
  for (const btn of document.querySelectorAll('button[command][commandfor]')) {
    btn.addEventListener('click', () => {
      const target = document.getElementById(btn.getAttribute('commandfor'));
      if (!(target instanceof HTMLDialogElement)) return;
      const cmd = btn.getAttribute('command');
      if (cmd === 'show-modal' && !target.open) target.showModal();
      if (cmd === 'close' && target.open) target.close();
    });
  }
}

if (!('closedBy' in HTMLDialogElement.prototype)) {
  const outside = (e, dialog) => {
    const r = dialog.getBoundingClientRect();
    return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
  };
  let pressedOutside = false;
  el.dialog.addEventListener('pointerdown', (e) => {
    pressedOutside = outside(e, el.dialog);
  });
  el.dialog.addEventListener('pointerup', (e) => {
    if (pressedOutside && outside(e, el.dialog)) el.dialog.close();
  });
}

// Native macOS unified titlebar drag & double-click zoom (never interferes with buttons/sliders)
if (isNativeMac) {
  document.documentElement.classList.add('native-mac');
  el.btnMini.hidden = false;
  el.pipLabel.textContent = 'Float';
  el.btnPip.setAttribute('aria-pressed', 'false');

  el.topbar.addEventListener('mousedown', (e) => {
    if (e.button !== 0) return;
    if (e.target.closest('button, input, select, a')) return;
    notifyNative({ type: 'startWindowDrag' });
  });

  el.topbar.addEventListener('dblclick', (e) => {
    if (e.target.closest('button, input, select, a')) return;
    notifyNative({ type: 'zoomWindow' });
  });

  el.stageShell.addEventListener('mousedown', (e) => {
    if (!state.miniMode || e.button !== 0) return;
    if (e.target.closest('button, input, select, a')) return;
    notifyNative({ type: 'startWindowDrag' });
  });
}

// Connect form submission
el.connectForm.addEventListener('submit', async (e) => {
  e.preventDefault();
  el.connectError.hidden = true;
  el.btnConnectSubmit.disabled = true;
  el.btnConnectSubmit.textContent = 'Connecting…';

  try {
    const res = await fetch('/api/tuya/connect', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email: el.tuyaEmail.value.trim(),
        password: el.tuyaPassword.value,
        region: el.tuyaRegion.value,
        deviceId: el.tuyaDeviceId.value.trim()
      })
    });
    const data = await res.json();
    if (!res.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }

    el.tuyaPassword.value = '';
    el.dialog.close('connected');
    await refreshStatus();
  } catch (err) {
    el.connectError.textContent = err.message;
    el.connectError.hidden = false;
  } finally {
    el.btnConnectSubmit.disabled = false;
    el.btnConnectSubmit.textContent = 'Connect Camera';
  }
});

el.btnDisconnect.addEventListener('click', async () => {
  el.btnDisconnect.disabled = true;
  try {
    await fetch('/api/tuya/disconnect', { method: 'POST' });
    el.dialog.close('disconnected');
    await refreshStatus();
  } finally {
    el.btnDisconnect.disabled = false;
  }
});

window.__babyMonitor = {
  toggleMute() {
    el.btnMute.click();
  },
  setQuality(q) {
    if (q === 'hd' || q === 'sd') setQuality(q);
  },
  reconnect() {
    mountPlayer();
  },
  setMiniMode(enabled) {
    setMiniMode(enabled);
  },
  syncAlwaysOnTop(enabled) {
    state.alwaysOnTop = Boolean(enabled);
    if (isNativeMac) {
      el.btnPip.setAttribute('aria-pressed', String(state.alwaysOnTop));
      el.pipLabel.textContent = state.alwaysOnTop ? 'Pinned' : 'Float';
    }
  },
  openAccount() {
    if (!el.dialog.open) el.dialog.showModal();
  }
};

window.addEventListener('beforeunload', () => {
  if (state.player) {
    state.player.ondisconnect();
  }
});

syncSliderFill(el.volumeSlider);
syncSliderFill(el.alertThreshold);
el.meterThresholdMark.style.left = `${el.alertThreshold.value}%`;
refreshStatus();

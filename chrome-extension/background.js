// Eave Subtitles service worker.
//
// Owns the native messaging port to the Eave app and relays subtitle frames
// from content scripts. Service workers are short-lived in MV3; every content
// message wakes this worker, and message traffic keeps the port healthy, so
// the reconnect path below exists mostly for Eave being closed or quitting.
//
// The badge is the bridge's status light, driven to one of three states so a
// stalled setup can be read without opening a debugger:
//   ON  (green) -- Eave answered over the socket
//   OFF (gray)  -- no port, or the port closed
//   ERR (red)   -- Eave answered but reports itself unreachable

const HOST_NAME = 'com.eave.subtitles';
const INITIAL_RETRY_MS = 1000;
const MAX_RETRY_MS = 15000;

let port = null;
let retryTimer = null;
let retryDelay = INITIAL_RETRY_MS;

function setBadge(text, color) {
  try {
    chrome.action.setBadgeText({ text });
    chrome.action.setBadgeBackgroundColor({ color });
  } catch (e) {
    console.error('badge update failed:', e && e.message);
  }
}

function markConnected(on) {
  setBadge(on ? 'ON' : 'OFF', on ? '#34c759' : '#8e8e93');
}

function scheduleReconnect() {
  if (retryTimer) return;
  retryTimer = setTimeout(() => {
    retryTimer = null;
    connect();
  }, retryDelay);
  retryDelay = Math.min(retryDelay * 2, MAX_RETRY_MS);
}

function connect() {
  if (port) return;
  retryDelay = INITIAL_RETRY_MS;
  try {
    port = chrome.runtime.connectNative(HOST_NAME);
  } catch (e) {
    port = null;
    markConnected(false);
    console.error('connectNative threw:', e && e.message);
    scheduleReconnect();
    return;
  }
  port.onMessage.addListener((msg) => {
    if (msg && typeof msg.connected === 'boolean') {
      markConnected(msg.connected);
    }
  });
  port.onDisconnect.addListener(() => {
    // lastError explains spawn failures (missing manifest, wrong origin,
    // unexecutable host) -- without reading it here Chrome discards it.
    const err = chrome.runtime.lastError;
    console.error('native host disconnected:', err ? err.message : 'no error');
    port = null;
    markConnected(false);
    scheduleReconnect();
  });
  console.info('native port opened');
}

chrome.runtime.onMessage.addListener((msg, sender, respond) => {
  // 'subtitle' carries caption lines; 'diag' is the bridge-health report the
  // app logs in debug builds. Everything else is not ours.
  if (!msg || (msg.type !== 'subtitle' && msg.type !== 'diag')) return;
  connect();
  if (port) {
    try {
      port.postMessage(msg);
    } catch (e) {
      // The port died between connect and post; the next content tick retries.
      port = null;
    }
  }
});

connect();

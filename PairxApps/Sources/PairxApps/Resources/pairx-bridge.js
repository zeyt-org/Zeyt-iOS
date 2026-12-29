// The page side of the Pairx apps bridge, one file for iOS, Android and the
// computer. It runs before the app's own code: iOS adds it as a document-start user script, Android and the computer put it
// into the served HTML right after the CSP <meta>. The host replaces the seed placeholder below with JSON.
(() => {
  'use strict';
  if (Object.prototype.hasOwnProperty.call(window, 'pairx')) return;
  const seed = /*PAIRX_SEED*/{};
  const ios = !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pairx);
  const android = typeof window.pairxBridge === 'object' && window.pairxBridge !== null;

  // Defence in depth: the sandbox itself takes WebRTC away, this does it once more for the page.
  for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription',
    'RTCIceCandidate', 'RTCRtpSender', 'RTCRtpReceiver', 'RTCRtpTransceiver', 'RTCDtlsTransport',
    'RTCIceTransport', 'RTCSctpTransport', 'RTCCertificate']) {
    try { Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false }); } catch (e) {}
  }
  // Links never leave the sandbox, so their default action is cancelled before the page sees the click; only a jump
  // within the document ("#part") stays.
  const linkOf = (node) => (node && node.closest ? node.closest('a, area') : null);
  const leaves = (link) => {
    const href = link.getAttribute('href') ?? link.getAttribute('xlink:href');
    return href !== null && !(href.startsWith('#') && !link.hasAttribute('target'));
  };
  const guard = (event) => { const link = linkOf(event.target); if (link && leaves(link)) event.preventDefault(); };
  window.addEventListener('click', guard, true);
  window.addEventListener('auxclick', guard, true);
  // A link outside the document is clicked without passing through window, so the listener above never sees it.
  const click = HTMLElement.prototype.click;
  const dispatch = EventTarget.prototype.dispatchEvent;
  const detached = (target) => { const link = linkOf(target); return !!link && !link.isConnected && leaves(link); };
  try {
    Object.defineProperty(HTMLElement.prototype, 'click', { configurable: false, writable: false,
      value: function () { if (!detached(this)) return click.call(this); } });
    Object.defineProperty(EventTarget.prototype, 'dispatchEvent', { configurable: false, writable: false,
      value: function (event) {
        if (event && (event.type === 'click' || event.type === 'auxclick') && detached(this)) return false;
        return dispatch.call(this, event);
      } });
  } catch (e) {}
  // Frame elements do not hand out their window or document.
  for (const name of ['HTMLIFrameElement', 'HTMLFrameElement', 'HTMLObjectElement']) {
    const proto = window[name] && window[name].prototype;
    if (!proto) continue;
    for (const property of ['contentWindow', 'contentDocument']) {
      try { Object.defineProperty(proto, property, { get() { return null; }, configurable: false }); } catch (e) {}
    }
  }
  for (const name of ['HTMLObjectElement', 'HTMLEmbedElement', 'HTMLIFrameElement', 'HTMLFrameElement']) {
    const proto = window[name] && window[name].prototype;
    if (proto && 'getSVGDocument' in proto) {
      try { Object.defineProperty(proto, 'getSVGDocument', { value() { return null; }, writable: false, configurable: false }); } catch (e) {}
    }
  }
  if (!ios && !android) return;

  const pending = new Map();
  const listeners = new Map();
  let next = 1;

  // An error of the app's own listener must reach window.onerror with its message. Where this script is in the page
  // (Android, the emulator) rethrowing it from here does that. On iOS this is a user script, whose errors WebKit mutes to
  // «Script error.», so it goes through reportError; Chrome would mute that one for an app file of the emulator's opaque
  // origin (scenario events).
  const reportError = ios && typeof window.reportError === 'function' ? window.reportError.bind(window) : null;
  const report = (e) => { if (reportError) reportError(e); else setTimeout(() => { throw e; }); };

  function failure(error) {
    const code = (error && typeof error.code === 'string') ? error.code : 'internal';
    const err = new Error((error && typeof error.message === 'string' && error.message) || code);
    err.code = code;
    return err;
  }

  function deliver(message) {
    if (!message || typeof message !== 'object') return;
    if (typeof message.id === 'number') {
      const call = pending.get(message.id);
      if (!call) return;
      pending.delete(message.id);
      if (message.error) call.reject(failure(message.error)); else call.resolve(message.result);
      return;
    }
    if (typeof message.event === 'string') {
      for (const callback of (listeners.get(message.event) || []).slice()) {
        try { callback(message.data); } catch (e) { report(e); }
      }
    }
  }

  const send = ios
    ? (message) => window.webkit.messageHandlers.pairx.postMessage(message).then(deliver,
        (e) => deliver({ id: message.id, error: { code: 'internal', message: String(e) } }))
    : (message) => window.pairxBridge.postMessage(JSON.stringify(message));
  if (android) {
    window.pairxBridge.onmessage = (event) => { try { deliver(JSON.parse(event.data)); } catch (e) {} };
  }

  function call(method, params) {
    const id = next++;
    const message = { pairx: 1, id, method: String(method), params: params === undefined ? {} : params };
    return new Promise((resolve, reject) => {
      pending.set(id, { resolve, reject });
      try { send(message); } catch (e) { pending.delete(id); reject(failure({ code: 'internal', message: String(e) })); }
    });
  }

  function on(name, callback) {
    if (typeof callback !== 'function') throw new TypeError('callback');
    const list = listeners.get(name) || [];
    list.push(callback);
    listeners.set(name, list);
    return () => { const at = list.indexOf(callback); if (at >= 0) list.splice(at, 1); };
  }

  // localStorage is the app's private store (`private` in the manifest): kept by Pairx, so it survives the
  // closing of the sandbox and moves between devices. It is a convenience, not a security boundary.
  // Counted as the service counts it (storage.rs `size`): the items as JSON, in UTF-8 bytes. Counted in characters, a
  // page could keep more than the service takes (Cyrillic is two bytes a letter) and the save failed without a word.
  const LIMIT = 256 * 1024;
  const encoder = new TextEncoder();
  function makeStorage(entries, persist) {
    const data = new Map(Object.entries(entries || {}).map(([k, v]) => [String(k), String(v)]));
    let timer = null;
    const size = () => encoder.encode(JSON.stringify(Object.fromEntries(data))).length;
    const changed = () => {
      if (!persist || timer) return;
      timer = setTimeout(() => { timer = null; call('storage.private.set', { items: Object.fromEntries(data) }).catch(() => {}); }, 200);
    };
    return Object.freeze({
      get length() { return data.size; },
      key(i) { const keys = Array.from(data.keys()); return i >= 0 && i < keys.length ? keys[i] : null; },
      getItem(k) { k = String(k); return data.has(k) ? data.get(k) : null; },
      setItem(k, v) {
        k = String(k); v = String(v);
        const before = data.get(k);
        data.set(k, v);
        if (size() > LIMIT) {
          if (before === undefined) data.delete(k); else data.set(k, before);
          throw new DOMException('The quota has been exceeded.', 'QuotaExceededError');
        }
        changed();
      },
      removeItem(k) { if (data.delete(String(k))) changed(); },
      clear() { if (data.size) { data.clear(); changed(); } },
    });
  }
  try { Object.defineProperty(window, 'localStorage', { value: makeStorage(seed.private, true), configurable: false }); } catch (e) {}
  try { Object.defineProperty(window, 'sessionStorage', { value: makeStorage({}, false), configurable: false }); } catch (e) {}

  const api = Object.freeze({ version: '1.5', call, on, launch: Object.freeze(seed.launch || {}) });
  Object.defineProperty(window, 'pairx', { value: api, writable: false, configurable: false });
  if (ios) Object.defineProperty(window, '__pairxEvent', { value: deliver, writable: false, configurable: false });
  if (android) { try { window.pairxBridge.postMessage(JSON.stringify({ pairx: 1, id: 0, method: 'bridge.hello', params: {} })); } catch (e) {} }
})();

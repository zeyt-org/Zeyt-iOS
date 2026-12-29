import Foundation

/// The script every page and frame gets: it finds the film, reports what the person does with it and carries out
/// the room's commands.
///
/// One text for iPhone, Mac and Android: `core/browser/WatchVideoBridge.kt` holds the same one, and
/// `WatchVideoBridgeTests` compares the two. Change both.
public enum WatchVideoBridge {
    public static let handlerName = "zeytWatch"

    /// - Parameter mobile: the system pauses a page's video in the background, which is not a person pressing pause.
    public static func script(token: String, mobile: Bool) -> String {
        source + "(" + json(["token": token, "mobile": mobile]) + ");"
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    static let source = #"""
(function(CONFIG) {
  if (window.__zeytWatch) return;
  var FRAME_ID = Math.random().toString(36).slice(2, 12);
  var MOBILE = !!CONFIG.mobile;
  var DEEP = !!CONFIG.sameOriginFrames;
  // A film and the same film in another quality differ by a second or two; an advert is short.
  var SHORT_MEDIA_SEC = 240;
  var DRIFT_MS = 200, OWN_DRIFT_MS = 300, SOFT_DRIFT_MS = 150, SETTLED_DRIFT_MS = 40, HARD_DRIFT_MS = 1800, START_DRIFT_MS = 800;
  var TICK_MS = 1000;

  var enabled = false;
  var videos = [], current = null;
  var bound = new WeakSet(), observed = new WeakSet();
  // What the room plays: {status, posMs, rate, at, media, gen}. gen > 0 came from the room, 0 is this person's own.
  var target = null, applied = false, held = false, changed = false, appliedMedia = 0, applyAfter = 0, retries = 0, mismatched = 0;
  var nudged = 0, mySeek = null, probe = null, seekBackoff = 0, lastHardSeek = -1e9;
  var ownActionAt = -1e9, gestureAt = -1e9, loadedAt = -1e9, blocked = false;
  var suspended = false, pauseTimer = null, pausedTicks = 0, lastState = null;
  var buffering = false, bufferingTimer = null, scanTimer = null, ticker = null, lastPresence = '';

  // On Android the page's own code runs in the same world, after this: whatever handles the token is taken now, and the
  // token is only ever written into objects without a prototype, where no setter of the page's can read it.
  var stringify = JSON.stringify, invoke = Reflect.apply, bare = Object.create, ownKeys = Object.keys;
  var widthGetter = (Object.getOwnPropertyDescriptor(window, 'innerWidth') || {}).get;
  var heightGetter = (Object.getOwnPropertyDescriptor(window, 'innerHeight') || {}).get;
  var webkitPort = null, androidPort = null, androidSend = null;
  try { webkitPort = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.zeytWatch; } catch (_) {}
  if (!webkitPort) androidPort = window.ZeytWatchNative || null;
  if (androidPort) androidSend = androidPort.postMessage;

  // A player loses time at every start, seek and change of speed: this many milliseconds to begin with, then as
  // measured here. WebKit stalls for 0.3-0.4 s when the speed leaves 1.0, so there only a seek is worth it.
  var SPEED_IS_FREE = !webkitPort;
  var loss = SPEED_IS_FREE ? { start: 100, warm: 120, cold: 400, rate: 0, plain: 0 } : { start: 150, warm: 350, cold: 600, rate: 300, plain: 50 };

  function now() { return performance.now(); }
  function clamp(v, lo, hi) { return Math.min(Math.max(v, lo), hi); }
  function safeRate(r) { return clamp(isFinite(r) && r > 0 ? r : 1, 0.25, 2); }
  function near(a, b) { return Math.abs(a - b) < 0.011; }
  function gestureWithin(ms) { return now() - gestureAt < ms; }

  function post(kind, fields) {
    var m = bare(null);
    // `for in` would also bring what the page has added to every object: a `toJSON` of its own, handed the token.
    var names = ownKeys(fields || m);
    for (var i = 0; i < names.length; i++) m[names[i]] = fields[names[i]];
    m.kind = kind;
    m.frame_id = FRAME_ID;
    m.token = CONFIG.token;
    try {
      if (webkitPort) webkitPort.postMessage(m);
      else if (androidPort) invoke(androidSend, androidPort, [stringify(m)]);
    } catch (_) {}
  }

  // ---- Finding the video

  function collect() {
    var found = [], seen = new Set(), roots = new Set(), visited = 0;
    var MAX_VISITED = 4000, MAX_SHADOW_DEPTH = 8;
    function add(v) { if (v && !seen.has(v)) { seen.add(v); found.push(v); } }
    function watch(root) {
      if (observed.has(root)) return;
      observed.add(root);
      try { observer.observe(root, { childList: true, subtree: true }); } catch (_) {}
    }
    function walk(root, depth) {
      if (!root || roots.has(root) || depth > MAX_SHADOW_DEPTH) return;
      roots.add(root);
      watch(root);
      var list = root.querySelectorAll('video');
      for (var i = 0; i < list.length; i++) add(list[i]);
      var stack = [root];
      while (stack.length > 0 && visited < MAX_VISITED) {
        var el = stack.pop().firstElementChild;
        for (; el && visited < MAX_VISITED; el = el.nextElementSibling) {
          visited++;
          if (el.shadowRoot) walk(el.shadowRoot, depth + 1);
          if (DEEP && el.tagName === 'IFRAME') {
            try { if (el.contentDocument) walk(el.contentDocument, depth + 1); } catch (_) {}
          }
          if (el.firstElementChild) stack.push(el);
        }
      }
    }
    walk(document, 0);
    videos = found;
  }

  /// A video is not larger than the frame it is in, whatever the frame says about it.
  function within(size, getter) {
    var limit = getter ? invoke(getter, window, []) : 0;
    // WebKit counts the part of the page that is on screen when the person has zoomed in.
    if (webkitPort && window.visualViewport) limit *= window.visualViewport.scale || 1;
    return Math.max(0, limit > 0 ? Math.min(size, limit) : size);
  }
  function score(v) {
    var r = v.getBoundingClientRect();
    var s = Math.max(1, within(r.width, widthGetter) * within(r.height, heightGetter));
    if (!v.currentSrc && !v.src && (v.readyState || 0) === 0) s *= 0.05;
    if (v.muted && v.loop) s *= 0.05;
    if (!v.paused && !v.ended) s *= v.muted ? 2 : 4;
    return s;
  }

  /// The film: the largest video, with a preference for the one that plays and for the one chosen before.
  function primary() {
    var best = null, bestScore = -1;
    for (var i = 0; i < videos.length; i++) {
      var v = videos[i];
      if (!v.isConnected) continue;
      var s = score(v) * (v === current ? 1.5 : 1);
      if (s > bestScore) { best = v; bestScore = s; }
    }
    if (best !== current) {
      current = best;
      mySeek = null;
      nudged = 0;
      if (target && applied) applied = false;
    }
    return best;
  }

  function postPresence() {
    var v = primary();
    var playing = !!(v && !v.paused && !v.ended);
    var muted = !!(v && (v.muted || v.volume === 0));
    var weight = v ? Math.round(Math.log2(score(v) + 1) * 2) : 0;
    var sig = [v ? 1 : 0, playing, muted, weight].join(':');
    if (sig === lastPresence) return;
    lastPresence = sig;
    post('presence', { has_video: !!v, is_playing: playing, is_muted: muted, score: weight });
  }

  // ---- What is playing: a hint for telling an advert from the film, never an identity

  function mediaOf(v) {
    var d = v.duration;
    if (d === Infinity || d > 1e6) return -1;
    return d > 0 ? Math.max(1, Math.round(d)) : 0;
  }
  function mediaText(m) { return m === -1 ? 'v1:live' : (m > 0 ? 'v1:d' + m : ''); }
  function parseMedia(s) {
    if (s === 'v1:live') return -1;
    if (typeof s !== 'string' || s.indexOf('v1:d') !== 0) return 0;
    var n = parseInt(s.slice(4), 10);
    return n > 0 ? n : 0;
  }
  function differs(a, b) {
    if (a === 0 || b === 0 || a === b) return false;
    if (a === -1 || b === -1) return true;
    return Math.abs(a - b) > Math.max(3, 0.02 * Math.max(a, b));
  }
  function isShort(m) { return m > 0 && m < SHORT_MEDIA_SEC; }
  /// One side shows a short clip, the other something else: a position must not be carried across.
  function otherMedia(a, b) { return differs(a, b) && (isShort(a) || isShort(b)); }

  // ---- Position

  function expectedMs() {
    if (target.status !== 'playing') return target.posMs;
    return target.posMs + Math.max(0, now() - target.at) * target.rate;
  }
  function nearEnd(v) { return v.ended || (v.duration > 0 && isFinite(v.duration) && v.duration - v.currentTime < 0.25); }
  function positionMs(v) { return clamp(Math.round((v.currentTime || 0) * 1000), 0, 86399999); }
  function roomRate(v) { return nudged && near(v.playbackRate, nudged) ? target.rate : safeRate(v.playbackRate); }

  function setRate(v, rate) { if (!near(v.playbackRate, rate)) v.playbackRate = rate; }
  function restoreRate() {
    if (nudged && current && target && near(current.playbackRate, nudged)) setRate(current, target.rate);
    nudged = 0;
  }

  function inBuffer(v, sec) {
    try {
      for (var i = 0; i < v.buffered.length; i++) {
        if (sec >= v.buffered.start(i) && sec < v.buffered.end(i) - 0.5) return true;
      }
    } catch (_) {}
    return false;
  }
  /// The place to aim at so that, once the player runs again, it is where the room is.
  function seekTo(v, sec, running, kind) {
    kind = !inBuffer(v, sec) ? 'cold' : (kind || 'warm');
    if (running) sec += loss[kind] / 1000 * target.rate;
    if (v.duration > 0 && isFinite(v.duration)) sec = Math.min(sec, v.duration);
    probe = running ? { kind: kind, at: 0 } : null;
    mySeek = { sec: sec, at: now() };
    v.currentTime = sec;
  }
  /// The player runs again: look how much it really lost once it has settled. A seek goes on costing time for a second
  /// and more; measured sooner it looks cheap, and the next one misses again.
  function running(v) {
    if (!probe || probe.at || v !== current || v.paused || v.seeking || v.readyState < 3) return;
    probe.at = now() + 1500;
    setTimeout(measure, 1510);
  }
  function measure() {
    var v = current, p = probe;
    if (!p || !p.at || now() < p.at) return;
    probe = null;
    if (!enabled || !v || !target || !applied || target.status !== 'playing' || v.paused || v.seeking || buffering ||
        mediaOf(v) === -1 || nearEnd(v)) return;
    var off = expectedMs() - (v.currentTime || 0) * 1000;
    loss[p.kind] = clamp(loss[p.kind] + 0.7 * off / target.rate, 0, 4000);
    // The place this person chose had to load first: the room starts from it, not from where it would be by now.
    if (target.gen === 0 && off > START_DRIFT_MS) report(v, 'playing');
    else correctDrift(v);
  }
  function startPlaying(v) {
    ownActionAt = now();
    var p = v.play();
    if (p && p.catch) p.catch(function(e) { if (e && e.name === 'NotAllowedError') blocked = true; });
  }

  // ---- The room's command on this page

  function tryApply() {
    if (!enabled || !target || applied || now() < applyAfter) return;
    var v = primary();
    if (!v || (v.readyState || 0) < 1) return;
    var media = mediaOf(v);
    if (otherMedia(media, target.media) || (changed && differs(media, appliedMedia))) { held = true; return; }
    held = changed = false;
    var playing = target.status === 'playing', live = media === -1;
    var ms = expectedMs();
    // The room ran past the end of the film: stay there. play() would start it over, for everybody.
    var over = playing && media > 0 && ms >= v.duration * 1000 - 250;
    if (over) ms = v.duration * 1000;
    nudged = 0;
    try {
      var limit = !playing ? 100 : (v.paused ? 60 : (SPEED_IS_FREE ? START_DRIFT_MS : DRIFT_MS));
      if (!live && Math.abs((v.currentTime || 0) * 1000 - ms) > limit) {
        seekTo(v, ms / 1000, playing && !over, v.paused ? 'start' : 'warm');
        lastHardSeek = now();
        seekBackoff = 0;
      } else if (playing && !over && v.paused) {
        probe = { kind: 'start', at: 0 };
      }
      setRate(v, target.rate);
      if (playing && !over && v.paused) startPlaying(v);
      else if (!playing && !v.paused) { ownActionAt = now(); v.pause(); }
    } catch (_) { return; }
    applied = true;
    suspended = false;
    appliedMedia = media;
    if (!playing) stopBuffering();
    postPresence();
  }

  function apply(c) {
    cancelPause();
    target = {
      status: c.status === 'playing' ? 'playing' : 'paused',
      posMs: Math.max(0, Number(c.pos) || 0),
      rate: safeRate(Number(c.rate)),
      // The web view may have slept since the command was sent.
      at: now() - clamp(Date.now() - (Number(c.sent) || Date.now()), 0, 864e5),
      media: parseMedia(c.media),
      gen: Number(c.gen) || 1
    };
    applied = held = changed = blocked = false;
    applyAfter = retries = mismatched = 0;
    scan();
  }

  function clear() {
    restoreRate();
    cancelPause();
    target = mySeek = probe = lastState = null;
    applied = held = changed = blocked = suspended = false;
    appliedMedia = applyAfter = retries = pausedTicks = 0;
    stopBuffering();
  }

  // ---- What the person does here

  /// `kind` is what the player is about to lose time to: the room gets the place it will run from.
  function report(v, status, kind) {
    var media = mediaOf(v);
    var rate = target ? roomRate(v) : safeRate(v.playbackRate);
    if (kind === 'rate' && near(rate, 1)) kind = 'plain';
    // Back to the plain speed after a correction, and down to 2x: the room knows nothing faster.
    setRate(v, rate);
    nudged = 0;
    probe = status === 'playing' && kind ? { kind: kind, at: 0 } : null;
    var lead = probe && media !== -1 ? Math.round(loss[kind] * rate) : 0;
    target = { status: status, posMs: Math.max(0, positionMs(v) - lead), rate: rate, at: now(), media: media, gen: 0 };
    applied = true;
    held = changed = false;
    appliedMedia = media;
    retries = mismatched = 0;
    post('playback', { status: status, position_ms: target.posMs, rate: rate, media_id: mediaText(media) });
    running(v);
  }

  /// This page's state while the room has none: only the host's, or the one who opened the page, is taken.
  function offerState(v) {
    var media = mediaOf(v);
    if (media === 0 || v.readyState < 2 || v.seeking || nearEnd(v)) return;
    // An advert inside the film the room already knows does not replace the film.
    if (target && isShort(media) && !isShort(appliedMedia || target.media)) return;
    var status = v.paused ? 'paused' : 'playing';
    lastState = { status: status, posMs: positionMs(v), rate: safeRate(v.playbackRate), at: now(), media: media, gen: 0 };
    post('state', { status: status, position_ms: lastState.posMs, rate: lastState.rate, media_id: mediaText(media) });
  }
  function adopt() {
    if (!lastState) return;
    restoreRate();
    target = lastState;
    applied = true;
    held = changed = false;
    appliedMedia = target.media;
  }

  var LOSS_OF = { play: 'start', seeked: 'warm', ratechange: 'rate' };

  function changedHere(v, event) {
    if (!enabled || v !== primary()) return;
    if (event === 'pause' && nearEnd(v)) return;
    if (target && !applied && !(held && gestureWithin(1500))) return;
    if (event === 'seeked' && mySeek) {
      var mine = Math.abs(v.currentTime - mySeek.sec) < 1.5;
      mySeek = null;
      if (mine) { running(v); return; }
    }
    var status = v.paused ? 'paused' : 'playing';
    if (!target) {
      // Nobody has set a position yet. A page that starts by itself is not a person pressing play.
      if (gestureWithin(3000)) report(v, status, LOSS_OF[event]); else offerState(v);
      return;
    }
    if (applied) {
      var sameStatus = status === target.status;
      var same = sameStatus && near(roomRate(v), target.rate);
      if (same && event === 'seeked') same = Math.abs(positionMs(v) - expectedMs()) < (v.paused ? 250 : 700);
      // The state the room already has: an echo of its own command, or the player's inner pause and play.
      if (same) return;
      if (event !== 'seeked' && v.seeking && sameStatus) return;
      if (target.gen > 0 && !gestureWithin(1500) &&
          (now() - loadedAt < 3000 || (!sameStatus && now() - ownActionAt < 700))) {
        // The site undoes the command (its own resume position, an autoplay rule): repeat it, do not tell the room.
        applied = false;
        applyAfter = now() + 500;
        return;
      }
    }
    if (status === 'paused') stopBuffering();
    report(v, status, LOSS_OF[event]);
  }

  function inPictureInPicture(v) {
    return v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === v;
  }
  function cancelPause() { if (pauseTimer !== null) { clearTimeout(pauseTimer); pauseTimer = null; } }

  /// A phone pauses the video when the app goes to the background. That is not a wish to pause it for everybody:
  /// wait a moment to see whether the page is being hidden, and catch up with the room on return.
  function onPause(v) {
    if (!MOBILE || inPictureInPicture(v) || gestureWithin(1200)) { changedHere(v, 'pause'); return; }
    if (v !== primary()) return;
    if (document.hidden) { suspended = true; return; }
    cancelPause();
    var since = now(), wall = Date.now();
    pauseTimer = setTimeout(function() {
      pauseTimer = null;
      if (!v.paused) return;
      if (document.hidden) { suspended = true; return; }
      if (now() - since > 2000 || Date.now() - wall > 2000) { suspended = true; resume(); return; }
      changedHere(v, 'pause');
    }, 350);
  }
  function resume() {
    if (!suspended || document.hidden) return;
    suspended = false;
    if (target) { applied = false; applyAfter = 0; tryApply(); }
  }

  function setBuffering(on) {
    if (on === buffering) return;
    buffering = on;
    post('buffering', { buffering: on });
  }
  function stopBuffering() {
    if (bufferingTimer !== null) { clearTimeout(bufferingTimer); bufferingTimer = null; }
    setBuffering(false);
  }
  /// `stalled` also fires while the film plays from its buffer: only a video that cannot go on counts.
  function onWaiting(v) {
    if (!enabled || v !== primary() || v.paused || v.ended || buffering || bufferingTimer !== null) return;
    bufferingTimer = setTimeout(function() {
      bufferingTimer = null;
      if (enabled && v === primary() && !v.paused && !v.ended && v.readyState < 3) setBuffering(true);
    }, 500);
  }

  function onLoaded(v) {
    if (v !== primary()) return;
    loadedAt = now();
    mySeek = null;
    if (target && applied) {
      // Another source in the same player: an advert, the next episode, or the same film again.
      applied = false;
      changed = differs(mediaOf(v), appliedMedia);
      // A single-page site changes the address and the source together: let the address get through first. Otherwise the
      // next film would start where the last one was.
      applyAfter = now() + 1200;
    }
    tryApply();
  }

  function bind(v) {
    if (bound.has(v)) return;
    bound.add(v);
    try { v.setAttribute('playsinline', ''); v.setAttribute('webkit-playsinline', ''); } catch (_) {}
    var on = function(name, f) { v.addEventListener(name, f, { passive: true }); };
    on('play', function() { suspended = false; cancelPause(); postPresence(); changedHere(v, 'play'); });
    on('pause', function() { postPresence(); onPause(v); });
    on('seeked', function() { changedHere(v, 'seeked'); });
    on('ratechange', function() { changedHere(v, 'ratechange'); });
    on('loadedmetadata', function() { postPresence(); onLoaded(v); });
    on('canplay', function() { if (v === current) { stopBuffering(); running(v); tryApply(); } });
    on('waiting', function() { onWaiting(v); });
    on('stalled', function() { onWaiting(v); });
    on('playing', function() {
      postPresence();
      if (v !== current) return;
      stopBuffering();
      running(v);
      if (enabled && !target) changedHere(v, 'play');
    });
    on('ended', function() { if (v === current) stopBuffering(); postPresence(); });
    on('volumechange', postPresence);
  }

  // ---- Keeping together

  function correctDrift(v) {
    // A speed nobody here has set: the person's choice, its event not here yet.
    if (!near(v.playbackRate, target.rate) && !(nudged && near(v.playbackRate, nudged))) { changedHere(v, 'ratechange'); return; }
    var ms = expectedMs();
    if (mediaOf(v) === -1 || nearEnd(v) || (v.duration > 0 && ms >= v.duration * 1000 - 250)) { restoreRate(); return; }
    var drift = ms - (v.currentTime || 0) * 1000, size = Math.abs(drift), t = now();
    if (SPEED_IS_FREE) {
      if (size <= (nudged ? SETTLED_DRIFT_MS : SOFT_DRIFT_MS)) {
        nudged = 0;
        setRate(v, target.rate);
        return;
      }
      // A tenth of speed goes unnoticed for a few seconds, a twentieth for longer: the further off, the quicker.
      var nudge = size > 800 ? 0.12 : (size > 350 ? 0.08 : 0.05);
      var rate = clamp(target.rate * (drift > 0 ? 1 + nudge : 1 - nudge), 0.25, 2);
      if (size < HARD_DRIFT_MS && !(near(rate, target.rate) && size > START_DRIFT_MS)) {
        nudged = rate;
        setRate(v, rate);
        return;
      }
    } else if (size <= (target.gen === 0 ? OWN_DRIFT_MS : DRIFT_MS)) {
      // The person who acted is not made to jump for a little: everyone else follows them anyway.
      return;
    }
    // A connection that cannot keep up would otherwise do nothing but seek.
    if (t - lastHardSeek < seekBackoff) return;
    seekBackoff = t - lastHardSeek < 30000 ? clamp(seekBackoff * 2, 1500, 16000) : 0;
    lastHardSeek = t;
    nudged = 0;
    setRate(v, target.rate);
    seekTo(v, ms / 1000, true);
  }

  function tick() {
    if (!enabled) return;
    if (!current || !target || !applied) scan();
    var v = primary();
    if (!v) return;
    postPresence();
    if (buffering && v.readyState >= 3 && !v.seeking) stopBuffering();
    pausedTicks = v.paused ? pausedTicks + 1 : 0;
    if (!target || held) {
      if (!v.paused || (pausedTicks >= 3 && v.currentTime > 0.5)) offerState(v);
      return;
    }
    if (!applied) { tryApply(); return; }
    if (mySeek && !v.seeking && now() - mySeek.at > 1500) mySeek = null;
    running(v);
    if (probe && v.paused && now() - ownActionAt > 900) probe = null;
    if (probe || v.seeking || buffering || suspended || pauseTimer !== null) return;
    if (v.paused !== (target.status !== 'playing')) {
      var over = target.status === 'playing' && (nearEnd(v) || (v.duration > 0 && expectedMs() >= v.duration * 1000 - 250));
      // Not at the first sight of it: the person may have pressed pause a moment ago, its event still on the way.
      mismatched++;
      if (!over && !blocked && mismatched > 1 && retries < 3 && now() - ownActionAt > 900) { retries++; applied = false; tryApply(); }
      return;
    }
    mismatched = 0;
    if (!v.paused && v.readyState >= 2) correctDrift(v);
  }

  function scan() {
    collect();
    for (var i = 0; i < videos.length; i++) bind(videos[i]);
    postPresence();
    tryApply();
  }
  function scheduleScan() {
    if (scanTimer !== null) return;
    scanTimer = setTimeout(function() { scanTimer = null; scan(); }, enabled ? 350 : 1000);
  }

  function setEnabled(on) {
    on = !!on;
    if (on === enabled) return;
    if (!on) clear();
    enabled = on;
    if (ticker !== null) { clearInterval(ticker); ticker = null; }
    if (on) { ticker = setInterval(tick, TICK_MS); tick(); }
  }

  function setMuted(muted) {
    scan();
    if (!current) return;
    current.muted = !!muted;
    if (!muted && current.volume === 0) current.volume = 1;
    postPresence();
  }

  function pictureInPicture() {
    scan();
    var v = current;
    if (!v) return;
    try {
      if (v.webkitSetPresentationMode && v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode('picture-in-picture')) {
        v.webkitSetPresentationMode(v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
      } else if (document.pictureInPictureElement) {
        document.exitPictureInPicture().catch(function() {});
      } else if (document.pictureInPictureEnabled && v.requestPictureInPicture) {
        v.requestPictureInPicture().catch(function() {});
      }
    } catch (_) {}
  }

  /// The phone shrinks the whole screen for picture in picture (Android): only the film should be on it.
  function fillScreen() {
    scan();
    if (!current) return;
    current.scrollIntoView({ block: 'center', inline: 'center' });
    if (current.requestFullscreen && !document.fullscreenElement) current.requestFullscreen().catch(function() {});
  }

  function command(c) {
    switch (c && c.op) {
      case 'enable': setEnabled(c.on); break;
      case 'apply': apply(c); break;
      case 'adopt': adopt(); break;
      case 'clear': clear(); break;
      case 'mute': setMuted(c.on); break;
      case 'pip': pictureInPicture(); break;
      case 'fill': fillScreen(); break;
    }
  }

  ['pointerdown', 'touchend', 'keydown', 'click'].forEach(function(name) {
    window.addEventListener(name, function(e) {
      if (!e.isTrusted) return;
      gestureAt = now();
      if (blocked && enabled && target && target.status === 'playing' && current && current.paused) {
        blocked = false;
        applied = false;
        tryApply();
      }
    }, { capture: true, passive: true });
  });

  document.addEventListener('visibilitychange', resume, { passive: true });

  window.addEventListener('pagehide', function() {
    setEnabled(false);
    if (scanTimer !== null) { clearTimeout(scanTimer); scanTimer = null; }
    post('frame_unloaded');
  }, { passive: true });
  // Back to a page kept in memory: the app treats it as a new one and says what to do.
  window.addEventListener('pageshow', function(e) {
    if (e && e.persisted) { lastPresence = ''; scan(); }
  }, { passive: true });

  var observer = new MutationObserver(scheduleScan);
  if (CONFIG.onMessage && androidPort) {
    androidPort.onmessage = function(e) { try { command(JSON.parse(e.data)); } catch (_) {} };
  } else {
    Object.defineProperty(window, '__zeytWatch', { value: { command: command } });
  }
  scan();
})
"""#
}

/// The app's half of the bridge for one tab: which frame holds the film, what the room plays, what to tell a page.
/// Knows nothing of WebKit: the tab's controller delivers messages and runs the scripts it is given.
@MainActor
public final class WatchVideoHub {
    private struct Frame {
        var hasVideo = false
        var isPlaying = false
        var isMuted = false
        var score = 0
        var buffering = false
    }

    /// Runs a script in one frame, by the id it reported.
    public var run: ((_ script: String, _ frameID: String) -> Void)?
    public var serverTime: () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1_000).rounded()) }
    /// The person played, paused, moved or changed the speed.
    public var onPlayback: ((_ status: String, _ positionMs: Int, _ rate: Double, _ mediaID: String?) -> Void)?
    /// What this page plays while the room has no position. Returns whether the room took it.
    public var onState: ((_ status: String, _ positionMs: Int, _ rate: Double, _ mediaID: String?) -> Bool)?
    public var onBuffering: ((Bool) -> Void)?
    public var onPresence: ((_ hasVideo: Bool, _ isPlaying: Bool) -> Void)?
    public var onMuted: ((Bool) -> Void)?

    public private(set) var hasVideo = false
    public private(set) var isPlaying = false
    public private(set) var isMuted = false
    public private(set) var isBuffering = false
    public private(set) var isEnabled = false
    /// The page on screen is being replaced: what its video does now belongs to no one.
    public var isNavigating = false {
        didSet {
            guard oldValue, !isNavigating, isEnabled, let playback, let primaryID else { return }
            send(playback, to: primaryID)
        }
    }

    /// Twice the base-2 logarithm of a 4K screen's area, four times over for playing with sound.
    private static let maxScore = 52

    private let token: String
    private var frames: [String: Frame] = [:]
    private var primaryID: String?
    /// Kept for the whole page, not until the first delivery: a reload or a late frame needs it again.
    private var playback: WatchPlayback?
    private var generation = 0

    public init(token: String) { self.token = token }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled {
            playback = nil
            for id in frames.keys { frames[id]?.buffering = false }
            publishBuffering()
        }
        for id in frames.keys { sendEnabled(to: id) }
    }

    public func apply(_ playback: WatchPlayback) {
        guard isEnabled else { return }
        self.playback = playback
        if let primaryID, !isNavigating { send(playback, to: primaryID) }
    }

    /// The room moved to another page, or is gone: forget the position, let the video be.
    public func clear() {
        playback = nil
        for id in frames.keys {
            frames[id]?.buffering = false
            send(["op": "clear"], to: id)
        }
        publishBuffering()
    }

    public func setMuted(_ muted: Bool) {
        if isMuted != muted {
            isMuted = muted
            onMuted?(muted)
        }
        for id in frames.keys { send(["op": "mute", "on": muted], to: id) }
    }

    public func pictureInPicture() {
        if let id = primaryID ?? frames.first(where: { $0.value.hasVideo })?.key { send(["op": "pip"], to: id) }
    }

    /// No document is left (a new one was committed, the page's process died).
    public func reset() {
        frames.removeAll()
        framesChanged()
    }

    /// A message from the script; `register` hears of a frame seen for the first time, before anything is sent there.
    /// - Parameter isMainFrame: by the web view's word, never by the message's.
    public func receive(
        _ message: [String: Any],
        isMainFrame: Bool,
        register: (_ frameID: String) -> Void,
        forget: (_ frameID: String) -> Void
    ) {
        guard message["token"] as? String == token,
              let id = message["frame_id"] as? String, !id.isEmpty, id.count <= 32
        else { return }
        switch message["kind"] as? String {
        case "presence":
            let isNew = frames[id] == nil
            if isNew {
                if isMainFrame {
                    // A new main document: whatever frames are left belong to the previous one.
                    frames.keys.forEach(forget)
                    frames.removeAll()
                }
                guard frames.count < 200 else { return }
                register(id)
            }
            var frame = frames[id] ?? Frame()
            frame.hasVideo = message["has_video"] as? Bool ?? false
            frame.isPlaying = message["is_playing"] as? Bool ?? false
            frame.isMuted = message["is_muted"] as? Bool ?? false
            frame.score = min(max((message["score"] as? NSNumber)?.intValue ?? 0, 0), Self.maxScore)
            if !frame.hasVideo { frame.buffering = false }
            frames[id] = frame
            if isNew, isEnabled { sendEnabled(to: id) }
            framesChanged()
        case "frame_unloaded":
            guard frames.removeValue(forKey: id) != nil else { return }
            forget(id)
            framesChanged()
        case "buffering":
            guard isEnabled, frames[id] != nil else { return }
            frames[id]?.buffering = message["buffering"] as? Bool ?? false
            publishBuffering()
        case "playback":
            guard let state = reported(message, by: id) else { return }
            playback = state
            onPlayback?(state.status, state.positionMs, state.rate, state.mediaID)
        case "state":
            guard let state = reported(message, by: id),
                  onState?(state.status, state.positionMs, state.rate, state.mediaID) == true
            else { return }
            playback = state
            send(["op": "adopt"], to: id)
        default:
            break
        }
    }

    /// Only the frame with the film speaks for the page: an advert in another frame must not move the room.
    private func reported(_ message: [String: Any], by id: String) -> WatchPlayback? {
        guard isEnabled, !isNavigating, id == primaryID,
              let status = message["status"] as? String, status == "playing" || status == "paused",
              let position = (message["position_ms"] as? NSNumber)?.doubleValue, position.isFinite, position >= 0
        else { return nil }
        let rate = (message["rate"] as? NSNumber)?.doubleValue ?? 1
        let media = message["media_id"] as? String ?? ""
        return WatchPlayback(
            status: status,
            positionMs: Int(min(position, Double(WatchPlayback.maxPositionMs))),
            rate: rate.isFinite ? rate : 1,
            anchorServerMs: serverTime(),
            mediaID: media.isEmpty || media.utf8.count > 32 ? nil : media,
            updatedBy: ""
        )
    }

    private func framesChanged() {
        let best = frames.filter(\.value.hasVideo).max { ($0.value.score, $1.key) < ($1.value.score, $0.key) }
        var next = best?.key
        // Scores are half-powers of two: a frame has to be clearly larger to take over.
        if let primaryID, let current = frames[primaryID], current.hasVideo, let best, best.value.score < current.score + 2 {
            next = primaryID
        }
        if next != primaryID {
            if let old = primaryID, frames[old] != nil, isEnabled { send(["op": "clear"], to: old) }
            primaryID = next
            if let next, isEnabled, !isNavigating, let playback { send(playback, to: next) }
        }
        let playing = frames.values.contains { $0.isPlaying }
        if hasVideo != (next != nil) || isPlaying != playing {
            hasVideo = next != nil
            isPlaying = playing
            onPresence?(hasVideo, playing)
        }
        let muted = next.flatMap { frames[$0]?.isMuted } ?? false
        if isMuted != muted {
            isMuted = muted
            onMuted?(muted)
        }
        publishBuffering()
    }

    private func publishBuffering() {
        let now = primaryID.flatMap { frames[$0]?.buffering } ?? false
        guard now != isBuffering else { return }
        isBuffering = now
        onBuffering?(now)
    }

    private func sendEnabled(to id: String) {
        send(["op": "enable", "on": isEnabled], to: id)
    }

    private func send(_ playback: WatchPlayback, to id: String) {
        generation += 1
        send([
            "op": "apply",
            "status": playback.status,
            "pos": playback.expectedPositionMs(atServerTimeMs: serverTime()),
            "rate": playback.rate,
            "media": playback.mediaID ?? "",
            "gen": generation,
            "sent": Int64((Date().timeIntervalSince1970 * 1_000).rounded()),
        ], to: id)
    }

    private func send(_ command: [String: Any], to id: String) {
        run?("window.__zeytWatch&&window.__zeytWatch.command(\(WatchVideoBridge.json(command)));", id)
    }
}

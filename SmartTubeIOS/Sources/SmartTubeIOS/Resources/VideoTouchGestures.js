// HTML 视频触摸手势优化 v2.1.0 · MIT · adapted for SmartTube's iPad embeds.
// The SwiftUI player menu replaces GM storage and menu commands.
/*
 * 在实际触摸的 HTML <video> 画面上操作，多视频页面分别处理。
 * 1. 单指左右滑：调整进度，松手后跳转。
 * 2. 左侧 1/3 上下滑：调整画面亮度（不改变设备屏幕亮度）。
 * 3. 右侧 1/3 上下滑：调整视频音量。
 * 4. 单指长按约 0.55 秒：临时 2 倍速；松手或触摸取消恢复原速。
 *    长按触发后左右滑：右滑加速、左滑减速，以 2 倍速为基准，每约 50px 调整 0.25 倍。
 *    可选 0.25～4 倍速；正常松手后保持选中倍速，触摸取消则恢复原速。
 * 5. 单指轻点：尝试显示播放器控制栏；双击：暂停/播放。
 * 全屏中间竖向滑动交回原播放器；侧边拦截尽力保护全屏。
 * iPad Safari 系统级下滑退出全屏无法保证拦截；本版不包含网页全屏模式。
 * 原生控制栏底部保留直接操作；网站自定义控件需要按实际站点适配。
 * 支持普通 DOM、可访问的开放 Shadow DOM 和脚本获准运行的 iframe。
 * 不支持 canvas/封闭 Shadow DOM 视频、浏览器独立视频窗口。
 */

(function () {
  'use strict';

  if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
  const VERSION = '2.1.0';
  const settings = { progress: true, brightness: true, volume: true, seekFullWidthSeconds: 0 };
  const send = payload => window.__nativeYTCallback?.postMessage(JSON.stringify(payload));
  const report = data => send({type: 'videoGesture', ...data});
  let mobileTimer;
  const controlsTimers = new WeakMap();
  let lastWide;

  const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
  const pad2 = (n) => (n < 10 ? '0' + n : '' + n);

  function fmt(t) {
    t = Math.max(0, Math.floor(t || 0));
    const h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60;
    return h > 0 ? h + ':' + pad2(m) + ':' + pad2(s) : m + ':' + pad2(s);
  }

  // WKUserScript runs in the embed's page world, including the player methods.
  const pageWindow = () => window;

  /* ------------------------- Toast 提示 ------------------------- */
  let toastEl = null, toastHost = null, toastTimer = 0;

  function addCss(css) {
    const apply = () => {
      const s = document.createElement('style');
      s.textContent = css;
      (document.head || document.documentElement).appendChild(s);
    };
    // document-start 环境下 head 可能尚不存在，等 DOM 就绪再注入，避免整个脚本崩溃
    if (document.head || document.documentElement) apply();
    else document.addEventListener('DOMContentLoaded', apply, { once: true });
  }

  addCss(
    '.ytg-toast,.ytg-toast *{visibility:visible!important;pointer-events:none!important;}' +
    '.ytg-toast{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%) scale(.94);' +
    'background:rgba(18,18,18,.85);color:#fff;padding:10px 18px;border-radius:12px;' +
    'font:500 15px/1.4 Roboto,"Segoe UI",system-ui,sans-serif;letter-spacing:.3px;' +
    'display:flex;align-items:center;gap:8px;opacity:0;pointer-events:none;' +
    'transition:opacity .18s ease,transform .18s ease;z-index:2147483647;white-space:nowrap;' +
    'max-width:86vw;overflow:hidden;text-overflow:ellipsis;' +
    'box-shadow:0 4px 14px rgba(0,0,0,.35);text-shadow:0 1px 2px rgba(0,0,0,.6);}' +
    '.ytg-toast.ytg-show{opacity:1;transform:translate(-50%,-50%) scale(1);}' +
    '.ytg-toast.ytg-top{top:14%;}' +
    '.ytg-toast .ytg-icon{font-size:18px;flex:none;}' +
    '.ytg-toast .ytg-bar{display:inline-block;width:120px;height:4px;border-radius:2px;' +
    'background:rgba(255,255,255,.25);overflow:hidden;flex:none;}' +
    '.ytg-toast .ytg-bar-fill{display:block;height:100%;background:#fff;border-radius:2px;}'
  );

  const PLAYER_ROOT_SELECTOR =
    '.html5-video-player, ytm-media-player, ytmusic-player, #shorts-player, ' +
    '.video-js, .plyr, .dplayer, .artplayer, .xgplayer, .jwplayer, .mejs__container';
  function playerRoot(video) {
    try {
      const known = video.closest(PLAYER_ROOT_SELECTOR);
      if (known) return known;
      const parent = video.parentElement;
      return parent && parent !== document.body && parent !== document.documentElement ? parent : null;
    } catch (err) { return null; }
  }

  function ensureHost(video) {
    const fs = document.fullscreenElement || document.webkitFullscreenElement;
    let host = fs && fs !== video && fs.contains(video) ? fs : document.body;
    // 全屏容器内的提示留在容器里；普通页面放在 body，避免改动网站布局。
    if (!host) return null;
    if (host !== toastHost || !toastEl || !toastEl.isConnected || !host.contains(toastEl)) {
      if (toastEl && toastEl.parentNode) toastEl.parentNode.removeChild(toastEl);
      try {
        if (host !== document.body && getComputedStyle(host).position === 'static') host.style.position = 'relative';
      } catch (e) {}
      toastEl = document.createElement('div');
      toastEl.className = 'ytg-toast';
      host.appendChild(toastEl);
      toastHost = host;
    }
    return toastEl;
  }

  // ratio: 0~1 显示小进度条；top: true 显示在视频上方（倍速用）
  function showToast(icon, text, ratio, top) {
    const video = (typeof G !== 'undefined' && G && G.video) || currentVideo;
    if (!video) return;
    try {
      const el = ensureHost(video);
      if (!el) return;
      const vr = video.getBoundingClientRect();
      if (toastHost === document.body) {
        el.style.position = 'fixed';
        el.style.left = (vr.left + vr.width / 2) + 'px';
        el.style.top = (vr.top + vr.height * (top ? 0.14 : 0.5)) + 'px';
      } else {
        const hr = toastHost.getBoundingClientRect();
        el.style.position = 'absolute';
        el.style.left = (vr.left - hr.left + vr.width / 2 + toastHost.scrollLeft) + 'px';
        el.style.top = (vr.top - hr.top + vr.height * (top ? 0.14 : 0.5) + toastHost.scrollTop) + 'px';
      }
      // 注意：YouTube 启用了 Trusted Types CSP，禁止 innerHTML 字符串赋值，
      // 必须用 DOM API 构建提示条（否则赋值抛异常、提示永远空白）
      while (el.firstChild) el.removeChild(el.firstChild);
      const sIcon = document.createElement('span');
      sIcon.className = 'ytg-icon';
      sIcon.textContent = icon;
      el.appendChild(sIcon);
      const sText = document.createElement('span');
      sText.textContent = text;
      el.appendChild(sText);
      if (typeof ratio === 'number') {
        const bar = document.createElement('span');
        bar.className = 'ytg-bar';
        const fill = document.createElement('span');
        fill.className = 'ytg-bar-fill';
        fill.style.width = Math.round(clamp(ratio, 0, 1) * 100) + '%';
        bar.appendChild(fill);
        el.appendChild(bar);
      }
      el.classList.toggle('ytg-top', !!top);
      el.classList.add('ytg-show');
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => { el.classList.remove('ytg-show'); }, 900);
    } catch (e) {
      if (window.console && console.error) console.error('[ytg] toast error:', e && e.message);
    }
  }

  /* ------------------------- 视频发现 ------------------------- */
  let currentVideo = null;
  const originalFilters = new WeakMap();
  const brightnessMap = new WeakMap(); // 每个视频元素记住当前亮度

  const videoRoots = new Set([document]);
  const rootObservers = new WeakMap();
  function watchRoot(root) {
    if (rootObservers.has(root) || typeof MutationObserver !== 'function') return;
    const observer = new MutationObserver(records => {
      for (const record of records) {
        for (const node of record.addedNodes) discoverRoots(node);
      }
    });
    observer.observe(root, { childList: true, subtree: true });
    rootObservers.set(root, observer);
  }
  function discoverRoots(node) {
    if (!node) return;
    const inspect = el => {
      if (el.shadowRoot && !videoRoots.has(el.shadowRoot)) {
        videoRoots.add(el.shadowRoot);
        watchRoot(el.shadowRoot);
        discoverRoots(el.shadowRoot);
      }
    };
    inspect(node);
    if (node.querySelectorAll) for (const el of node.querySelectorAll('*')) inspect(el);
  }
  function allVideos() {
    const videos = [];
    for (const root of videoRoots) {
      if (root !== document && root.host && !root.host.isConnected) {
        const observer = rootObservers.get(root);
        if (observer) observer.disconnect();
        rootObservers.delete(root);
        videoRoots.delete(root);
        continue;
      }
      for (const video of root.querySelectorAll('video')) videos.push(video);
    }
    return [...new Set(videos)];
  }
  function visibleArea(video) {
    const r = video.getBoundingClientRect();
    if (r.width < 10 || r.height < 10) return 0;
    try {
      const style = getComputedStyle(video);
      if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || style.opacity === '0') return 0;
    } catch (err) {}
    const width = Math.max(0, Math.min(r.right, window.innerWidth || r.right) - Math.max(r.left, 0));
    const height = Math.max(0, Math.min(r.bottom, window.innerHeight || r.bottom) - Math.max(r.top, 0));
    return width * height;
  }
  function findVideo() {
    let best = null, bestArea = 0;
    for (const video of allVideos()) {
      const area = visibleArea(video);
      if (area > bestArea) { best = video; bestArea = area; }
    }
    return best;
  }
  function eventPath(e) {
    try { if (typeof e.composedPath === 'function') return e.composedPath(); } catch (err) {}
    return [e.target];
  }
  function uiTarget(e) {
    return eventPath(e).some(el => el && el.closest && el.closest(UI_SELECTOR));
  }
  function videoTarget(video, target) {
    if (!target) return false;
    if (target === video) return true;
    // Mobile YouTube places the controls in a sibling of the movie player.
    if (video === document.getElementById('movie_player')?.querySelector('video') &&
        target.closest?.('#player-control-overlay')) return true;
    const root = playerRoot(video);
    return !!(root && (target === root || root.contains(target)));
  }
  function findVideoAtPoint(x, y, e) {
    const path = eventPath(e);
    for (const el of path) if (el && el.shadowRoot) discoverRoots(el);
    const candidates = allVideos();
    // 触摸路径本身可能来自新创建的 Shadow DOM，直接纳入对应视频。
    for (const el of path) {
      if (el && el.tagName === 'VIDEO' && !candidates.includes(el)) candidates.push(el);
    }
    let best = null, score = -Infinity;
    for (const video of candidates) {
      if (!visibleArea(video)) continue;
      const r = video.getBoundingClientRect();
      if (x < r.left || x > r.right || y < r.top || y > r.bottom) continue;
      if (!path.some(el => videoTarget(video, el))) continue;
      const direct = path.includes(video);
      const area = Math.max(1, r.width * r.height);
      const rank = (direct ? 1e9 : 0) + 1 / area;
      if (rank > score) { best = video; score = rank; }
    }
    return best;
  }
  function nativeControlHit(video, x, y) {
    if (!video.controls) return false;
    const r = video.getBoundingClientRect();
    const strip = clamp(r.height * 0.18, 36, 64);
    return x >= r.left && x <= r.right && y >= r.bottom - strip && y <= r.bottom;
  }

  function getBrightness(v) { const b = brightnessMap.get(v); return (typeof b === 'number') ? b : 1; }
  function setBrightness(v, b) {
    brightnessMap.set(v, b);
    try {
      if (!originalFilters.has(v)) originalFilters.set(v, v.style.filter || '');
      const base = originalFilters.get(v);
      v.style.filter = b >= 0.995 ? base : ((base && base !== 'none') ? base + ' ' : '') + 'brightness(' + b.toFixed(3) + ')';
    } catch (e) {}
  }

  function setVolume(video, vol) {
    // Some iPadOS versions expose read-only HTMLMediaElement.volume.
    // Native pans and hardware keys control the system volume slider.
    if (!G.nativeVolume) {
      try {
        // An upward drag may start at HTML's hard-coded maximum of 1.
        const probe = video.volume === vol ? (vol === 1 ? 0.999 : vol + 0.001) : vol;
        video.volume = probe;
        G.nativeVolume = Math.abs(video.volume - probe) > 0.0001;
        if (!G.nativeVolume && probe !== vol) video.volume = vol;
      } catch { G.nativeVolume = true; }
    }
    if (G.nativeVolume) {
      if (vol > 0) video.muted = false;
      if (!G.reportedVolumePan) {
        report({volumePan: true});
        G.reportedVolumePan = true;
      }
      return;
    }
    const root = playerRoot(video);
    if (root) {
      try { if (typeof root.setVolume === 'function') root.setVolume(Math.round(vol * 100)); } catch (e) {}
      try { if (vol > 0 && video.muted && typeof root.unMute === 'function') root.unMute(); } catch (e) {}
    }
    try { if (vol > 0) video.muted = false; } catch (e) {}
  }

  function seekTo(video, t) {
    const root = playerRoot(video);
    if (root) {
      try { if (typeof root.seekTo === 'function') { root.seekTo(t, true); return; } } catch (e) {}
    }
    try { video.currentTime = t; } catch (e) {}
  }

  function showShortControls(video) {
    // Shorts hides the YouTube chrome. Show the usable native media controls
    // instead, and leave the bottom strip free while the controls are visible.
    clearTimeout(controlsTimers.get(video));
    video.controls = true;
    controlsTimers.set(video, setTimeout(() => {
      if (!video.paused) video.controls = false;
    }, 3000));
  }

  function wakeControls(video) {
    send({type: 'surfaceTap', controlsVisible: true});
    if (settings.shortsPlayer) showShortControls(video);
    const overlay = document.getElementById('player-control-overlay');
    if (overlay && !settings.shortsPlayer) {
      overlay.classList.add('fadein');
      clearTimeout(mobileTimer);
      mobileTimer = setTimeout(() => overlay.classList.remove('fadein'), 4000);
    }
    const knownRoot = video.closest(PLAYER_ROOT_SELECTOR);
    const root = playerRoot(video) || video;
    // 普通 video 没有网站自定义控制栏时，提供浏览器自带的控制栏。
    if (!knownRoot && !settings.shortsPlayer) {
      try { video.controls = true; } catch (err) {}
    }
    // 优先使用播放器提供的显示控件方法；鼠标移动用于唤起自动隐藏的控制栏。
    try {
      if (typeof root.showControls === 'function') root.showControls();
    } catch (err) {}
    try {
      const r = root.getBoundingClientRect();
      root.dispatchEvent(new MouseEvent('mousemove', {
        bubbles: true, cancelable: true,
        clientX: r.left + r.width / 2,
        clientY: r.top + r.height * 0.75,
        view: window,
      }));
    } catch (err) {}
  }

  function adShowing(video) {
    const root = playerRoot(video);
    return !!(root && root.classList && root.classList.contains('ad-showing'));
  }

  function canSeek(video) {
    if (!settings.progress) return false;
    if (playerRoot(video)?.classList?.contains('ytp-live')) return false;
    if (adShowing(video)) return false; // 广告期间禁止拖进度
    const d = video.duration;
    return typeof d === 'number' && isFinite(d) && d > 0; // 直播不可拖
  }

  /* ------------------------- 手势状态机 ------------------------- */
  // mode: idle pending boost1(临时两倍速) holdSpeed(长按后选倍速) seek volume brightness native dead
  const G = {
    mode: 'idle', video: null, touchId: null, rect0: null,
    nativeCenter: false, startedAt: 0, x0: 0, y0: 0, videoTime0: 0, volume0: 1, brightness0: 1,
    seekTarget: null, moved: false, lpFired: false, lpTimer: 0,
    holdRate0: 1, holdBoosted: false, holdSelectedRate: 2,
  };
  const DOUBLE_TAP_MS = 300;
  const TAP_MAX_MS = 250;
  let sideExitGuardUntil = 0;
  const fullscreenDiagnostics = { guardedMethods: [], blockedExits: 0, unblockedSideExits: 0 };
  let lastTap = null;
  let touchClickBlock = null;

  let suppressMenuUntil = 0; // 手势刚结束时也屏蔽右键/长按菜单到这个时间点

  // 播放器控制栏、菜单、按钮和链接等继续交给网站处理。
  const UI_SELECTOR = [
    '.ytp-chrome-bottom', '.ytp-chrome-top',
    '.ytp-popup', '.ytp-settings-menu', '.ytp-panel', '.ytp-menu', '.ytp-tooltip',
    '.ytp-preview', '.ytp-progress-bar', '.ytp-scrubber-container', '.ytp-time-display',
    '.ytp-paid-content-overlay', '.ytp-cards-button', '.ytp-cards-teaser',
    '.ytp-large-play-button', '.ytp-autonav-ui', '.ytp-bezel', '.ytp-ad-overlay-container',
    '.ytm-popup-container', '.ytm-settings-menu', '.ytm-watch-metadata', '.ytm-chips',
    '.ytm-autonav-bar', '.ytm-progress-bar', '.video-controls',
    '.ytmusic-menu-popup-renderer', '.ytmusic-popup-container', '.ytmusic-player-bar',
    '[role=menuitem]', '[role=menuitemradio]', '[role=dialog]', 'ytm-bottom-sheet-renderer',
    'button', 'a', 'input', 'select', 'textarea', '[role=button]', '[role=slider]', '[contenteditable=true]', '.yt-spec-touch-feedback-shape',
    '.vjs-control-bar', '.vjs-menu', '.plyr__controls', '.plyr__menu',
    '.dplayer-controller', '.dplayer-setting', '.art-bottom', '.art-settings',
    '.xgplayer-controls', '.jw-controlbar', '.jw-settings-menu', '.mejs__controls',
  ].join(',');

  function prevent(e) { if (e && e.cancelable) e.preventDefault(); }

  function blockNativeTouch(e) {
    prevent(e);
    try { e.stopImmediatePropagation(); } catch (err) {
      try { e.stopPropagation(); } catch (ignored) {}
    }
  }

  function isVideoFullscreen(video) {
    const root = playerRoot(video);
    const fs = document.fullscreenElement || document.webkitFullscreenElement;
    // SmartTube presents the inline WKWebView as a full-screen player.
    return !fs || fs === video || fs.contains(video) ||
      !!(root && root.classList && root.classList.contains('ytp-fullscreen'));
  }

  function inCenter(x, rect) {
    const rel = (x - rect.left) / Math.max(1, rect.width);
    return rel >= 1 / 3 && rel <= 2 / 3;
  }

  function sideGestureActive() {
    return !!(G.video && G.rect0 && !inCenter(G.x0, G.rect0) && G.mode !== 'idle');
  }

  function protectSideExit() {
    sideExitGuardUntil = Date.now() + 1000;
  }

  function allowExplicitExit() {
    sideExitGuardUntil = 0;
    fullscreenTouchPointers.clear();
  }

  function shouldBlockFullscreenExit() {
    const video = G.video || currentVideo;
    return !!(video && isVideoFullscreen(video) &&
      (sideGestureActive() || fullscreenTouchPointers.size > 0 || Date.now() < sideExitGuardUntil));
  }

  function installFullscreenExitGuard() {
    // 修改页面环境的方法，而不是只修改油猴隔离环境里的副本。
    const pw = pageWindow();
    const pageDoc = pw.document || document;
    const prototype = pw.Document && pw.Document.prototype;
    const targets = prototype ? [prototype, pageDoc] : [pageDoc];
    for (const owner of targets) {
      for (const name of ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen', 'mozCancelFullScreen', 'msExitFullscreen']) {
        try {
          const original = owner[name];
          if (typeof original !== 'function' || original.__ytgSideExitGuard) continue;
          const guarded = function (...args) {
            if (shouldBlockFullscreenExit()) {
              fullscreenDiagnostics.blockedExits++;
              // 标准方法返回 Promise；旧式前缀方法通常返回 undefined。
              return name === 'exitFullscreen' ? (pw.Promise || Promise).resolve() : undefined;
            }
            return Reflect.apply(original, this, args);
          };
          Object.defineProperty(guarded, '__ytgSideExitGuard', { value: true });
          const own = Object.getOwnPropertyDescriptor(owner, name);
          if (own && !own.configurable) {
            if (!own.writable) continue;
            owner[name] = guarded;
          } else {
            Object.defineProperty(owner, name, { value: guarded, configurable: true, writable: true,
              enumerable: own ? own.enumerable : false });
          }
          if (owner[name] === guarded && !fullscreenDiagnostics.guardedMethods.includes(name)) {
            fullscreenDiagnostics.guardedMethods.push(name);
          }
        } catch (err) {}
      }
    }
  }

  // YouTube owns playback state and can undo a bare HTMLMediaElement.pause().
  // Keep explicit pauses separate from a stalled autoplay or a WebKit page hide.
  const manualPauses = new WeakMap();
  function allowControlPlayback(video) {
    // A settings or seek tap can leave the player paused. Clear only the brief
    // rebound guard until an actual play event confirms the user resumed.
    if (manualPauses.has(video)) manualPauses.set(video, 0);
  }
  window.__smartTubeManuallyPaused = video => manualPauses.has(video);

  function requestPlayback(video, play) {
    const player = document.getElementById('movie_player');
    const method = play ? 'playVideo' : 'pauseVideo';
    if (typeof player?.[method] === 'function' && player.querySelector('video') === video) {
      try { player[method](); return; } catch {}
    }
    if (play) {
      const failed = () => showToast('▶', '播放失败，请点击播放器播放按钮');
      try { video.play()?.catch(failed); } catch { failed(); }
    } else {
      try { video.pause(); } catch {}
    }
  }

  function togglePlayback(video) {
    prepareVideo(video);
    const play = video.paused || video.ended;
    if (play) manualPauses.delete(video);
    else manualPauses.set(video, Date.now() + 800);
    requestPlayback(video, play);
  }

  // iPad hardware keys arrive from the focused native player. Store the actual
  // rate on the specific video, so a release never changes a different clip.
  let keyboardBoost;
  function endKeyboardBoost() {
    if (!keyboardBoost) return;
    const {video, rate} = keyboardBoost;
    keyboardBoost = null;
    if (video.playbackRate === 2) {
      try { video.playbackRate = rate; } catch {}
    }
  }
  window.__smartTubeKeyboard = (command, seconds) => {
    if (command === 'restore') { endKeyboardBoost(); return; }
    const video = currentVideo?.isConnected ? currentVideo : findVideo();
    if (!video || document.hidden) return;
    currentVideo = video;
    if (command === 'toggle') {
      cancelGesture();
      wakeControls(video);
      togglePlayback(video);
    } else if (command === 'seek' && Number.isFinite(seconds) && canSeek(video)) {
      const target = clamp(video.currentTime + seconds, 0, Math.max(0, video.duration - 0.05));
      seekTo(video, target);
      wakeControls(video);
      showToast('⏱', fmt(target) + ' / ' + fmt(video.duration), target / video.duration);
    } else if (command === 'boost' && !keyboardBoost && G.mode === 'idle' &&
               !video.paused && !video.ended && !adShowing(video) && video.playbackRate < 2) {
      keyboardBoost = {video, rate: video.playbackRate};
      try { video.playbackRate = 2; } catch { keyboardBoost = null; return; }
      showToast('⏩', '2× 临时加速', null, true);
    }
  };

  function restoreHoldSpeed() {
    if (!G.holdBoosted) return;
    if (G.video) {
      try { G.video.playbackRate = G.holdRate0; } catch (err) {}
    }
    G.holdBoosted = false;
  }

  function clearState() {
    restoreHoldSpeed();
    if (G.nativeVolume) report({volumePan: false});
    G.nativeVolume = false;
    G.reportedVolumePan = false;
    clearTimeout(G.lpTimer);
    if (G.lpFired || G.moved) suppressMenuUntil = Date.now() + 700;
    G.nativeCenter = false;
    G.mode = 'idle'; G.video = null; G.touchId = null; G.rect0 = null;
    G.seekTarget = null; G.moved = false; G.lpFired = false;
  }

  // window 捕获阶段的 touchstart：先做命中测试，通过后才启动手势状态机
  function onTouchStart(e) {
    endKeyboardBoost();
    if (e.touches.length > 1) {
      // 多指触摸不执行手势；取消已开始的单指操作并恢复倍速。
      cancelGesture();
      return;
    }
    const first = e.touches[0];
    if (!first) return;
    if (uiTarget(e)) {
      touchClickBlock = null;
      allowControlPlayback(currentVideo);
      allowExplicitExit();
      return;
    }
    const video = findVideoAtPoint(first.clientX, first.clientY, e);
    if (!video) return;
    currentVideo = video;
    if (nativeControlHit(video, first.clientX, first.clientY)) {
      touchClickBlock = null;
      allowControlPlayback(video);
      return;
    }
    prepareVideo(video);

    if (e.touches.length === 1 && (G.mode === 'idle' || G.mode === 'dead')) {
      const t = e.touches[0];
      // 已按触摸点和真实目标选中视频，播放器按钮不参与手势。
      // 3) 触摸点必须落在可见视频区域内
      const r = video.getBoundingClientRect();
      if (r.width < 10 || r.height < 10) return;
      if (t.clientX < r.left || t.clientX > r.right || t.clientY < r.top || t.clientY > r.bottom) return;

      // 按起手位置划分区域；中间必须传递真实起手事件，原生下滑才能识别。
      G.nativeCenter = isVideoFullscreen(video) && inCenter(t.clientX, r);
      if (G.nativeCenter) allowExplicitExit();
      if (!G.nativeCenter) blockNativeTouch(e);
      touchClickBlock = { video, x: t.clientX, y: t.clientY, until: Date.now() + 800 };
      G.startedAt = Date.now();
      G.mode = 'pending';
      G.video = video;
      G.touchId = t.identifier;
      G.rect0 = r;
      G.x0 = t.clientX; G.y0 = t.clientY;
      G.moved = false; G.lpFired = false; G.seekTarget = null;
      G.videoTime0 = video.currentTime || 0;
      G.volume0 = video.muted ? 0 : (video.volume || 0);
      G.brightness0 = getBrightness(video);
      clearTimeout(G.lpTimer);
      G.lpTimer = setTimeout(() => {
        if (G.mode === 'pending' && !G.moved && G.video) {
          lastTap = null;
          G.lpFired = true;
          G.mode = 'boost1';
          G.holdRate0 = G.video.playbackRate || 1;
          G.holdBoosted = true;
          G.holdSelectedRate = 2;
          try { G.video.playbackRate = 2; } catch (err) {}
          showToast('⏩', '2x 临时加速 · 左右滑可选固定倍速', null, true);
        }
      }, 550);
    }
  }

  function onTouchMove(e) {
    if (G.mode === 'idle' || !G.video) return;
    if (e.touches.length > 1) { cancelGesture(); return; }
    if (G.mode === 'native') return;
    if (sideGestureActive() && isVideoFullscreen(G.video)) protectSideExit();
    if (G.nativeCenter && (G.mode === 'pending' || G.mode === 'boost1')) {
      const t = Array.from(e.touches).find(touch => touch.identifier === G.touchId);
      if (!t) return;
      const dx = t.clientX - G.x0, dy = t.clientY - G.y0;
      if (Math.abs(dx) < 10 && Math.abs(dy) < 10) return;
      if (Math.abs(dy) >= Math.abs(dx)) {
        // 包括稍微按住后下滑：先恢复长按倍速，再放行原生竖向手势。
        restoreHoldSpeed();
        clearTimeout(G.lpTimer);
        lastTap = null;
        touchClickBlock = null;
        G.lpFired = false;
        G.moved = true;
        G.mode = 'native';
        return;
      }
    }
    // 侧边全程拦截；中间横向滑动仍由脚本调整进度。
    blockNativeTouch(e);
    if (G.mode === 'dead') return;
    const video = G.video;

    let t = null;
    for (let i = 0; i < e.touches.length; i++) {
      if (e.touches[i].identifier === G.touchId) { t = e.touches[i]; break; }
    }
    if (!t) return;

    const dx = t.clientX - G.x0, dy = t.clientY - G.y0;

    if (G.mode === 'boost1' || G.mode === 'holdSpeed') {
      // 先长按，再明显左右滑动，才进入固定倍速选择；轻微抖动仍是临时加速。
      if (G.mode === 'boost1' && Math.abs(dx) >= 30 && Math.abs(dx) > Math.abs(dy)) {
        G.mode = 'holdSpeed';
        G.moved = true;
        lastTap = null;
      }
      if (G.mode === 'holdSpeed') {
        const steps = Math.sign(dx) * Math.round(Math.abs(dx) / 50);
        const rate = clamp(2 + steps * 0.25, 0.25, 4);
        try {
          video.playbackRate = rate;
          G.holdSelectedRate = video.playbackRate;
          showToast('⏩', G.holdSelectedRate + 'x · 松手后保持', null, true);
        } catch (err) { showToast('ℹ', '播放器不支持这个倍速', null, true); }
      }
      return;
    }

    if (G.mode === 'pending') {
      if (Math.abs(dx) < 10 && Math.abs(dy) < 10) return;
      lastTap = null;
      G.moved = true;
      clearTimeout(G.lpTimer);
      const rect = G.rect0 || video.getBoundingClientRect();
      if (Math.abs(dx) > Math.abs(dy)) {
        if (canSeek(video)) { G.mode = 'seek'; }
        else { G.mode = 'dead'; return; }
      } else {
        const relX = (G.x0 - rect.left) / Math.max(1, rect.width);
        if (relX < 1 / 3 && settings.brightness) { G.mode = 'brightness'; }
        else if (relX > 2 / 3 && settings.volume) { G.mode = 'volume'; }
        else { G.mode = 'dead'; return; }
      }
    }

    prevent(e); // 手势已锁定，阻止页面滚动/浏览器默认行为
    const rect = G.rect0 || video.getBoundingClientRect();

    if (G.mode === 'seek') {
      const dur = video.duration;
      const span = (settings.seekFullWidthSeconds > 0)
        ? settings.seekFullWidthSeconds
        : clamp(dur * 0.5, 30, 600); // 满屏滑动对应的最大秒数，随视频长度自适应
      const nt = clamp(G.videoTime0 + (dx / Math.max(1, rect.width)) * span, 0, Math.max(0, dur - 0.05));
      G.seekTarget = nt;
      const delta = nt - G.videoTime0;
      showToast('⏱', (delta >= 0 ? '+' : '-') + fmt(Math.abs(delta)) + '　' + fmt(nt) + ' / ' + fmt(dur));
    } else if (G.mode === 'volume') {
      const v = clamp(G.volume0 - (dy / Math.max(1, rect.height)) * 1.25, 0, 1);
      setVolume(video, v);
      if (!G.nativeVolume) showToast('🔊', Math.round(v * 100) + '%', v);
    } else if (G.mode === 'brightness') {
      const b = clamp(G.brightness0 - (dy / Math.max(1, rect.height)) * 1.2, 0.15, 1);
      setBrightness(video, b);
      showToast('☀️', Math.round(b * 100) + '%', (b - 0.15) / 0.85);
    }
  }

  function onTouchEnd(e) {
    if (G.mode === 'idle') return;
    if (G.mode === 'native') {
      if (!e.touches || e.touches.length === 0) clearState();
      return;
    }
    if (G.video) blockNativeTouch(e);
    const video = G.video;
    if (G.mode === 'dead' && e.touches && e.touches.length > 0) return;

    // 单指模式：确认这根手指确实已离开
    let still = false;
    if (e.touches) {
      for (let i = 0; i < e.touches.length; i++) {
        if (e.touches[i].identifier === G.touchId) { still = true; break; }
      }
    }
    if (still) return;

    touchClickBlock = { video: G.video, x: G.x0, y: G.y0, until: Date.now() + 800 };
    if (video && (!video.isConnected || !visibleArea(video))) { cancelGesture(); return; }
    // A fast flick may deliver its final displacement only in touchend.
    const release = Array.from(e.changedTouches || []).find(t => t.identifier === G.touchId);
    if (G.mode === 'pending' && release &&
        (Math.abs(release.clientX - G.x0) >= 10 || Math.abs(release.clientY - G.y0) >= 10)) {
      cancelGesture();
      return;
    }
    if (G.mode === 'holdSpeed' && video) {
      // 只有正常松手才提交；中断、第二根手指、切换视频仍走恢复逻辑。
      try {
        video.playbackRate = G.holdSelectedRate;
        G.holdBoosted = false;
        showToast('⏩', '已固定 ' + video.playbackRate + 'x', null, true);
      } catch (err) { showToast('ℹ', '固定倍速失败，恢复原速', null, true); }
    } else if (G.mode === 'pending' && !G.moved && !G.lpFired && video) {
      sideExitGuardUntil = 0; // 轻点不建立滑动结束后的保护期
      prevent(e);
      try { e.stopPropagation(); } catch (err) {}
      wakeControls(video); // 轻点立即显示控制栏，双击仍只切换一次播放状态
      const now = Date.now();
      if (now - G.startedAt <= TAP_MAX_MS) {
        const near = lastTap && Math.hypot(G.x0 - lastTap.x, G.y0 - lastTap.y) <= 40;
        if (lastTap && lastTap.video === video && now - lastTap.time <= DOUBLE_TAP_MS && near) {
          lastTap = null;
          togglePlayback(video);
        } else {
          lastTap = { video, time: now, x: G.x0, y: G.y0 };
        }
      } else {
        lastTap = null;
      }
    } else if (G.mode === 'seek' && video && G.seekTarget != null) {
      if (canSeek(video)) seekTo(video, Math.min(G.seekTarget, Math.max(0, video.duration - 0.05))); // 松手才真正跳转，避免反复缓冲
      prevent(e);
    } else if (G.mode === 'volume' || G.mode === 'brightness' || G.moved || G.lpFired) {
      prevent(e); // 防止手势结束后产生误触点击（如误暂停）
    }
    clearState();
  }

  function cancelGesture() {
    endKeyboardBoost();
    lastTap = null;
    clearState();
  }

  function onTouchCancel(e) {
    if (G.mode === 'idle') return;
    if (G.mode === 'native') { cancelGesture(); return; }
    if (G.video) blockNativeTouch(e);
    prevent(e);
    cancelGesture();
  }

  // 兼容以 Pointer Events 实现的全屏下滑手势，只拦截画面上的触摸指针。
  const fullscreenTouchPointers = new Set();
  function onFullscreenPointer(e) {
    if (e.pointerType !== 'touch') {
      if (e.type === 'pointerdown' && uiTarget(e)) allowControlPlayback(currentVideo);
      return;
    }
    if (e.type === 'pointerdown') {
      if (uiTarget(e)) { allowExplicitExit(); return; }
      const video = findVideoAtPoint(e.clientX, e.clientY, e);
      if (!video || nativeControlHit(video, e.clientX, e.clientY)) return;
      currentVideo = video;
      if (!isVideoFullscreen(video)) return;
      const target = e.target;
      if (!target || !target.closest) return;
      if (target.closest(UI_SELECTOR)) { allowExplicitExit(); return; }
      const r = video.getBoundingClientRect();
      if (r.width < 10 || r.height < 10 || e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) return;
      if (inCenter(e.clientX, r)) { allowExplicitExit(); return; } // 中间指针全程交回 YouTube
      fullscreenTouchPointers.add(e.pointerId);
    }
    if (!fullscreenTouchPointers.has(e.pointerId)) return;
    // 不取消 pointerdown 的默认行为，保留浏览器生成 Touch Events 供单指手势使用。
    try { e.stopImmediatePropagation(); } catch (err) {}
    if (e.type === 'pointermove') { protectSideExit(); prevent(e); }
    if (e.type === 'pointerup' || e.type === 'pointercancel') fullscreenTouchPointers.delete(e.pointerId);
  }

  function onTouchClick(e) {
    // A touch click may be retargeted to a newly visible play button. A real
    // button touch already cleared touchClickBlock in onTouchStart.
    if (uiTarget(e) && e.pointerType !== 'touch' && !e.sourceCapabilities?.firesTouchEvents) {
      allowExplicitExit();
      return;
    }
    // 某些浏览器仍会生成触摸 click；只拦截视频画面上的触摸合成事件。
    const fromTouch = e.pointerType === 'touch' || (e.sourceCapabilities && e.sourceCapabilities.firesTouchEvents);
    if ((!fromTouch && (e.pointerType || e.detail === 0)) || !touchClickBlock || Date.now() > touchClickBlock.until) return;
    const target = e.target;
    if (!target) return;
    if (!touchClickBlock.video || !eventPath(e).some(el => videoTarget(touchClickBlock.video, el))) return;
    if (Math.hypot(e.clientX - touchClickBlock.x, e.clientY - touchClickBlock.y) > 40) return;
    prevent(e);
    try { e.stopImmediatePropagation(); } catch (err) {}
  }

  function onContextMenu(e) {
    const video = G.video || currentVideo;
    if (!video || uiTarget(e) || !eventPath(e).some(el => videoTarget(video, el))) return;
    // 手势期间（含刚结束的一小段时间）屏蔽长按弹出的菜单。
    // 仅 preventDefault 不够：YouTube 的自定义右键菜单不检查 defaultPrevented，
    // 必须 stopPropagation 让事件根本到不了播放器。
    if ((G.mode !== 'idle' && G.mode !== 'native') || Date.now() < suppressMenuUntil) {
      try { e.stopImmediatePropagation(); } catch (err) {}
      prevent(e);
    }
  }

  /* ------- 事件绑定：window 捕获阶段，页面加载初期注册 ------- */
  // window 先于 document 接收捕获事件，避免 YouTube 在 document 上提前识别下滑退出全屏。
  // 仅接管视频画面；真实控制栏和按钮仍由 YouTube 处理。
  let inputBound = false;
  function bindInput() {
    if (inputBound) return;
    inputBound = true;
    window.addEventListener('touchstart', onTouchStart, { capture: true, passive: false });
    window.addEventListener('touchmove', onTouchMove, { capture: true, passive: false });
    window.addEventListener('touchend', onTouchEnd, { capture: true, passive: false });
    window.addEventListener('touchcancel', onTouchCancel, { capture: true, passive: false });
    window.addEventListener('contextmenu', onContextMenu, { capture: true });
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']) {
      window.addEventListener(type, onFullscreenPointer, { capture: true });
    }
    window.addEventListener('blur', () => fullscreenTouchPointers.clear());
    window.addEventListener('pagehide', () => fullscreenTouchPointers.clear());
    window.addEventListener('click', onTouchClick, { capture: true });
    window.addEventListener('dblclick', onTouchClick, { capture: true });
  }

  const preparedVideos = new WeakSet();
  function prepareVideo(video) {
    if (!video || preparedVideos.has(video)) return;
    // 仅改视频本身和已识别的播放器容器，不禁用整页的滚动。
    video.style.touchAction = 'none';
    const known = video.closest(PLAYER_ROOT_SELECTOR);
    if (known) known.style.touchAction = 'none';
    preparedVideos.add(video);
    video.addEventListener('play', () => {
      if (video.paused) return;
      // Ignore a delayed play from the same tap. A fresh double tap, keyboard
      // toggle or control tap clears the guard before initiating playback.
      if (Date.now() < manualPauses.get(video)) {
        requestPlayback(video, false);
        return;
      }
      manualPauses.delete(video);
      if (settings.shortsPlayer && video.controls) showShortControls(video);
    });
    video.addEventListener('ratechange', () => {
      if (video === currentVideo) report({rate: video.playbackRate});
    });
    for (const event of ['pause', 'ended', 'emptied']) {
      video.addEventListener(event, () => {
        if (keyboardBoost?.video === video) endKeyboardBoost();
        if (event !== 'pause') manualPauses.delete(video);
        if (event === 'emptied' && G.video === video) cancelGesture();
      });
    }
  }

  function tick() {
    installFullscreenExitGuard();
    const list = allVideos();
    for (const video of list) prepareVideo(video);
    if (G.video) {
      // 多视频页不能因为另一个视频更大就取消正在进行的长按或滑动。
      if (!list.includes(G.video) || !visibleArea(G.video)) cancelGesture();
      else { currentVideo = G.video; return; }
    }
    currentVideo = currentVideo && list.includes(currentVideo) && visibleArea(currentVideo) ? currentVideo : findVideo();
  }

  // iPad's inline embed is already full-screen in the app. UIKit owns rotation.
  function handleAutoLandscape() {
    const video = currentVideo;
    const wide = !!(settings.autoLandscape && video &&
      video.videoHeight > 0 && video.videoWidth / video.videoHeight > 1.3);
    if (lastWide !== wide) { lastWide = wide; report({wide}); }
  }

  window.__smartTubeCancelGestures = () => { cancelGesture(); allowExplicitExit(); };
  let poll;
  window.__smartTubeSetGestures = options => {
    cancelGesture();
    allowExplicitExit();
    touchClickBlock = null;
    clearTimeout(mobileTimer);
    clearInterval(poll);
    Object.assign(settings, options);
    discoverRoots(document);
    watchRoot(document);
    tick();
    handleAutoLandscape();
    poll = setInterval(() => { tick(); handleAutoLandscape(); }, 800);
    if (currentVideo) report({rate: currentVideo.playbackRate});
  };

  /* ------------------------- 启动 ------------------------- */
  bindInput();
  installFullscreenExitGuard();
  document.addEventListener('yt-navigate-start', cancelGesture);
  document.addEventListener('yt-navigate-finish', () => { cancelGesture(); setTimeout(tick, 100); });
  window.addEventListener('blur', cancelGesture);
  window.addEventListener('pagehide', cancelGesture);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { cancelGesture(); allowExplicitExit(); }
  });
  window.addEventListener('load', () => setTimeout(tick, 100));
  window.addEventListener('keydown', e => { if (e.key === 'Escape' || e.key === 'f' || e.key === 'F') allowExplicitExit(); }, { capture: true });
  document.addEventListener('fullscreenchange', () => { setTimeout(tick, 100); handleAutoLandscape(); });

  // 调试钩子：控制台可用 __htmlVideoGestures.state 查看手势状态机，便于反馈问题
  try { pageWindow().__htmlVideoGestures = { state: G, getVideo: () => currentVideo, settings: settings, version: VERSION, fullscreenDiagnostics, show: showToast }; } catch (e) {}
})();

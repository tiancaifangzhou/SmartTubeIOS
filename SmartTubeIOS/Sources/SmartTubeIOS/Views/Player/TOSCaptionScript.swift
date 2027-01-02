#if os(iOS)
/// Installed in the YouTube frame, where the player object and its caption module live.
/// Keep real source captions playing while Chinese translations load separately.
enum TOSCaptionScript {
    static let source = #"""
        (() => {
            if (!location.pathname.startsWith('/embed/')) return;
            const player = () => document.getElementById('movie_player') ||
                document.querySelector('.html5-video-player');
            const send = data => window.__nativeYTCallback?.postMessage(JSON.stringify(data));
            const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
            const valid = code => typeof code === 'string' && /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(code);
            const option = key => {
                try {
                    return key === 'tracklist'
                        ? player()?.getOption('captions', key, {includeAsr: true})
                        : player()?.getOption('captions', key);
                } catch { return null; }
            };
            function renderer() {
                try {
                    const args = window.ytplayer?.config?.args || window.ytcfg?.get?.('PLAYER_CONFIG')?.args;
                    const raw = player()?.getPlayerResponse?.() || window.ytInitialPlayerResponse ||
                        args?.raw_player_response || args?.player_response;
                    const response = typeof raw === 'string' ? JSON.parse(raw) : raw;
                    return response?.captions?.playerCaptionsTracklistRenderer || {};
                } catch { return {}; }
            }
            function languages() {
                const list = renderer().translationLanguages || option('translationLanguages') || [];
                return Array.isArray(list) ? list.filter(item => valid(item?.languageCode)) : [];
            }
            const text = value => typeof value === 'string' ? value :
                value?.simpleText || value?.runs?.map(run => run.text).join('') || '';
            const normalize = value => value.normalize('NFKC').toLowerCase().replace(/\s/g, '');
            const aliases = new Map();
            function announce() {
                const list = languages();
                if (!list.length) return false;
                for (const item of list) {
                    const name = text(item.languageName || item.name);
                    if (name) aliases.set(normalize(name), item.languageCode);
                }
                send({type: 'captionLanguages', codes: list.map(item => item.languageCode)});
                return true;
            }
            let attempts = 0;
            const timer = setInterval(() => {
                if (announce() || ++attempts >= 12) clearInterval(timer);
            }, 1000);

            // Observe the built-in gear menu without intercepting its taps. Only interpret
            // language names inside an auto-translate panel, never a normal audio menu.
            for (const name of ['中文（简体）','中文（简体中文）','简体中文','Chinese (Simplified)'])
                aliases.set(normalize(name), 'zh-Hans');
            for (const name of ['中文（繁体）','中文（繁體）','繁體中文','繁体中文','Chinese (Traditional)'])
                aliases.set(normalize(name), 'zh-Hant');
            let choosingTranslation = false;
            document.addEventListener('click', event => {
                const row = event.target.closest?.('button,[role="button"],[role="menuitemradio"],[role="menuitem"],' +
                    'ytm-menu-service-item-renderer,ytm-list-item-renderer,.ytp-menuitem,li') || event.target;
                const name = normalize((row.innerText || row.textContent || '').trim());
                const isTranslate = /^(自动翻译|自動翻譯|auto-?translate)$/i;
                if (isTranslate.test(name)) {
                    choosingTranslation = true;
                    announce();
                    return;
                }
                const code = aliases.get(name);
                const panel = row.closest?.('[role="dialog"],.ytp-panel,ytm-bottom-sheet-renderer,ytm-menu-popup-renderer');
                const heading = panel?.querySelector('h1,h2,h3,[role="heading"],.ytp-panel-title')?.textContent || '';
                if (code && (choosingTranslation || isTranslate.test(normalize(heading)))) {
                    send({type: 'captionChoice', code});
                } else if (/^(关闭|關閉|off)$/.test(name) &&
                           /字幕|captions|subtitles/i.test(heading)) {
                    send({type: 'captionChoice', code: ''});
                }
                choosingTranslation = false;
            }, true);

            let currentRequest = null;
            let liveTimer = null;
            let lastStyle;
            const captionNodes = () => {
                const segments = document.querySelectorAll('.ytp-caption-segment');
                return segments.length ? segments : document.querySelectorAll(
                    '.captions-text, .ytp-caption-window-container .caption-window, .player-captions-text');
            };
            function measureCaptions(nodes = captionNodes()) {
                if (currentRequest == null || !window.innerWidth || !window.innerHeight) return;
                for (const node of nodes) {
                    if (!node.textContent?.trim()) continue;
                    const rect = node.getBoundingClientRect?.();
                    if (!rect?.height || !rect.width) continue;
                    const style = window.getComputedStyle(node);
                    if (style.visibility === 'hidden' || style.opacity === '0') continue;
                    // Normalize by the frame rather than the Retina pixel count.
                    const scale = node.offsetHeight ? rect.height / node.offsetHeight : 1;
                    const size = parseFloat(style.fontSize) * scale;
                    if (!Number.isFinite(size) || size < 10 || size > 120) continue;
                    const box = node.closest?.('.caption-window, .captions-text')?.getBoundingClientRect() || rect;
                    const data = {type: 'captionStyle', request: currentRequest,
                        size: Math.round(size * 10) / 10, top: Math.round(box.top),
                        width: window.innerWidth, height: window.innerHeight};
                    const key = JSON.stringify(data);
                    if (key !== lastStyle) { lastStyle = key; send(data); }
                    return;
                }
            }
            function readLine(includeHidden = false) {
                // YouTube typically paints spans. WebKit may instead put timed text
                // on the video element. Don't read the title or other player chrome.
                const nodes = captionNodes();
                measureCaptions(nodes);
                const text = Array.from(nodes, node => node.textContent).join(' ').trim();
                if (text) return text;
                const video = document.querySelector('video');
                const tracks = Array.from(video?.textTracks || []);
                for (const mode of includeHidden ? ['showing', 'hidden'] : ['showing']) {
                    for (const track of tracks) {
                        if (!['captions','subtitles'].includes(track.kind) || track.mode !== mode) continue;
                        if (mode === 'hidden' && track.language && active().languageCode &&
                            track.language !== active().languageCode) continue;
                        const line = Array.from(track.activeCues || [], cue => cue.text).join(' ').trim();
                        if (line) return line;
                    }
                }
                return '';
            }
            const isChinese = code => /^(zh|cmn|yue)(-|$)/i.test(code);
            const hasHan = text => /[\u3400-\u9fff]/.test(text);
            function cancelLive() {
                clearInterval(liveTimer);
                liveTimer = null;
            }
            function trackList() {
                const tracks = option('tracklist');
                return Array.isArray(tracks) ? tracks : [];
            }
            function activateOriginal(request, preferred) {
                cancelLive();
                currentRequest = request;
                const tracks = [...trackList(), ...(renderer().captionTracks || [])].filter(t => !t.translationLanguage);
                const base = preferred || tracks.find(t => t.isDefault) || tracks.find(t => t.kind === 'asr') ||
                    tracks[0] || (active().languageCode ? active() : null);
                try {
                    player()?.loadModule?.('captions');
                    if (player()?.isSubtitlesOn?.() === false) player().toggleSubtitlesOn?.();
                } catch {}
                if (base && (!matches(base.languageCode) || active().translationLanguage)) {
                    const original = {...base};
                    delete original.translationLanguage;
                    setTrack(original);
                }
                return base;
            }
            window.__smartTubeOriginal = request => { activateOriginal(request); };
            function startLive(request, preferred) {
                const base = activateOriginal(request, preferred);
                let previous = null;
                liveTimer = setInterval(() => {
                    if (request !== currentRequest) return;
                    const line = readLine(true).replace(/\s+/g, ' ').trim().slice(0, 1000);
                    if (line === previous) return;
                    previous = line;
                    let source = active().languageCode || base?.languageCode || '';
                    if (isChinese(source) && !hasHan(line) && base && !isChinese(base.languageCode)) {
                        source = base.languageCode;
                    }
                    send({type: 'captionLine', request, source, line});
                }, 250);
            }
            window.__smartTubeLive = startLive;
            const active = () => option('track') || {};
            const matches = code => {
                // Some players remember the last language even while CC is disabled.
                if (typeof player()?.isSubtitlesOn === 'function' && !player().isSubtitlesOn()) return false;
                const track = active();
                return (track.translationLanguage?.languageCode || track.languageCode) === code;
            };
            function setTrack(track) {
                try { player()?.setOption('captions', 'track', track); } catch {}
            }
            const isASR = track => track.kind === 'asr' || track.vssId?.startsWith('a.') === true;
            function pick(tracks, code) {
                return tracks.find(t => t.languageCode === code) ||
                    tracks.find(t => t.languageCode === active().languageCode && t.isTranslatable !== false) ||
                    tracks.find(t => t.isTranslatable !== false && !isASR(t)) ||
                    tracks.find(t => t.isTranslatable !== false);
            }
            function chineseTrack(tracks) {
                const rank = t => {
                    const tag = t.languageCode?.toLowerCase().replaceAll('_', '-') || '';
                    if (!/^(zh|cmn|yue)(-|$)/.test(tag)) return 99;
                    const variant = /-(hans|cn|sg)(-|$)/.test(tag) ? 0 :
                        /^(zh|cmn)$/.test(tag) ? 1 : 2;
                    // Match CaptionTrack.preferredChinese: all manual variants precede ASR.
                    return (isASR(t) ? 3 : 0) + variant;
                };
                return tracks.filter(t => !t.translationLanguage && rank(t) < 99)
                    .sort((a, b) => rank(a) - rank(b))[0];
            }
            // A selected YouTube track can precede the first cue by several
            // seconds. Keep it active while retrying the timed-text endpoint.
            async function verifyCloud(code, request, source) {
                const target = languages().find(t => t.languageCode === code) || {languageCode: code};
                const apply = () => setTrack({...source, translationLanguage: target});
                const verified = () => matches(code) && hasHan(readLine());
                const pollMs = 250, retryMs = 3000, playingMs = 8000, limitMs = 12000;
                let played = 0, retry, recovered;
                apply();
                for (let elapsed = pollMs; elapsed <= limitMs && played < playingMs; elapsed += pollMs) {
                    await wait(pollMs);
                    if (request !== currentRequest) return;
                    if (verified()) return {enabled: true};
                    if (recovered) return {vtt: recovered};
                    const video = document.querySelector('video');
                    if (video && !video.paused && !video.seeking && video.readyState >= 3) played += pollMs;
                    if (elapsed === retryMs) {
                        // Do not restart an accepted track during a silent gap.
                        if (!matches(code)) apply();
                        retry = translatedText(code, request, source, true).then(text => { recovered = text; });
                    }
                }
                // Never declare failure while the last cloud request is pending.
                await retry;
                if (request !== currentRequest) return;
                if (verified()) return {enabled: true};
                return recovered ? {vtt: recovered} : {cloudFailed: true};
            }
            async function select(code, request, automatic) {
                cancelLive();
                if (!code && request === currentRequest) measureCaptions();
                currentRequest = request;
                if (!code) {
                    // The native overlay can take over using the same request number.
                    currentRequest = null;
                    setTrack({});
                    try {
                        if (player()?.isSubtitlesOn?.() === true) player().toggleSubtitlesOff?.();
                    } catch {}
                    return;
                }
                if (!valid(code)) return;
                measureCaptions();
                const report = data => {
                    if (request !== currentRequest) return;
                    if (data.vtt) measureCaptions();
                    send({type: 'captionResult', request, code, ...data});
                };
                // Let YouTube handle the original click first. Do not override a working choice.
                await wait(300);
                if (request !== currentRequest) return;
                let source, chinese;
                // A remembered ASR or translated track can have the same language as a manual one.
                const selected = () => matches(code) && (!chinese ||
                    (!active().translationLanguage && (isASR(chinese) || !isASR(active()))));
                if (automatic || !matches(code) || (isChinese(code) && !hasHan(readLine()))) {
                    try { player()?.loadModule?.('captions'); } catch {}
                    for (let i = 0; i < 8 && !option('tracklist')?.length; i++) {
                        await wait(150);
                        if (request !== currentRequest) return;
                    }
                    const tracks = [...trackList()];
                    const raw = renderer().captionTracks || [];
                    // Some mobile players expose neither API even with CC playing.
                    if (isChinese(code) && !tracks.length && !raw.length) {
                        const recent = playerCaptionURLs()[0];
                        if (recent) {
                            tracks.push({languageCode: recent.searchParams.get('lang'),
                                kind: recent.searchParams.get('kind') || ''});
                        }
                    }
                    chinese = automatic && chineseTrack([...tracks, ...raw]);
                    if (chinese) code = chinese.languageCode;
                    source = chinese || pick([...tracks, ...raw], code) ||
                        (isChinese(code) && (tracks[0] || raw[0]));
                    // A gear selection may set the preference before the first cue.
                    // Never replace a working source with an unverified Chinese track.
                    if (isChinese(code) && source && source.languageCode !== code &&
                        !(matches(code) && hasHan(readLine()))) {
                        startLive(request, source);
                        report({sourceOnly: true});
                        const vtt = await translatedText(code, request, source);
                        if (request !== currentRequest) return;
                        if (vtt) {
                            report({vtt});
                            return;
                        }
                        if (code === 'zh-Hans' && source.isTranslatable !== false) {
                            // Try the player's own translation after an empty timed-text
                            // response. Only actual Chinese cues prove success.
                            cancelLive();
                            const result = await verifyCloud(code, request, source);
                            if (!result || request !== currentRequest) return;
                            if (!result.enabled) startLive(request, source);
                            report(result);
                            return;
                        }
                        report({cloudFailed: true});
                        return;
                    }
                    if (source && !selected()) {
                        try {
                            if (player()?.isSubtitlesOn?.() === false) player().toggleSubtitlesOn?.();
                        } catch {}
                        const base = {...source};
                        delete base.translationLanguage;
                        setTrack(base);
                        if (!isChinese(code) && base.languageCode !== code) {
                            await wait(350);
                            if (request !== currentRequest) return;
                            const target = languages().find(t => t.languageCode === code) || {languageCode: code};
                            setTrack({...base, translationLanguage: target});
                        }
                    }
                }
                await wait(750);
                if (request !== currentRequest) return;
                // A successful setOption only confirms the preference. A mobile
                // embed can return that code even if no translated cues arrived.
                for (let i = 0; i < 10 && selected(); i++) {
                    const line = readLine();
                    if (line && (!isChinese(code) || hasHan(line))) {
                        report({enabled: true});
                        return;
                    }
                    await wait(250);
                    if (request !== currentRequest) return;
                }

                const vtt = await translatedText(code, request, source);
                report(vtt ? {vtt} : {});
            }
            function playerCaptionURLs() {
                const urls = [];
                const entries = globalThis.performance?.getEntriesByType?.('resource') || [];
                for (const entry of entries.reverse()) {
                    if (!entry.name.includes('/api/timedtext')) continue;
                    let url;
                    try { url = new URL(entry.name); } catch { continue; }
                    if (url.origin !== location.origin || url.pathname !== '/api/timedtext') continue;
                    const params = url.searchParams;
                    if (params.get('v') !== location.pathname.split('/')[2] ||
                        !valid(params.get('lang')) || params.has('tlang')) continue;
                    urls.push(url);
                }
                return urls;
            }
            function captionURL(raw, track, code) {
                if (!raw) return;
                let url;
                try { url = new URL(raw, location.href); } catch { return; }
                if (url.origin !== location.origin || url.pathname !== '/api/timedtext') return;
                const params = url.searchParams;
                const id = location.pathname.split('/')[2];
                if (params.has('v') && params.get('v') !== id) return;
                // Keep the exact encoding of the other signed parameters.
                const query = url.search.slice(1).split('&').filter(x => !/^(fmt|tlang)=/.test(x));
                query.push('fmt=vtt');
                if (track.languageCode !== code) query.push('tlang=' + encodeURIComponent(code));
                url.search = query.join('&');
                return url;
            }
            async function translatedText(code, request, source, retry = false) {
                const tracks = [...(renderer().captionTracks || []), ...trackList()];
                const track = source || pick(tracks, code);
                if (!track) return null;
                const raw = tracks.find(t => t.baseUrl && t.languageCode === track.languageCode && isASR(t) === isASR(track) &&
                    (!t.vssId || !track.vssId || t.vssId === track.vssId));
                const attempted = new Set();
                // The player may have loaded a fresher caption URL than the one in
                // the initial metadata. Only reuse that video's same-origin track
                // inside this frame. Neither URLs nor session data go to Swift.
                const signal = AbortSignal.timeout(8000);
                for (let pass = 0; pass < 2; pass++) {
                    if (pass) await wait(750);
                    if (request !== currentRequest || signal.aborted) return null;
                    const asr = isASR(track);
                    const latest = playerCaptionURLs().find(url =>
                        url.searchParams.get('lang') === track.languageCode &&
                        (url.searchParams.get('kind') === 'asr') === asr);
                    const candidates = [captionURL(latest?.href, track, code),
                        captionURL(raw?.baseUrl || track.baseUrl, track, code)];
                    for (const url of candidates) {
                        if (!url || attempted.has(url.href)) continue;
                        if (request !== currentRequest || signal.aborted) return null;
                        attempted.add(url.href);
                        try {
                            const response = await fetch(url, {signal, cache: retry ? 'no-cache' : 'default'});
                            if (!response.ok) continue;
                            const vtt = await response.text();
                            if (vtt.includes('-->') && (!isChinese(code) || hasHan(vtt))) return vtt;
                        } catch { /* Try the other same-origin caption source. */ }
                    }
                }
                return null;
            }
            window.__smartTubeCaptions = (code, request, automatic = false) => {
                select(code, request, automatic).catch(() => {
                    if (currentRequest === request) send({type: 'captionResult', request, cloudFailed: true});
                });
            };
        })();
        """#
}
#endif

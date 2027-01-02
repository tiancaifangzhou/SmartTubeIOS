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
            let download;
            function cancelDownload() {
                download?.abort();
                download = null;
            }
            // Only a short error category crosses the bridge, never a caption URL.
            let cloudIssue = '';
            function noteIssue(request, issue) {
                if (request === currentRequest && cloudIssue !== 'limited') cloudIssue = issue;
            }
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
                cancelDownload();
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
            function startLive(request, preferred, onSource) {
                const base = activateOriginal(request, preferred);
                let previous = null;
                liveTimer = setInterval(() => {
                    if (request !== currentRequest) return;
                    const line = readLine(true).replace(/\s+/g, ' ').trim().slice(0, 1000);
                    if (line && onSource && !document.querySelector('video')?.paused) {
                        const retry = onSource;
                        onSource = null;
                        retry();
                    }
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
                const target = track.translationLanguage;
                return (typeof target === 'string' ? target : target?.languageCode || track.languageCode) === code;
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
            async function verifyCloud(code, request, source, refreshed) {
                const target = languages().find(t => t.languageCode === code) || {languageCode: code};
                const apply = () => setTrack({...source, translationLanguage: target});
                const verified = () => matches(code) && hasHan(readLine());
                const pollMs = 250, retryMs = 1500, playingMs = 8000, limitMs = 18000;
                let played = 0, stalled = 0, pending, recovered;
                // A fast file avoids a visible CC switch. Otherwise let the player
                // translate while timed text is still in flight.
                const load = async refresh => {
                    pending = true;
                    recovered = await translatedText(code, request, source, refresh);
                    pending = false;
                };
                let file = load(refreshed);
                await Promise.race([file, wait(120)]);
                if (request !== currentRequest) return;
                if (recovered) return {vtt: recovered};
                apply();
                for (let elapsed = pollMs; elapsed <= limitMs && played < playingMs; elapsed += pollMs) {
                    // A ready file can be handed off between player polls. Empty
                    // responses must not shorten the time allowed for speech.
                    const tick = wait(pollMs);
                    if (pending) await Promise.race([file, tick]);
                    if (!recovered) await tick;
                    if (request !== currentRequest) return;
                    const selected = matches(code);
                    const line = selected ? readLine() : '';
                    if (hasHan(line)) return {enabled: true};
                    if (recovered) return {vtt: recovered};
                    const video = document.querySelector('video');
                    // A selected track can be silent throughout an intro or after
                    // seeking. Count time with visible source cues, not silence.
                    if (video && !video.paused && !video.seeking && video.readyState >= 3) {
                        stalled = 0;
                        if (!selected || line) played += pollMs;
                    } else if ((stalled += pollMs) >= 12000) break;
                    // Keep an accepted track through silent gaps. Refresh a failed
                    // file once, without duplicating an outstanding download.
                    if (elapsed === retryMs && !selected) apply();
                    if (elapsed >= retryMs && !pending && !refreshed && cloudIssue !== 'limited') {
                        refreshed = true;
                        file = load(true);
                    }
                }
                // Never declare failure while the last cloud request is pending.
                await file;
                if (request !== currentRequest) return;
                if (verified()) return {enabled: true};
                return recovered ? {vtt: recovered} : {cloudFailed: true};
            }
            async function select(code, request, automatic, retryCloud) {
                cancelLive();
                cancelDownload();
                cloudIssue = '';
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
                    if (!data.vtt && !data.enabled && !data.sourceOnly && cloudIssue) data.issue = cloudIssue;
                    send({type: 'captionResult', request, code, ...data});
                };
                // Yield to the click handler, but don't delay Chinese selection
                // when the embed already has its caption metadata.
                await wait(code === 'zh-Hans' ? 0 : 300);
                if (request !== currentRequest) return;
                let source, chinese;
                // A remembered ASR or translated track can have the same language as a manual one.
                const selected = () => matches(code) && (!chinese ||
                    (!active().translationLanguage && (isASR(chinese) || !isASR(active()))));
                if (automatic || !matches(code) || (isChinese(code) && !hasHan(readLine()))) {
                    try { player()?.loadModule?.('captions'); } catch {}
                    for (let i = 0; i < 8 && !trackList().length && !renderer().captionTracks?.length; i++) {
                        await wait(150);
                        if (request !== currentRequest) return;
                    }
                    const tracks = [...trackList()];
                    const raw = renderer().captionTracks || [];
                    // Some mobile players expose neither API even with CC playing.
                    if (isChinese(code) && !tracks.length && !raw.length) {
                        const recent = playerCaptionURLs()[0] || playerCaptionURLs(code)[0];
                        if (recent) {
                            tracks.push({languageCode: recent.searchParams.get('lang'),
                                kind: recent.searchParams.get('kind') || ''});
                        } else {
                            const base = {...active()};
                            delete base.translationLanguage;
                            if (valid(base.languageCode)) tracks.push(base);
                        }
                    }
                    const available = [...tracks, ...raw];
                    chinese = automatic && chineseTrack(available);
                    if (chinese) code = chinese.languageCode;
                    // Do not choose the same unavailable Chinese original again
                    // when a translatable non-Chinese source is available.
                    const alternative = retryCloud && pick(available.filter(t =>
                        !t.translationLanguage && valid(t.languageCode) && !isChinese(t.languageCode)), code);
                    source = chinese || alternative || pick(available, code) ||
                        (isChinese(code) && available[0]);
                    // A gear selection may set the preference before the first cue.
                    // Never replace a working source with an unverified Chinese track.
                    if (isChinese(code) && source && source.languageCode !== code &&
                        !(matches(code) && hasHan(readLine()))) {
                        startLive(request, source);
                        report({sourceOnly: true});
                        if (code === 'zh-Hans' && source.isTranslatable !== false) {
                            const result = await verifyCloud(code, request, source, retryCloud);
                            if (!result || request !== currentRequest) return;
                            if (result.enabled) {
                                cancelLive();
                                cancelDownload();
                            } else if (result.cloudFailed || matches(code)) {
                                // Late track URLs can appear only after speech resumes.
                                // For explicit cloud mode, allow one bounded retry with
                                // the original still visible. Never poll per sentence.
                                const retry = !automatic && !retryCloud && result.cloudFailed && cloudIssue !== 'limited' ? async () => {
                                    await wait(2000);
                                    if (currentRequest !== request) return;
                                    try {
                                        const late = await translatedText(code, request, source, true);
                                        if (late) report({vtt: late});
                                    } catch { /* Keep the original available. */ }
                                } : null;
                                startLive(request, source, retry);
                            }
                            report(result);
                            return;
                        }
                        const vtt = await translatedText(code, request, source, retryCloud);
                        report(vtt ? {vtt} : {cloudFailed: true});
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

                const vtt = await translatedText(code, request, source, retryCloud);
                report(vtt ? {vtt} : {});
            }
            function playerCaptionURLs(target = '') {
                const urls = [];
                const entries = globalThis.performance?.getEntriesByType?.('resource') || [];
                for (const entry of entries.reverse()) {
                    if (!entry.name.includes('/api/timedtext')) continue;
                    let url;
                    try { url = new URL(entry.name); } catch { continue; }
                    if (url.origin !== location.origin || url.pathname !== '/api/timedtext') continue;
                    const params = url.searchParams;
                    if (params.get('v') !== location.pathname.split('/')[2] ||
                        !valid(params.get('lang')) || (params.get('tlang') || '') !== target) continue;
                    urls.push(url);
                }
                return urls;
            }
            function captionURL(raw, track, code, format = 'vtt') {
                if (!raw) return;
                let url;
                try { url = new URL(raw, location.href); } catch { return; }
                if (url.origin !== location.origin || url.pathname !== '/api/timedtext') return;
                const params = url.searchParams;
                const id = location.pathname.split('/')[2];
                if (params.has('v') && params.get('v') !== id) return;
                // Keep the exact encoding of the other signed parameters.
                const query = url.search.slice(1).split('&').filter(x => !/^(fmt|tlang)=/.test(x));
                query.push('fmt=' + format);
                if (track.languageCode !== code) query.push('tlang=' + encodeURIComponent(code));
                url.search = query.join('&');
                return url;
            }
            // YouTube also serves timed text as JSON3. Forward plain cues only,
            // using the existing WebVTT handoff and its playback-time alignment.
            function cueFile(body, code) {
                const acceptable = line => !isChinese(code) || hasHan(line);
                if (!body.trimStart().startsWith('{') && body.includes('-->')) {
                    return acceptable(body) ? body : null;
                }
                if (!body.trimStart().startsWith('{')) return null;
                const events = JSON.parse(body).events;
                if (!Array.isArray(events)) return null;
                const stamp = ms => {
                    const pad = (n, width = 2) => String(Math.floor(n)).padStart(width, '0');
                    return pad(ms / 3600000) + ':' + pad(ms / 60000 % 60) + ':' +
                        pad(ms / 1000 % 60) + '.' + pad(ms % 1000, 3);
                };
                const cues = [];
                for (const event of events) {
                    const start = event?.tStartMs, duration = event?.dDurationMs;
                    if (!Number.isSafeInteger(start) || start < 0 || !Number.isSafeInteger(duration) ||
                        duration <= 0 || !Array.isArray(event.segs)) continue;
                    const line = event.segs.map(s => typeof s?.utf8 === 'string' ? s.utf8 : '')
                        .join('').replace(/\s+/g, ' ').trim();
                    if (line) cues.push(stamp(start) + ' --> ' + stamp(start + duration) + '\n' + line);
                }
                const text = cues.join('\n\n');
                return text && acceptable(text) ? 'WEBVTT\n\n' + text : null;
            }
            async function translatedText(code, request, source, retry = false) {
                if (cloudIssue === 'limited' || request !== currentRequest) return null;
                const tracks = () => [...(renderer().captionTracks || []), ...trackList()];
                const track = source || pick(tracks(), code);
                if (!track) {
                    noteIssue(request, 'missing');
                    return null;
                }
                const attempted = new Set();
                const controller = new AbortController();
                download = controller;
                const signal = controller.signal;
                AbortSignal.timeout(8000).addEventListener('abort', () => controller.abort(), {once: true});
                for (let pass = 0; pass < 2; pass++) {
                    if (pass) await wait(750);
                    if (request !== currentRequest || signal.aborted) return null;
                    const list = tracks();
                    const raw = list.find(t => t.baseUrl && t.languageCode === track.languageCode &&
                        isASR(t) === isASR(track) && (!t.vssId || !track.vssId || t.vssId === track.vssId));
                    const sameTrack = url => url.searchParams.get('lang') === track.languageCode &&
                        (url.searchParams.get('kind') === 'asr') === isASR(track);
                    const latest = playerCaptionURLs().find(sameTrack);
                    // Preserve the player's actual same-video translation request,
                    // including the target and signed query, when one is available.
                    const translated = track.languageCode !== code && playerCaptionURLs(code).find(sameTrack);
                    const candidates = [];
                    if (translated) {
                        const format = translated.searchParams.get('fmt');
                        candidates.push(['vtt','json3'].includes(format) ? translated :
                            captionURL(translated.href, track, code));
                    }
                    const base = raw?.baseUrl || track.baseUrl;
                    candidates.push(captionURL(latest?.href, track, code), captionURL(base, track, code));
                    if (retry && code === 'zh-Hans' && track.languageCode !== code) {
                        candidates.push(captionURL(latest?.href || base, track, code, 'json3'));
                        // Some videos have both a manual and an ASR source; one
                        // track may return empty translations while another works.
                        const alternate = list.find(t => t.baseUrl && t.isTranslatable === true &&
                            !t.translationLanguage && !isChinese(t.languageCode) &&
                            (t.languageCode !== track.languageCode || isASR(t) !== isASR(track)));
                        if (alternate) candidates.push(captionURL(alternate.baseUrl, alternate, code));
                    }
                    for (const url of candidates) {
                        if (!url || attempted.has(url.href)) continue;
                        if (request !== currentRequest || signal.aborted || attempted.size >= 5) return null;
                        attempted.add(url.href);
                        try {
                            const response = await fetch(url, {signal, cache: retry ? 'no-cache' : 'default'});
                            if (signal.aborted || request !== currentRequest) return null;
                            if (response.status === 429) {
                                noteIssue(request, 'limited');
                                return null;
                            }
                            if (!response.ok) {
                                noteIssue(request, response.status === 403 ? 'denied' : 'network');
                                continue;
                            }
                            const body = await response.text();
                            const vtt = cueFile(body, code);
                            if (vtt) return vtt;
                            noteIssue(request, body.trim() ? 'untranslated' : 'empty');
                        } catch { noteIssue(request, 'network'); }
                    }
                }
                return null;
            }
            window.__smartTubeCaptions = (code, request, automatic = false, retryCloud = false) => {
                select(code, request, automatic, retryCloud).catch(() => {
                    if (currentRequest === request) send({type: 'captionResult', request, cloudFailed: true});
                });
            };
        })();
        """#
}
#endif

#if os(iOS)
/// Installed in the YouTube frame, where the player object and its caption module live.
/// The embed can discard a translation selected with CC off. Select a real source first,
/// then verify the translation after the module has had time to update.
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
            function readLine() {
                // YouTube typically paints spans. WebKit may instead put timed text
                // on the video element. Don't read the title or other player chrome.
                const segments = document.querySelectorAll('.ytp-caption-segment');
                const nodes = segments.length ? segments : document.querySelectorAll(
                    '.captions-text, .ytp-caption-window-container .caption-window, .player-captions-text');
                const text = Array.from(nodes, node => node.textContent).join(' ').trim();
                if (text) return text;
                const video = document.querySelector('video');
                for (const track of Array.from(video?.textTracks || [])) {
                    if (!['captions','subtitles'].includes(track.kind) || track.mode !== 'showing') continue;
                    const line = Array.from(track.activeCues || [], cue => cue.text).join(' ').trim();
                    if (line) return line;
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
            function startLive(request, preferred) {
                cancelLive();
                currentRequest = request;
                const tracks = [...trackList(), ...(renderer().captionTracks || [])];
                const base = preferred || chineseTrack(tracks) ||
                    tracks.find(t => t.languageCode === active().languageCode && !t.translationLanguage) ||
                    tracks.find(t => !t.translationLanguage);
                try {
                    player()?.loadModule?.('captions');
                    if (player()?.isSubtitlesOn?.() === false) player().toggleSubtitlesOn?.();
                } catch {}
                if (base) {
                    const original = {...base};
                    delete original.translationLanguage;
                    setTrack(original);
                }
                let previous = null;
                liveTimer = setInterval(() => {
                    if (request !== currentRequest) return;
                    const line = readLine().replace(/\s+/g, ' ').trim().slice(0, 1000);
                    if (line === previous) return;
                    previous = line;
                    const source = active().languageCode || base?.languageCode || '';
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
            function pick(tracks, code) {
                return tracks.find(t => t.languageCode === code) ||
                    tracks.find(t => t.languageCode === active().languageCode && t.isTranslatable !== false) ||
                    tracks.find(t => t.isTranslatable !== false && t.kind !== 'asr') ||
                    tracks.find(t => t.isTranslatable !== false);
            }
            function chineseTrack(tracks) {
                const rank = t => {
                    const tag = t.languageCode?.toLowerCase().replaceAll('_', '-') || '';
                    if (!/^(zh|cmn|yue)(-|$)/.test(tag)) return 99;
                    const variant = /-(hans|cn|sg)(-|$)/.test(tag) ? 0 :
                        /^(zh|cmn)$/.test(tag) ? 1 : 2;
                    return variant * 2 + Number(t.kind === 'asr');
                };
                return tracks.filter(t => !t.translationLanguage && rank(t) < 99)
                    .sort((a, b) => rank(a) - rank(b))[0];
            }
            async function select(code, request, automatic) {
                cancelLive();
                currentRequest = request;
                if (!code) { setTrack({}); return; }
                if (!valid(code)) return;
                const report = data => {
                    if (request === currentRequest) send({type: 'captionResult', request, code, ...data});
                };
                // Let YouTube handle the original click first. Do not override a working choice.
                await wait(300);
                if (request !== currentRequest) return;
                let original;
                if (automatic || !matches(code)) {
                    try { player()?.loadModule?.('captions'); } catch {}
                    for (let i = 0; i < 8 && !option('tracklist')?.length; i++) {
                        await wait(150);
                        if (request !== currentRequest) return;
                    }
                    const tracks = trackList();
                    const raw = renderer().captionTracks || [];
                    const chinese = automatic && chineseTrack([...tracks, ...raw]);
                    if (chinese) code = chinese.languageCode;
                    const source = chinese || pick(tracks, code) || pick(raw, code) ||
                        (automatic && (tracks[0] || raw[0]));
                    if (source && (!matches(code) || (chinese && active().translationLanguage) ||
                        (automatic && !chinese && !hasHan(readLine())))) {
                        try {
                            if (player()?.isSubtitlesOn?.() === false) player().toggleSubtitlesOn?.();
                        } catch {}
                        const base = {...source};
                        delete base.translationLanguage;
                        original = base;
                        // Keep the source track on while fetching translated text.
                        // A failed translation must not make the working subtitles vanish.
                        if (base.languageCode !== code && automatic && isChinese(code)) {
                            startLive(request, base);
                            report({sourceOnly: true});
                            const vtt = await translatedText(code);
                            if (vtt) report({vtt});
                            return;
                        }
                        setTrack(base);
                        if (base.languageCode !== code) {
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
                for (let i = 0; i < 10 && matches(code); i++) {
                    const line = readLine();
                    if (line && (!isChinese(code) || hasHan(line))) {
                        report({enabled: true});
                        return;
                    }
                    await wait(250);
                    if (request !== currentRequest) return;
                }

                if (isChinese(code) && original && !isChinese(original.languageCode)) {
                    setTrack(original);
                }
                const vtt = await translatedText(code);
                report(vtt ? {vtt} : {});
            }
            async function translatedText(code) {
                // Some mobile embeds reject setOption. Fetch the same timed text in
                // the frame's own session for the native, playhead-synced overlay.
                const track = pick(renderer().captionTracks || [], code);
                if (track?.baseUrl) {
                    const url = new URL(track.baseUrl, location.href);
                    if (url.origin === location.origin && url.pathname === '/api/timedtext') {
                        const query = url.search.slice(1).split('&').filter(x => !/^(fmt|tlang)=/.test(x));
                        query.push('fmt=vtt');
                        if (track.languageCode !== code) query.push('tlang=' + encodeURIComponent(code));
                        url.search = query.join('&');
                        const response = await fetch(url, {signal: AbortSignal.timeout(8000)});
                        if (response.ok) {
                            const vtt = await response.text();
                            if (vtt.includes('-->') && (!isChinese(code) || hasHan(vtt))) {
                                return vtt;
                            }
                        }
                    }
                }
                return null;
            }
            window.__smartTubeCaptions = (code, request, automatic = false) => {
                select(code, request, automatic).catch(() => {
                    if (currentRequest === request) send({type: 'captionResult', request});
                });
            };
        })();
        """#
}
#endif

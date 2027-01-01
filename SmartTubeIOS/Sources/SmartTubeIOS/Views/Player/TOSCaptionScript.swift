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
                try { return player()?.getOption('captions', key); } catch { return null; }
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
                currentRequest = request;
                if (!code) { setTrack({}); return; }
                if (!valid(code)) return;
                const report = data => {
                    if (request === currentRequest) send({type: 'captionResult', request, code, ...data});
                };
                // Let YouTube handle the original click first. Do not override a working choice.
                await wait(300);
                if (request !== currentRequest) return;
                if (automatic || !matches(code)) {
                    try { player()?.loadModule?.('captions'); } catch {}
                    for (let i = 0; i < 8 && !option('tracklist')?.length; i++) {
                        await wait(150);
                        if (request !== currentRequest) return;
                    }
                    const tracks = option('tracklist') || [];
                    const raw = renderer().captionTracks || [];
                    const chinese = automatic && chineseTrack([...tracks, ...raw]);
                    if (chinese) code = chinese.languageCode;
                    const source = chinese || pick(tracks, code) || pick(raw, code);
                    if (source && (!matches(code) || (chinese && active().translationLanguage))) {
                        try {
                            if (player()?.isSubtitlesOn?.() === false) player().toggleSubtitlesOn?.();
                        } catch {}
                        const base = {...source};
                        delete base.translationLanguage;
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
                if (matches(code)) { report({enabled: true}); return; }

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
                            if (vtt.includes('-->')) { report({vtt}); return; }
                        }
                    }
                }
                report({});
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

#if os(iOS)
/// Runs in the regular iPad player frame. Leave the CC button and the rest of
/// the player controls alone. Visibility preserves the gear's space in the row.
enum TOSPlaybackSettingsScript {
    static let source = #"""
        (() => {
            if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
            const style = document.createElement('style');
            style.textContent = [
                '.ytp-settings-button',
                '#player-control-overlay .player-settings-icon',
                '#player-control-overlay .player-settings-button',
                ...['设置','設定','Settings','播放器设置','播放设置','Player settings'].flatMap(label =>
                    ['#player-control-overlay', '#movie_player', 'ytm-player-control-overlay-renderer'].flatMap(root =>
                        ['button','[role="button"]','ytm-button-renderer'].map(tag => root + ' ' + tag + '[aria-label="' + label + '"]')))
            ].join(',') + '{visibility:hidden!important;pointer-events:none!important}';
            (document.head || document.documentElement).appendChild(style);

            const heights = new Map([
                ['tiny',144], ['small',240], ['medium',360], ['large',480], ['hd720',720],
                ['hd1080',1080], ['hd1440',1440], ['hd2160',2160], ['hd2880',2880], ['hd4320',4320]
            ]);
            const player = () => document.getElementById('movie_player') ||
                document.querySelector('.html5-video-player');
            function read(fn) {
                try { return fn(); } catch { return null; }
            }
            function available(p) {
                let list = read(() => p.getAvailableQualityLevels());
                if (!Array.isArray(list) || !list.some(key => heights.has(key))) {
                    const details = read(() => p.getAvailableQualityData());
                    list = Array.isArray(details) ? details.map(item => item?.quality) : [];
                }
                return [...new Set(list.filter(key => heights.has(key)))].sort((a,b) => heights.get(b) - heights.get(a));
            }
            let timer, target, deadline, last;
            function publish() {
                const p = player();
                const video = p?.querySelector?.('video') || document.querySelector('video');
                const current = Math.min(video?.videoWidth || 0, video?.videoHeight || 0);
                const manual = typeof p?.setPlaybackQualityRange === 'function' ||
                    typeof p?.setPlaybackQuality === 'function';
                const levels = manual ? available(p).map(key => heights.get(key)) : [];
                let status = '';
                // Some embeds accept a request but ignore it. Only the video can
                // confirm a change; never show the requested value as the result.
                if (target === 'error') status = '切换失败，请重试';
                else if (target === 'auto') status = '已请求自动画质';
                else if (target && current !== target) {
                    status = Date.now() < deadline ? '正在切换至 ' + target + 'p…' : '尚未确认切换至 ' + target + 'p';
                } else if (target) target = null;
                const message = JSON.stringify({type:'playbackQuality', levels, current, status});
                if (message !== last) window.__nativeYTCallback?.postMessage(message);
                last = message;
            }
            window.__smartTubeQuality = action => {
                if (action === 'close') {
                    clearInterval(timer);
                    timer = null;
                    return;
                }
                if (action === 'open') {
                    clearInterval(timer);
                    last = null;
                    timer = setInterval(publish, 1000);
                } else {
                    const p = player();
                    const keys = available(p);
                    const key = action === 0 ? 'auto' : keys.find(k => heights.get(k) === action);
                    if (!key || !keys.length) { target = 'error'; publish(); return; }
                    let sent = false;
                    for (const name of ['setPlaybackQualityRange', 'setPlaybackQuality']) {
                        if (typeof p?.[name] !== 'function') continue;
                        try {
                            const result = name === 'setPlaybackQualityRange' ? p[name](key, key) : p[name](key);
                            if (result !== false) { sent = true; break; }
                        } catch {}
                    }
                    target = sent ? (action || 'auto') : 'error';
                    deadline = Date.now() + 12000;
                }
                publish();
            };
        })();
        """#
}
#endif

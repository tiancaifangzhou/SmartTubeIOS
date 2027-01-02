#if os(iOS)
/// iOS supplies its own top controls. Keep actual caption rendering intact.
enum TOSPlaybackSettingsScript {
    static let source = #"""
        (() => {
            if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
            const style = document.createElement('style');
            style.textContent = [
                '.ytp-settings-button', '.ytp-subtitles-button', '.ytp-mute-button',
                '#player-control-overlay .player-mute-button',
                '#player-control-overlay .player-volume-button',
                '#player-control-overlay .player-subtitles-button',
                '#player-control-overlay .player-captions-button',
                '#player-control-overlay .player-cc-button',
                '#player-control-overlay .player-mute-icon',
                '#player-control-overlay .player-captions-icon',
                ...['Mute','Unmute','Volume','Captions','Subtitles','Closed captions','CC',
                    '静音','取消静音','解除静音','音量','字幕','开启字幕','关闭字幕','靜音','取消靜音','開啟字幕','關閉字幕']
                    .flatMap(label => ['#player-control-overlay', '#movie_player', 'ytm-player-control-overlay-renderer']
                        .flatMap(root => ['button','[role="button"]','ytm-button-renderer']
                            .map(tag => root + ' ' + tag + '[aria-label^="' + label + '" i]'))),
                '#player-control-overlay .player-settings-icon',
                '#player-control-overlay .player-settings-button',
                ...['设置','設定','Settings','播放器设置','播放设置','Player settings'].flatMap(label =>
                    ['#player-control-overlay', '#movie_player', 'ytm-player-control-overlay-renderer'].flatMap(root =>
                        ['button','[role="button"]','ytm-button-renderer'].map(tag => root + ' ' + tag + '[aria-label="' + label + '"]')))
            ].join(',') + '{visibility:hidden!important;pointer-events:none!important}';
            // Some mobile controls are siblings of movie_player. Hide the button
            // itself: a nested SVG can override inherited visibility on the wrapper.
            const button = ':is(button,[role="button"],ytm-button-renderer,yt-icon-button)';
            const ccNames = ['字幕', 'captions', 'subtitles', 'closed caption', 'closed_caption'];
            const labels = ['aria-label','title','data-tooltip-text','data-title-no-tooltip','aria-description']
                .flatMap(attr => [...ccNames.map(name => '[' + attr + '*="' + name + '" i]'),
                    '[' + attr + '="CC" i]']);
            const icon = '.player-captions-icon,.player-cc-icon,.player-subtitles-icon,' +
                '[icon*="closed_caption" i],[data-icon*="closed-caption" i],[aria-label="CC" i]';
            style.textContent += [
                '.ytp-subtitles-button', '.ytp-cc-button', '.ytp-captions-button',
                '.player-subtitles-button', '.player-captions-button', '.player-cc-button',
                '.player-closed-captions-button', 'ytm-player-captions-button-renderer',
                'ytm-player-closed-captions-button-renderer', '[data-smarttube-cc]',
                button + ':is(' + labels.join(',') + ')', button + ':has(' + icon + ')'
            ].join(',') + '{display:none!important;pointer-events:none!important}';
            // WebKit's own media controls use a separate pseudo-element.
            style.textContent += 'video::-webkit-media-controls-toggle-closed-captions-button{display:none!important}';
            const install = () => {
                if (!style.isConnected) (document.head || document.documentElement).appendChild(style);
            };
            install();

            // A few versions use only a text label, with no accessible name.
            const markCC = el => {
                if (/^cc$/i.test(el.textContent.trim())) el.setAttribute('data-smarttube-cc', '');
            };
            document.querySelectorAll(button).forEach(markCC);
            new MutationObserver(records => {
                install();
                for (const record of records) {
                    for (const node of record.addedNodes) {
                        if (node.nodeType === 3) {
                            if (/^cc$/i.test(node.textContent.trim())) {
                                const parent = node.parentElement?.closest(button);
                                if (parent) markCC(parent);
                            }
                        } else if (node.nodeType === 1 && node !== style) {
                            if (node.matches(button)) markCC(node);
                            node.querySelectorAll(button).forEach(markCC);
                        }
                    }
                }
            }).observe(document.documentElement, {childList:true, subtree:true});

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

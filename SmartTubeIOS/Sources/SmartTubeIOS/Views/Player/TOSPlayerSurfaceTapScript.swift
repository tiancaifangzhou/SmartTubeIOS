/// Only pointer and accessibility clicks are handled here. VideoTouchGestures.js
/// owns all finger gestures and suppresses the corresponding synthesized click.
enum TOSPlayerSurfaceTapScript {
    static let source = """
        (function() {
            var mobileHideTimer = null;

            function mobileControls() {
                return document.getElementById('player-control-overlay');
            }

            function reportVisibility(visible) {
                var callback = window.__nativeYTCallback;
                if (callback) callback.postMessage(JSON.stringify({type: 'surfaceTap', controlsVisible: visible}));
            }

            // Return the player for a supported surface, or null otherwise.
            // Callers can use this as a truthiness guard before handling a tap.
            function surfacePlayer(target) {
                var player = document.getElementById('movie_player');
                if (!player || !target || !target.matches) return null;
                // Match known blank backgrounds/containers in YouTube's DOM.
                // matches() checks only the tapped element: a button, icon, or
                // scrubber inside these containers must still receive its tap.
                // Do not use closest(), which would also match their ancestors.
                // These selectors may need updating if YouTube changes its markup.
                var mobile = mobileControls();
                var mobileSurface = mobile && mobile.contains(target) &&
                    target.matches('#player-control-overlay, .player-controls-background, ' +
                        '.player-controls-background-container, .player-controls-content, ' +
                        '.player-controls-middle, .fullscreen-controls, .top-full-screen-controls');
                var videoSurface = player.contains(target) && (target === player ||
                    target.matches('video.html5-main-video, .html5-video-container'));
                if (!mobileSurface && !videoSurface) return null;
                var video = player.querySelector('video');
                if (!video || video.readyState < 2 || video.ended) return null;
                // Leave system fullscreen and unfamiliar player variants alone.
                if (document.fullscreenElement === video) return null;
                if (!mobile && (typeof player.showControls !== 'function' || typeof player.hideControls !== 'function')) return null;
                return player;
            }

            function toggleControls(event, player) {
                event.preventDefault();
                event.stopImmediatePropagation();
                var mobile = mobileControls();
                var visible;
                if (mobile) {
                    // The mobile overlay can be a sibling of movie_player. Its
                    // content is shown by fadein, not the desktop ytp-autohide API.
                    visible = !mobile.classList.contains('fadein');
                    mobile.classList.toggle('fadein', visible);
                    clearTimeout(mobileHideTimer);
                    if (visible) mobileHideTimer = setTimeout(function() {
                        mobile.classList.remove('fadein');
                        reportVisibility(false);
                    }, 4000);
                } else {
                    visible = player.classList.contains('ytp-autohide');
                    if (visible) player.showControls();
                    else player.hideControls();
                }
                reportVisibility(visible);
            }

            // Pointer/trackpad clicks and accessibility activation without a touch.
            document.addEventListener('click', function(event) {
                if (event.button !== 0 || event.pointerType === 'touch') return;
                var player = surfacePlayer(event.target);
                if (player) toggleControls(event, player);
            }, true);
        })();
        """
}

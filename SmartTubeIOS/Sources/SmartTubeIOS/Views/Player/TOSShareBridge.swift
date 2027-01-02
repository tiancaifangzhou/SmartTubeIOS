#if os(iOS)
import SmartTubeIOSCore
import UIKit
import WebKit

/// Translate a tap in the embedded player into an iOS share sheet. The isolated
/// handler accepts a popover anchor only. The app supplies the actual video URL.
@MainActor
final class TOSShareBridge: NSObject, WKScriptMessageHandler {
    static func install(in controller: WKUserContentController) {
        controller.add(TOSShareBridge(), contentWorld: .defaultClient, name: "shareVideo")
        controller.addUserScript(
            WKUserScript(
                source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let frame = message.frameInfo
        guard !frame.isMainFrame, frame.securityOrigin.protocol == "https",
            frame.securityOrigin.host == "www.youtube.com",
            let videoID = frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)),
            let webView = message.webView, webView.window?.isKeyWindow == true,
            let container = webView.superview as? TOSWebPlayerHost.Container,
            container.presentation == .fullScreen, let store = container.store,
            store.vm?.webView === webView, let url = store.shareURL(for: videoID),
            let point = message.body as? [String: Double], let x = point["x"], let y = point["y"],
            (0...1).contains(x), (0...1).contains(y)
        else { return }

        // Present from this player's own window, including in iPad multi-window mode.
        var owner: UIResponder? = container.next
        while let current = owner, !(current is UIViewController) { owner = current.next }
        guard let presenter = owner as? UIViewController, presenter.presentedViewController == nil,
            !presenter.isBeingDismissed
        else { return }

        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if webView.traitCollection.userInterfaceIdiom == .pad { sheet.modalPresentationStyle = .popover }
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = webView
            popover.sourceRect = CGRect(
                x: webView.bounds.width * CGFloat(x), y: webView.bounds.height * CGFloat(y),
                width: 1, height: 1)
        }
        presenter.present(sheet, animated: true)
    }

    static let source = #"""
        (() => {
            if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
            const relay = window.webkit?.messageHandlers?.shareVideo;
            if (!relay) return;
            const share = '.ytp-share-button, .player-share-button, ytm-player-share-button-renderer, ' +
                'ytm-share-button-renderer, .ytp-share-panel-service-button, ytm-share-target-renderer';
            const controls = '#movie_player, #player-control-overlay, ytm-player-control-overlay-renderer';
            function shareButton(event) {
                if (!event.isTrusted || document.hidden) return;
                const target = event.target;
                const button = target.closest?.(share + ', button, [role="button"], a');
                if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true') return;
                const label = (button.getAttribute('aria-label') || button.title || button.textContent || '').trim();
                if (/复制|複製|copy/i.test(label)) return;
                if (button.closest(share)) return button;
                if (button.closest(controls) && /^(分享|共享|分享视频|分享影片|分享此视频|分享此影片|share|share video|share this video)(\s*\(s\))?$/i.test(label))
                    return button;
            }
            function present(event, button) {
                const rect = button.getBoundingClientRect();
                if (!rect.width || !rect.height || !window.innerWidth || !window.innerHeight) return;
                const fraction = (value, span) => Math.min(1, Math.max(0, value / span));
                relay.postMessage({x: fraction(rect.left + rect.width / 2, window.innerWidth),
                    y: fraction(rect.top + rect.height / 2, window.innerHeight)});
                event.preventDefault();
                event.stopImmediatePropagation();
            }
            // A delegated listener also works after YouTube rebuilds its controls.
            window.addEventListener('click', event => {
                if (event.button !== 0 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
                const button = shareButton(event);
                if (button) present(event, button);
            }, true);
        })();
        """#
}
#endif

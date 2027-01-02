#if os(iOS)
import SwiftUI
import UIKit
import WebKit

/// The two SwiftUI trees can overlap during dismissal. Only the current
/// presentation may move the active session's web view or change touch input.
struct TOSWebPlayerHost: UIViewRepresentable {
    let store: TOSPlayerStateStore
    let webView: WKWebView
    let presentation: TOSPlayerStateStore.Presentation

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .black
        container.clipsToBounds = true
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        container.store = store
        container.webView = webView
        container.presentation = presentation
        container.attachWhenVisible()
    }

    final class Container: UIView {
        weak var store: TOSPlayerStateStore?
        weak var webView: WKWebView?
        var presentation: TOSPlayerStateStore.Presentation = .hidden

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachWhenVisible()
        }

        func attachWhenVisible() {
            guard window != nil, let store, let webView else { return }
            store.attachPlayer(webView, to: self, for: presentation)
        }
    }
}

extension TOSPlayerStateStore {
    func attachPlayer(_ webView: WKWebView, to container: UIView, for role: Presentation) {
        guard role != .hidden, presentation == role,
            let vm, !vm.isRetired, vm.webView === webView
        else { return }

        webView.isUserInteractionEnabled = role == .fullScreen
        guard webView.superview !== container else { return }
        webView.scrollView.isScrollEnabled = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        vm.startIfNeededWhenWindowReady()
    }
}
#endif

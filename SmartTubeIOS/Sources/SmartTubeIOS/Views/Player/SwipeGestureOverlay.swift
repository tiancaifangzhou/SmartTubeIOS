import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - SwipeGestureOverlay

#if os(iOS)
/// Shorts navigation owns vertical swipes starting in the middle third only.
/// Taps, horizontal drags and both side strips belong to VideoTouchGestures.js.
struct SwipeGestureOverlay: UIViewRepresentable {
    var onSwipeUp: () -> Void
    var onSwipeDown: () -> Void
    var onPanChanged: ((CGFloat) -> Void)?
    var onSwipeCancelled: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PassthroughGestureView {
        let view = PassthroughGestureView()
        view.backgroundColor = .clear

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator

        pan.maximumNumberOfTouches = 1
        view.managedGestureRecognizers = [pan]
        return view
    }

    func updateUIView(_ uiView: PassthroughGestureView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SwipeGestureOverlay
        private let minDistance: CGFloat = 40

        init(_ parent: SwipeGestureOverlay) { self.parent = parent }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view, view.bounds.width > 0 else { return false }
            let x = touch.location(in: view).x / view.bounds.width
            return x >= 1.0 / 3.0 && x <= 2.0 / 3.0
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: pan.view)
            return abs(delta.y) > abs(delta.x)
        }

        @MainActor @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            let t = gr.translation(in: gr.view)
            switch gr.state {
            case .changed:
                parent.onPanChanged?(t.y)
            case .ended:
                guard abs(t.y) > minDistance, abs(t.y) > abs(t.x) else {
                    parent.onSwipeCancelled?()
                    return
                }
                if t.y < 0 { parent.onSwipeUp() } else { parent.onSwipeDown() }
            case .cancelled, .failed:
                parent.onSwipeCancelled?()
            default:
                break
            }
        }
    }
}

/// A fully click-through view: `hitTest` always returns `nil` so it never becomes
/// the hit-tested view, and its `managedGestureRecognizers` are moved onto the
/// window (rather than kept on this view) once it's installed, so they still
/// receive touches that hit-test to a sibling view below.
final class PassthroughGestureView: UIView {
    var managedGestureRecognizers: [UIGestureRecognizer] = []

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        for gr in managedGestureRecognizers {
            if let currentView = gr.view, currentView !== window {
                currentView.removeGestureRecognizer(gr)
            }
            if let window, gr.view !== window {
                window.addGestureRecognizer(gr)
            }
        }
    }
}
#endif

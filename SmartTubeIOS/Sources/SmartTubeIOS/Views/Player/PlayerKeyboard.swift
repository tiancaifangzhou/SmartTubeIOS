#if os(iOS)
import SmartTubeIOSCore
import SwiftUI
import UIKit
import WebKit
#endif

// Interpret key events independently of focus or the playback backend.
struct PlayerKeyboard {
    enum Key: String { case toggle, back, left, right, louder, quieter, rewind, forward }
    enum Phase: String { case down, repeating, up }
    enum Action: Equatable {
        case toggle, back, seek(Int), volume(Int), beginBoost, endBoost
    }

    static func adjustedVolume(_ volume: Float, percent: Int) -> Float {
        min(1, max(0, volume + Float(percent) / 100))
    }

    private static let seekSeconds = 10
    private enum RightKey { case idle, pending, boosting }
    private var right = RightKey.idle
    var waitingForHold: Bool { right == .pending }

    mutating func handle(_ key: Key, _ phase: Phase) -> Action? {
        if key == .right {
            switch phase {
            case .down:
                if right == .idle { right = .pending }
            case .repeating:
                break
            case .up:
                defer { right = .idle }
                if right == .pending { return .seek(Self.seekSeconds) }
                if right == .boosting { return .endBoost }
            }
            return nil
        }
        guard phase != .up else { return nil }
        switch key {
        case .toggle: return phase == .down ? .toggle : nil
        case .back: return phase == .down ? .back : nil
        case .left, .rewind: return .seek(-Self.seekSeconds)
        case .louder: return .volume(5)
        case .quieter: return .volume(-5)
        case .forward: return .seek(Self.seekSeconds)
        case .right: return nil
        }
    }

    mutating func holdElapsed() -> Action? {
        guard waitingForHold else { return nil }
        right = .boosting
        return .beginBoost
    }

    mutating func cancel() -> Action? {
        defer { right = .idle }
        return right == .boosting ? .endBoost : nil
    }
}

#if os(iOS)
extension PlayerKeyboard.Key {
    init?(_ key: UIKeyboardHIDUsage) {
        switch key {
        case .keyboardSpacebar, .keyboardK: self = .toggle
        case .keyboardEscape: self = .back
        case .keyboardLeftArrow: self = .left
        case .keyboardRightArrow: self = .right
        case .keyboardUpArrow: self = .louder
        case .keyboardDownArrow: self = .quieter
        case .keyboardJ: self = .rewind
        case .keyboardL: self = .forward
        default: return nil
        }
    }
}

/// WebKit may take first responder after touching the player. Keep this relay in
/// a separate content world so page scripts cannot issue native key commands.
@MainActor
final class PlayerKeyboardBridge: NSObject, WKScriptMessageHandler {
    weak var controller: PlayerKeyboardControls.Controller?

    func install(in content: WKUserContentController) {
        content.add(self, contentWorld: .defaultClient, name: "playerKeyboard")
        content.addUserScript(
            WKUserScript(
                source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let frame = message.frameInfo
        guard let controller, controller.active, let id = controller.controls?.videoID,
            !frame.isMainFrame, frame.securityOrigin.protocol == "https",
            frame.securityOrigin.host == "www.youtube.com",
            frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)) == id,
            let body = message.body as? [String: String], let phase = body["phase"]
        else { return }
        if phase == "cancel" {
            controller.cancel()
        } else if let code = body["key"], let key = PlayerKeyboard.Key(rawValue: code),
            let phase = PlayerKeyboard.Phase(rawValue: phase)
        {
            controller.handle(key, phase)
        }
    }

    private static let source = #"""
        (() => {
            if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
            const relay = window.webkit?.messageHandlers?.playerKeyboard;
            if (!relay) return;
            const keys = new Map(Object.entries({
                Space:'toggle', KeyK:'toggle', Escape:'back', ArrowLeft:'left', ArrowRight:'right',
                ArrowUp:'louder', ArrowDown:'quieter', KeyJ:'rewind', KeyL:'forward'
            }));
            const held = new Set();
            function cancel() {
                if (held.size) relay.postMessage({phase:'cancel'});
                held.clear();
            }
            function handle(event) {
                if (!event.isTrusted) return;
                const key = keys.get(event.code) || (event.key === 'Escape' ? 'back' : null);
                if (!key) return;
                const up = event.type === 'keyup';
                if (document.hidden || event.isComposing || event.metaKey || event.altKey ||
                    event.ctrlKey || event.shiftKey || event.target?.isContentEditable ||
                    event.target?.closest?.('input, textarea, select, [role="textbox"], [role="dialog"], [role="menu"]')) {
                    if (up && held.has(key)) cancel();
                    return;
                }
                event.preventDefault();
                event.stopImmediatePropagation();
                if (up) held.delete(key); else held.add(key);
                relay.postMessage({key, phase:up ? 'up' : event.repeat ? 'repeating' : 'down'});
            }
            window.addEventListener('keydown', handle, true);
            window.addEventListener('keyup', handle, true);
            window.addEventListener('blur', cancel);
            window.addEventListener('pagehide', cancel);
            document.addEventListener('visibilitychange', cancel);
        })();
        """#
}

struct PlayerKeyboardControls: UIViewControllerRepresentable {
    let volume: VideoVolumePan
    var surfaceTapRevision = 0
    var bridge: PlayerKeyboardBridge?
    var videoID: String?
    var ready = true
    let back: () -> Void
    let transport: (PlayerKeyboard.Action) -> Void

    @Environment(\.scenePhase) private var scenePhase

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self, enabled: scenePhase == .active)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.detach()
    }

    final class Controller: UIViewController {
        private(set) var controls: PlayerKeyboardControls?
        private var visible = false
        private var enabled = false
        private var input = PlayerKeyboard()
        private var holdTask: Task<Void, Never>?
        private var pressed = Set<PlayerKeyboard.Key>()
        var active: Bool { visible && enabled && viewIfLoaded?.window?.isKeyWindow == true }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override var canBecomeFirstResponder: Bool { visible && enabled }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            acquireFocus()
        }

        override func viewWillDisappear(_ animated: Bool) {
            releaseFocus()
            super.viewWillDisappear(animated)
        }

        func update(_ new: PlayerKeyboardControls, enabled: Bool) {
            let refresh =
                self.enabled != enabled || controls?.ready != new.ready
                || controls?.surfaceTapRevision != new.surfaceTapRevision
            controls = new
            self.enabled = enabled
            if !enabled {
                if isFirstResponder { resignFirstResponder() }
                cancel()
            } else if refresh && pressed.isEmpty {
                acquireFocus()
            }
        }

        private func acquireFocus() {
            guard visible, enabled else { return }
            controls?.bridge?.controller = self
            if !isFirstResponder { becomeFirstResponder() }
        }

        private func releaseFocus() {
            visible = false
            if controls?.bridge?.controller === self { controls?.bridge?.controller = nil }
            if isFirstResponder { resignFirstResponder() }
            cancel()
        }

        func detach() {
            releaseFocus()
            controls = nil
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { cancel() }
            return resigned
        }

        // Escape is normally claimed by iPadOS focus navigation.
        override var keyCommands: [UIKeyCommand]? {
            guard active else { return nil }
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(goBack))
            escape.wantsPriorityOverSystemBehavior = true
            return [escape]
        }

        @objc private func goBack() {
            guard active else { return }
            enabled = false
            cancel()
            controls?.back()
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = unhandled(presses, phase: .down)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = unhandled(presses, phase: .up)
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            cancel()
            super.pressesCancelled(presses, with: event)
        }

        private func unhandled(_ presses: Set<UIPress>, phase: PlayerKeyboard.Phase) -> Set<UIPress> {
            var rest = presses
            for press in presses {
                guard active, let hardware = press.key, let key = PlayerKeyboard.Key(hardware.keyCode) else { continue }
                guard hardware.modifierFlags.intersection([.command, .alternate, .control, .shift]).isEmpty else {
                    if phase == .up && pressed.contains(key) { cancel() }
                    continue
                }
                rest.remove(press)
                handle(key, phase)
            }
            return rest
        }

        func cancel() {
            pressed.removeAll()
            cancelHold()
        }

        private func cancelHold() {
            holdTask?.cancel()
            holdTask = nil
            if let action = input.cancel() { controls?.transport(action) }
        }

        func handle(_ key: PlayerKeyboard.Key, _ phase: PlayerKeyboard.Phase) {
            guard active, let controls else { return }
            var phase = phase
            if phase == .down && !pressed.insert(key).inserted { phase = .repeating }
            if phase == .up { pressed.remove(key) }
            if phase == .down && (key == .back || key == .toggle) { cancelHold() }
            let action = input.handle(key, phase)
            if input.waitingForHold && holdTask == nil {
                holdTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, self.active, let action = self.input.holdElapsed() else { return }
                    self.controls?.transport(action)
                }
            }
            if key == .right && phase == .up {
                holdTask?.cancel()
                holdTask = nil
            }
            if let action {
                switch action {
                case .back: goBack()
                case .volume(let percent): controls.volume.adjustFromKeyboard(percent: percent)
                default: controls.transport(action)
                }
            }
        }
    }
}

extension PlayerKeyboard.Action {
    // WebKit can have a more recent playhead and playback rate than the native
    // polling bridge. Dispatch commands, never page-supplied keys or scripts.
    @MainActor func sendToEmbed(_ eval: (String, String) -> Void) {
        let command: String
        switch self {
        case .toggle: command = "'toggle'"
        case .seek(let seconds): command = "'seek', \(seconds)"
        case .beginBoost: command = "'boost'"
        case .endBoost: command = "'restore'"
        case .volume, .back: return
        }
        eval("keyboard", "window.__smartTubeKeyboard?.(\(command));")
    }
}
#endif

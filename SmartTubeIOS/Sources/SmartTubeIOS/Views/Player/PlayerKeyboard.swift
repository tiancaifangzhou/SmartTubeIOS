#if os(iOS)
import GameController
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

// A physical press can be delivered by UIKit, GameController and WebKit.
// Only the first route owns the press. An overlapping release cannot end
// a new hold on a different route, or seek a second time.
struct PlayerKeyEvents {
    typealias Key = PlayerKeyboard.Key
    enum Route { case hardware, responder, web, command }
    private var owner: [Key: Route] = [:]
    private var recent: [Key: (Route, Double)] = [:]

    mutating func accept(
        _ key: Key, _ phase: PlayerKeyboard.Phase, from route: Route, at now: Double
    )
        -> PlayerKeyboard.Phase?
    {
        if phase == .up {
            guard owner[key] == route else { return nil }
            owner[key] = nil
            return .up
        }
        if let held = owner[key] {
            return held == route ? .repeating : nil
        }
        guard phase == .down else { return nil }
        if let (previous, time) = recent[key], previous != route, now - time < 0.12 { return nil }
        recent[key] = (route, now)
        owner[key] = route
        return .down
    }

    mutating func cancel(_ route: Route) -> Bool {
        let releaseRight = owner[.right] == route
        owner = owner.filter { $0.value != route }
        return releaseRight
    }
}

#if os(iOS)
/// The mini-player lives in the browsing view. Use normal button shortcuts
/// there so the player never takes first responder away from search or a sheet.
@MainActor @Observable
final class MiniPlayerShortcuts: NSObject {
    private var armed = false
    private var editing = false

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(self, selector: #selector(beginEditing(_:)), name: name, object: nil)
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            center.addObserver(self, selector: #selector(endEditing(_:)), name: name, object: nil)
        }
    }

    @objc private func beginEditing(_ notification: Notification) { editing = true }
    @objc private func endEditing(_ notification: Notification) { editing = false }

    func armAfterRelease() async {
        armed = false
        // A held Escape from the fullscreen controller must not close both views.
        while GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: .escape)?.isPressed == true {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        armed = true
    }

    func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        guard armed, !editing else { return nil }
        return KeyboardShortcut(key, modifiers: [])
    }
}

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
            frame.securityOrigin.protocol == "https",
            let body = message.body as? [String: String], let phase = body["phase"]
        else { return }
        // The wrapper can retain keyboard focus even when the embed is playing.
        // Its isolated script reads the current iframe ID on each key event.
        if frame.isMainFrame {
            guard frame.securityOrigin.host == ShortsEmbedURL.appOrigin.host, body["videoID"] == id else { return }
        } else {
            guard frame.securityOrigin.host == "www.youtube.com",
                frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)) == id
            else { return }
        }
        if phase == "cancel" {
            controller.cancel(.web)
        } else if let code = body["key"], let key = PlayerKeyboard.Key(rawValue: code),
            let phase = PlayerKeyboard.Phase(rawValue: phase)
        {
            controller.handle(key, phase, from: .web)
        }
    }

    private static let source = #"""
        (() => {
            const wrapper = window.top === window;
            if (wrapper) {
                if (location.origin !== '\#(ShortsEmbedURL.appOrigin.absoluteString)') return;
            } else if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;
            const relay = window.webkit?.messageHandlers?.playerKeyboard;
            if (!relay) return;
            const keys = new Map(Object.entries({
                Space:'toggle', KeyK:'toggle', Escape:'back', ArrowLeft:'left', ArrowRight:'right',
                ArrowUp:'louder', ArrowDown:'quieter', KeyJ:'rewind', KeyL:'forward'
            }));
            const fallback = new Map([[' ', 'toggle'], ['k', 'toggle'], ['j', 'rewind'], ['l', 'forward']]);
            const held = new Set();
            function send(message) {
                if (wrapper) {
                    const src = document.getElementById('yt')?.src;
                    if (!src) return false;
                    const url = new URL(src);
                    if (url.origin !== 'https://www.youtube.com' || !url.pathname.startsWith('/embed/')) return false;
                    message.videoID = url.pathname.slice('/embed/'.length);
                    if (!message.videoID) return false;
                }
                relay.postMessage(message);
                return true;
            }
            function cancel() {
                if (held.size) send({phase:'cancel'});
                held.clear();
            }
            function handle(event) {
                if (!event.isTrusted) return;
                const key = keys.get(event.code) || keys.get(event.key) || fallback.get(event.key);
                if (!key) return;
                const up = event.type === 'keyup';
                if (document.hidden || event.isComposing || event.metaKey || event.altKey ||
                    event.ctrlKey || event.shiftKey || event.target?.isContentEditable ||
                    event.target?.closest?.('input, textarea, select, [role="textbox"], [role="dialog"], [role="menu"]')) {
                    if (up && held.has(key)) cancel();
                    return;
                }
                if (!send({key, phase:up ? 'up' : event.repeat ? 'repeating' : 'down'})) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                if (up) held.delete(key); else held.add(key);
            }
            window.addEventListener('keydown', handle, true);
            window.addEventListener('keyup', handle, true);
            window.addEventListener('blur', cancel);
            window.addEventListener('pagehide', cancel);
            document.addEventListener('visibilitychange', cancel);
        })();
        """#
}

struct PlayerKeyboardControls: UIViewRepresentable {
    let volume: VideoVolumePan
    var bridge: PlayerKeyboardBridge?
    var videoID: String?
    let back: () -> Void
    let transport: (PlayerKeyboard.Action) -> Void

    func makeUIView(context: Context) -> Controller { Controller() }

    func updateUIView(_ view: Controller, context: Context) {
        view.controls = self
        view.connectIfNeeded()
    }

    static func dismantleUIView(_ view: Controller, coordinator: ()) {
        view.detach()
        view.controls = nil
    }

    /// Bind when actually attached to the player window. A separately presented
    /// UIHostingController need not inherit SwiftUI's scenePhase or focus.
    final class Controller: UIView {
        var controls: PlayerKeyboardControls?
        private weak var host: LandscapeAwareHostingController?
        private var input = PlayerKeyboard()
        private var events = PlayerKeyEvents()
        private var holdTask: Task<Void, Never>?
        private var observing = false
        private var leaving = false
        private var buttons: [GCControllerButtonInput] = []
        private static weak var hardwareOwner: Controller?

        var active: Bool {
            guard !leaving, let window, window.isKeyWindow,
                window.windowScene?.activationState == .foregroundActive,
                host?.presentedViewController == nil, host?.isBeingDismissed != true
            else { return false }
            return controls != nil
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
        override var canBecomeFirstResponder: Bool { active }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { connectIfNeeded() }
        }

        func connectIfNeeded() {
            guard let window, let controls else { return }
            if observing {
                if Self.hardwareOwner == nil && GCKeyboard.coalesced != nil { connect() }
                return
            }
            observing = true
            accessibilityElementsHidden = true
            controls.bridge?.controller = self
            var responder = next
            while let current = responder {
                if let parent = current as? LandscapeAwareHostingController {
                    host = parent
                    parent.playerKeys = self
                    break
                }
                responder = current.next
            }
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(connect), name: UIWindow.didBecomeKeyNotification, object: window)
            center.addObserver(
                self, selector: #selector(disconnect), name: UIWindow.didResignKeyNotification, object: window)
            center.addObserver(
                self, selector: #selector(connect), name: UIScene.didActivateNotification, object: window.windowScene)
            center.addObserver(
                self, selector: #selector(disconnect), name: UIScene.willDeactivateNotification,
                object: window.windowScene)
            center.addObserver(self, selector: #selector(connect), name: .GCKeyboardDidConnect, object: nil)
            center.addObserver(self, selector: #selector(disconnect), name: .GCKeyboardDidDisconnect, object: nil)
            connect()
        }

        // Only subscribe to player keys. No text, system shortcuts or arbitrary
        // keyboard input is forwarded to the page.
        private static let bindings: [(GCKeyCode, PlayerKeyboard.Key)] = [
            (.spacebar, .toggle), (.keyK, .toggle), (.escape, .back),
            (.leftArrow, .left), (.rightArrow, .right), (.upArrow, .louder),
            (.downArrow, .quieter), (.keyJ, .rewind), (.keyL, .forward),
        ]

        @objc func connect() {
            guard active else { return }
            if !isFirstResponder { becomeFirstResponder() }
            guard let keyboard = GCKeyboard.coalesced?.keyboardInput, Self.hardwareOwner !== self else { return }
            Self.hardwareOwner?.disconnect()
            for (code, key) in Self.bindings {
                guard let button = keyboard.button(forKeyCode: code) else { continue }
                buttons.append(button)
                button.pressedChangedHandler = { @Sendable [weak self] _, _, down in
                    Task { @MainActor in
                        guard let self, Self.hardwareOwner === self, self.active else { return }
                        if down && self.hasModifier { return }
                        self.handle(key, down ? .down : .up, from: .hardware)
                    }
                }
            }
            if !buttons.isEmpty { Self.hardwareOwner = self }
        }

        private var hasModifier: Bool {
            guard let keyboard = GCKeyboard.coalesced?.keyboardInput else { return false }
            let modifiers: [GCKeyCode] = [
                .leftGUI, .rightGUI, .leftControl, .rightControl,
                .leftAlt, .rightAlt, .leftShift, .rightShift,
            ]
            return modifiers.contains { keyboard.button(forKeyCode: $0)?.isPressed == true }
        }

        @objc private func disconnect() {
            if Self.hardwareOwner === self {
                for button in buttons { button.pressedChangedHandler = nil }
                Self.hardwareOwner = nil
            }
            buttons.removeAll()
            events = PlayerKeyEvents()
            cancelHold()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            observing = false
            if controls?.bridge?.controller === self { controls?.bridge?.controller = nil }
            if host?.playerKeys === self { host?.playerKeys = nil }
            host = nil
            if isFirstResponder { resignFirstResponder() }
            disconnect()
        }

        // The fullscreen host installs these even if the web view has focus.
        // Right uses actual down/up events to distinguish tapping from holding.
        static let shortcuts: [String: PlayerKeyboard.Key] = [
            UIKeyCommand.inputEscape: .back, " ": .toggle, "k": .toggle,
            UIKeyCommand.inputLeftArrow: .left, UIKeyCommand.inputUpArrow: .louder,
            UIKeyCommand.inputDownArrow: .quieter, "j": .rewind, "l": .forward,
        ]

        func shortcut(_ command: UIKeyCommand) {
            guard let input = command.input, let key = Self.shortcuts[input] else { return }
            handle(key, .down, from: .command)
            handle(key, .up, from: .command)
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
            cancel(.responder)
            super.pressesCancelled(presses, with: event)
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { cancel(.responder) }
            return resigned
        }

        private func unhandled(_ presses: Set<UIPress>, phase: PlayerKeyboard.Phase) -> Set<UIPress> {
            var rest = presses
            for press in presses {
                guard active, let hardware = press.key, let key = PlayerKeyboard.Key(hardware.keyCode) else { continue }
                guard hardware.modifierFlags.intersection([.command, .alternate, .control, .shift]).isEmpty else {
                    if phase == .up { cancel(.responder) }
                    continue
                }
                rest.remove(press)
                handle(key, phase, from: .responder)
            }
            return rest
        }

        func cancel(_ route: PlayerKeyEvents.Route) {
            if events.cancel(route) { cancelHold() }
        }

        private func cancelHold() {
            holdTask?.cancel()
            holdTask = nil
            if let action = input.cancel() { controls?.transport(action) }
        }

        func handle(_ key: PlayerKeyboard.Key, _ phase: PlayerKeyboard.Phase, from route: PlayerKeyEvents.Route) {
            guard active, let controls,
                let phase = events.accept(key, phase, from: route, at: ProcessInfo.processInfo.systemUptime)
            else { return }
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
                case .back:
                    leaving = true
                    disconnect()
                    controls.back()
                case .volume(let percent): controls.volume.adjustFromKeyboard(percent: percent)
                default: controls.transport(action)
                }
            }
        }
    }
}

#endif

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

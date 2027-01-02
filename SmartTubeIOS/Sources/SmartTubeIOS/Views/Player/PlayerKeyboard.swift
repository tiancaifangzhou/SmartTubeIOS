#if os(iOS)
import SwiftUI
#endif

// Interpret key events independently of focus or the playback backend.
struct PlayerKeyboard {
    enum Key { case toggle, back, left, right, louder, quieter, rewind, forward }
    enum Phase { case down, repeating, up }
    enum Action: Equatable {
        case toggle, back, seek(Int), volume(Int), beginBoost, endBoost
    }

    static func adjustedVolume(_ volume: Float, percent: Int) -> Float {
        min(1, max(0, volume + Float(percent) / 100))
    }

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
                if right == .pending { return .seek(5) }
                if right == .boosting { return .endBoost }
            }
            return nil
        }
        guard phase != .up else { return nil }
        switch key {
        case .toggle: return phase == .down ? .toggle : nil
        case .back: return phase == .down ? .back : nil
        case .left: return .seek(-5)
        case .louder: return .volume(5)
        case .quieter: return .volume(-5)
        case .rewind: return .seek(-10)
        case .forward: return .seek(10)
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
    init?(_ key: KeyEquivalent) {
        switch key {
        case .space, "k", "K": self = .toggle
        case .escape: self = .back
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .louder
        case .downArrow: self = .quieter
        case "j", "J": self = .rewind
        case "l", "L": self = .forward
        default: return nil
        }
    }
}

/// Only the visible player owns keyboard focus. Removing this view on a video
/// change also ends a hold on the old player before the new one accepts input.
struct PlayerKeyboardControls: View {
    let volume: VideoVolumePan
    var surfaceTapRevision = 0
    let back: () -> Void
    let transport: (PlayerKeyboard.Action) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var input = PlayerKeyboard()
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable(true, interactions: .edit)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(phases: [.down, .repeat, .up], action: handle)
            .onAppear { focused = scenePhase == .active }
            // A tap can move hardware-key focus into the embedded web view.
            .onChange(of: surfaceTapRevision) { _, _ in
                if scenePhase == .active { focused = true }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cancel() }
                focused = phase == .active
            }
            .onChange(of: focused) { _, value in
                if !value { cancel() }
            }
            .onDisappear { cancel() }
    }

    private func cancel() {
        holdTask?.cancel()
        holdTask = nil
        if let action = input.cancel() { transport(action) }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard scenePhase == .active, let key = PlayerKeyboard.Key(press.key) else { return .ignored }
        guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else {
            if key == .right && press.phase == .up { cancel() }
            return .ignored
        }
        let phase: PlayerKeyboard.Phase = press.phase == .up ? .up : (press.phase == .repeat ? .repeating : .down)
        if key == .back || key == .toggle { cancel() }
        let action = input.handle(key, phase)
        if input.waitingForHold && holdTask == nil {
            holdTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard !Task.isCancelled, focused, let action = input.holdElapsed() else { return }
                transport(action)
            }
        }
        if key == .right && phase == .up {
            holdTask?.cancel()
            holdTask = nil
        }
        if let action {
            switch action {
            case .back: back()
            case .volume(let percent): volume.adjustFromKeyboard(percent: percent)
            default: transport(action)
            }
        }
        return .handled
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

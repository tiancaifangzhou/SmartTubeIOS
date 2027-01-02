import Testing

@testable import SmartTubeIOS

#if os(iOS)
import SwiftUI
import UIKit
#endif

@Suite("Player keyboard")
struct PlayerKeyboardTests {
    #if os(iOS)
    @MainActor @Test func miniPlayerShortcutsYieldToTextEditing() async {
        let keys = MiniPlayerShortcuts()
        #expect(keys.shortcut(.escape) == nil)
        await keys.armAfterRelease()
        #expect(keys.shortcut(.escape)?.key == .escape)
        #expect(keys.shortcut(.space)?.key == .space)
        #expect(keys.shortcut(.space)?.modifiers.isEmpty == true)
        for (begin, end) in [
            (UITextField.textDidBeginEditingNotification, UITextField.textDidEndEditingNotification),
            (UITextView.textDidBeginEditingNotification, UITextView.textDidEndEditingNotification),
        ] {
            NotificationCenter.default.post(name: begin, object: nil)
            #expect(keys.shortcut(.space) == nil)
            #expect(keys.shortcut(.escape) == nil)
            NotificationCenter.default.post(name: end, object: nil)
            #expect(keys.shortcut(.space) != nil)
            #expect(keys.shortcut(.escape) != nil)
        }
    }
    #endif

    @Test func rightTapSeeksOnceOnRelease() {
        var input = PlayerKeyboard()
        #expect(input.handle(.right, .down) == nil)
        #expect(input.waitingForHold)
        #expect(input.handle(.right, .repeating) == nil)
        #expect(input.handle(.right, .up) == .seek(10))
        #expect(input.holdElapsed() == nil)
        #expect(input.handle(.right, .up) == nil)
    }

    @Test func longPressNeverSeeks() {
        var input = PlayerKeyboard()
        #expect(input.handle(.right, .down) == nil)
        #expect(input.holdElapsed() == .beginBoost)
        #expect(input.handle(.right, .repeating) == nil)
        #expect(input.handle(.right, .down) == nil)
        #expect(input.holdElapsed() == nil)
        #expect(input.handle(.right, .up) == .endBoost)
        #expect(input.cancel() == nil)
    }

    @Test func focusChangeOrInterruptionCancelsPendingAndActiveHolds() {
        var input = PlayerKeyboard()
        _ = input.handle(.right, .down)
        #expect(input.cancel() == nil)
        #expect(input.holdElapsed() == nil)
        #expect(input.handle(.right, .up) == nil)
        _ = input.handle(.right, .down)
        #expect(input.holdElapsed() == .beginBoost)
        #expect(input.cancel() == .endBoost)
        #expect(input.cancel() == nil)
        #expect(input.handle(.right, .up) == nil)
    }

    @Test func escapeAndPlaybackNeverAutoRepeat() {
        var input = PlayerKeyboard()
        #expect(input.handle(.back, .down) == .back)
        #expect(input.handle(.toggle, .down) == .toggle)
        for key in [PlayerKeyboard.Key.toggle, .back] {
            #expect(input.handle(key, .repeating) == nil)
            #expect(input.handle(key, .up) == nil)
        }
    }

    @Test func volumeStepsClampToSystemRange() {
        #expect(PlayerKeyboard.adjustedVolume(0.50, percent: 5) == 0.55)
        #expect(PlayerKeyboard.adjustedVolume(0.50, percent: -5) == 0.45)
        #expect(PlayerKeyboard.adjustedVolume(0.99, percent: 5) == 1)
        #expect(PlayerKeyboard.adjustedVolume(0.01, percent: -5) == 0)
    }

    @Test func seekAndVolumeCanRepeat() {
        var input = PlayerKeyboard()
        for phase in [PlayerKeyboard.Phase.down, .repeating] {
            #expect(input.handle(.left, phase) == .seek(-10))
            #expect(input.handle(.rewind, phase) == .seek(-10))
            #expect(input.handle(.forward, phase) == .seek(10))
            #expect(input.handle(.louder, phase) == .volume(5))
            #expect(input.handle(.quieter, phase) == .volume(-5))
        }
        #expect(input.handle(.louder, .up) == nil)
        #expect(input.handle(.left, .up) == nil)
    }

    @Test func aSingleKeyDeliveredThroughMultipleRoutesOnlyRunsOnce() {
        for key in [PlayerKeyboard.Key.toggle, .back, .left, .louder, .right] {
            var events = PlayerKeyEvents()
            #expect(events.accept(key, .down, from: .hardware, at: 1) == .down)
            #expect(events.accept(key, .down, from: .web, at: 1.01) == nil)
            #expect(events.accept(key, .up, from: .web, at: 1.02) == nil)
            #expect(events.accept(key, .down, from: .command, at: 1.03) == nil)
            #expect(events.accept(key, .up, from: .hardware, at: 1.04) == .up)
            #expect(events.accept(key, .down, from: .responder, at: 1.05) == nil)
            #expect(events.accept(key, .down, from: .hardware, at: 1.06) == .down)
        }
    }

    @Test func webBlurCannotCancelAnExternalKeyboardHold() {
        var events = PlayerKeyEvents()
        #expect(events.accept(.right, .down, from: .hardware, at: 1) == .down)
        #expect(events.cancel(.web) == false)
        #expect(events.accept(.right, .up, from: .hardware, at: 2) == .up)
        #expect(events.accept(.right, .down, from: .web, at: 3) == .down)
        #expect(events.cancel(.web) == true)
        #expect(events.accept(.right, .up, from: .web, at: 3.1) == nil)
    }

    @MainActor @Test func hardwareAndWebKeysProduceOneCommandBeforeAndAfterFocusMoves() {
        var input = PlayerKeyboard()
        var events = PlayerKeyEvents()
        var scripts: [String] = []
        func deliver(
            _ key: PlayerKeyboard.Key, _ phase: PlayerKeyboard.Phase, _ route: PlayerKeyEvents.Route, _ time: Double
        ) {
            guard let phase = events.accept(key, phase, from: route, at: time),
                let action = input.handle(key, phase)
            else { return }
            action.sendToEmbed { _, script in scripts.append(script) }
        }

        deliver(.toggle, .down, .hardware, 1)
        deliver(.toggle, .down, .command, 1.01)
        deliver(.toggle, .up, .command, 1.02)
        deliver(.toggle, .up, .hardware, 1.05)
        deliver(.left, .down, .web, 2)
        deliver(.left, .down, .hardware, 2.01)
        deliver(.left, .up, .hardware, 2.02)
        deliver(.left, .up, .web, 2.03)
        deliver(.right, .down, .hardware, 3)
        deliver(.right, .up, .hardware, 3.05)
        deliver(.toggle, .down, .web, 4)
        deliver(.toggle, .up, .web, 4.02)
        #expect(
            scripts == [
                "window.__smartTubeKeyboard?.('toggle');",
                "window.__smartTubeKeyboard?.('seek', -10);",
                "window.__smartTubeKeyboard?.('seek', 10);",
                "window.__smartTubeKeyboard?.('toggle');",
            ])
    }
}

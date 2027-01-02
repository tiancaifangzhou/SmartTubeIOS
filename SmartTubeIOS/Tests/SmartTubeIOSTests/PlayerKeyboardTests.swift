import Testing

@testable import SmartTubeIOS

@Suite("Player keyboard")
struct PlayerKeyboardTests {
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
}

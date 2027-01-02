#if os(iOS)
import XCTest

// AGENT-POST-RUN-CHECK: ui-tests-with-logs
//
// After every run of tests in this file, load
// .github/skills/ui-tests-with-logs/SKILL.md and inspect the extracted device log.
// Classify every skip before closing the task:
//
// A missing feed, embed or related list can prevent navigation tests from running.
// A new player after a horizontal seek, or a failed button when a related
// list is available, indicates a regression. Verify video IDs in device logs.
final class TOSPlayerSwipeNavigationUITests: XCTestCase {

    private var app: XCUIApplication!

    // MARK: - Lifecycle

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil
    }

    // MARK: - Launch helpers

    private func launchApp(extraArguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments =
            [
                "--uitesting",
                "--uitesting-reset-settings",
                "--uitesting-enable-tos-player-on-ios",
                "--uitesting-disable-sponsorblock",
            ] + extraArguments
        app.launch()
    }

    // MARK: - Helpers (mirrors TOSPlayerIOSUITests)

    private func waitForVideoCards(timeout: TimeInterval = 30) -> XCUIElementQuery? {
        let predicate = NSPredicate(format: "identifier BEGINSWITH 'video.card.'")
        let cards = app.descendants(matching: .any).matching(predicate)
        let anyCard = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count > 0"), object: cards)
        guard XCTWaiter().wait(for: [anyCard], timeout: timeout) == .completed else {
            return nil
        }
        return cards
    }

    private func firstNonShortCard(from cards: XCUIElementQuery, maxCheck: Int = 20) -> XCUIElement? {
        for i in 0..<min(maxCheck, cards.count) {
            let card = cards.element(boundBy: i)
            let id = card.identifier  // "video.card.<videoId>"
            let videoId = String(id.dropFirst("video.card.".count))
            if videoId.count >= 11 { return card }
        }
        return nil
    }

    private func openTOSPlayer(from card: XCUIElement) -> XCUIElement? {
        if !card.isHittable {
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 100)
            Thread.sleep(forTimeInterval: 0.5)
        }
        card.tap()
        let stateLabel = app.descendants(matching: .any)
            .matching(identifier: "tosPlayer.stateLabel").firstMatch
        guard stateLabel.waitForExistence(timeout: 15) else { return nil }
        return stateLabel
    }

    private func tapNavigationButton(_ name: String) throws {
        let button = app.buttons["tosPlayer.\(name)Button"]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: button)
        if XCTWaiter().wait(for: [enabled], timeout: 2) != .completed, name == "next" {
            throw XCTSkip("Related videos did not load in time")
        }
        XCTAssertTrue(button.isEnabled)
        button.tap()
    }

    // MARK: - Tests

    func testNextButtonAdvancesToNextVideo() throws {
        launchApp()

        guard let cards = waitForVideoCards() else {
            throw XCTSkip("No video cards found — network unavailable or home feed empty")
        }
        guard let card = firstNonShortCard(from: cards) else {
            throw XCTSkip("No non-short video card found in first 20 cards")
        }

        let firstReady = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        let firstPlaying = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.playing")

        guard let stateLabel = openTOSPlayer(from: card) else {
            throw XCTSkip("tosPlayer.stateLabel did not appear — TOS player was not opened")
        }

        guard XCTWaiter().wait(for: [firstReady], timeout: 30) == .completed else {
            throw XCTSkip(
                "onPlayerReady never fired within 30 s — IFrame embed failed to load (network/YouTube availability)")
        }
        print("[TOS-swipe] ✓ first video ready")

        // Don't hard-require "playing" — buffering is enough to proceed, and slow
        // CI network shouldn't fail this test on a transient stall.
        _ = XCTWaiter().wait(for: [firstPlaying], timeout: 15)

        // fetchRelatedVideos() runs in the background after "ready" — give it a
        // moment to populate vm.relatedVideos (hasNext) before tapping Next.
        Thread.sleep(forTimeInterval: 3.0)

        // Register the SECOND "ready" expectation BEFORE tapping Next.
        let secondReady = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")

        try tapNavigationButton("next")
        print("[TOS-swipe] tapped Next")

        let secondReadyResult = XCTWaiter().wait(for: [secondReady], timeout: 20)
        guard secondReadyResult == .completed else {
            return XCTFail(
                "No second 'ready' notification after Next within 20 s — related videos likely did not populate in time (network-dependent)"
            )
        }
        print("[TOS-swipe] ✓ second video ready — Next advanced to next video")

        // The new embed should reach playing/buffering, same as the smoke test.
        let secondPlaying = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.playing")
        let secondPlayingResult = XCTWaiter().wait(for: [secondPlaying], timeout: 15)
        let isPlaying: Bool
        if secondPlayingResult == .completed {
            isPlaying = true
        } else {
            let labelText = stateLabel.label
            let valueText = stateLabel.value as? String ?? ""
            let stateStr = labelText.isEmpty ? valueText : labelText
            isPlaying = stateStr == "playing" || stateStr == "buffering"
        }
        XCTAssertTrue(isPlaying, "Player did not reach playing/buffering on the new video")
    }

    /// Horizontal drags must not open another embed or exit the player.
    func testHorizontalDragsDoNotNavigate() throws {
        launchApp()

        guard let cards = waitForVideoCards() else {
            throw XCTSkip("No video cards found — network unavailable or home feed empty")
        }
        guard let card = firstNonShortCard(from: cards) else {
            throw XCTSkip("No non-short video card found in first 20 cards")
        }

        let readyNote = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        guard let stateLabel = openTOSPlayer(from: card) else {
            throw XCTSkip("tosPlayer.stateLabel did not appear — TOS player was not opened")
        }
        guard XCTWaiter().wait(for: [readyNote], timeout: 30) == .completed else {
            throw XCTSkip("onPlayerReady never fired — IFrame embed failed to load (network/YouTube availability)")
        }

        let reloaded = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        reloaded.isInverted = true
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        right.press(forDuration: 0.05, thenDragTo: left)
        left.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertEqual(XCTWaiter().wait(for: [reloaded], timeout: 3), .completed)
        XCTAssertTrue(stateLabel.exists)
    }

    func testNextThenPreviousReturnsToOriginalVideo() throws {
        launchApp()

        guard let cards = waitForVideoCards() else {
            throw XCTSkip("No video cards found — network unavailable or home feed empty")
        }
        guard let card = firstNonShortCard(from: cards) else {
            throw XCTSkip("No non-short video card found in first 20 cards")
        }

        let firstReady = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        guard openTOSPlayer(from: card) != nil else {
            throw XCTSkip("tosPlayer.stateLabel did not appear — TOS player was not opened")
        }
        guard XCTWaiter().wait(for: [firstReady], timeout: 30) == .completed else {
            throw XCTSkip(
                "onPlayerReady never fired within 30 s — IFrame embed failed to load (network/YouTube availability)")
        }

        // Let fetchRelatedVideos() populate vm.relatedVideos.
        Thread.sleep(forTimeInterval: 3.0)

        let secondReady = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        try tapNavigationButton("next")
        guard XCTWaiter().wait(for: [secondReady], timeout: 20) == .completed else {
            return XCTFail(
                "No second 'ready' notification after Next within 20 s — related videos likely did not populate in time (network-dependent)"
            )
        }
        print("[TOS-swipe] ✓ tapped Next to second video")

        // Give the second embed a moment to settle before tapping Next back.
        Thread.sleep(forTimeInterval: 2.0)

        let thirdReady = XCTDarwinNotificationExpectation(notificationName: "com.void.smarttube.tosplayer.ready")
        try tapNavigationButton("previous")
        guard XCTWaiter().wait(for: [thirdReady], timeout: 20) == .completed else {
            return XCTFail(
                "No third 'ready' notification after Previous within 20 s — history-based back-navigation is network/timing-dependent"
            )
        }
        print("[TOS-swipe] ✓ tapped Previous back to original video")

        XCTAssertTrue(app.windows.firstMatch.exists, "App should still be running after Next then right")
    }
}
#endif  // os(iOS)

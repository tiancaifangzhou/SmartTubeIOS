#if os(iOS)
import XCTest
import UIKit
import WebKit
import Testing
import SmartTubeIOSCore
@testable import SmartTubeIOS

@MainActor
final class TOSPlayerStateStoreTests: XCTestCase {
    func testStop_SetsVMToNilAndPresentationHidden() {
        let store = TOSPlayerStateStore()
        let video = Video(id: "testVideoId", title: "Test", channelTitle: "Test Channel")
        let api = InnerTubeAPI()

        store.play(video: video, api: api)
        XCTAssertNotNil(store.vm)

        store.stop()
        XCTAssertNil(store.vm)
        XCTAssertEqual(store.presentation, .hidden)
        XCTAssertNil(store.currentVideo)
    }

    func testStop_IsIdempotent() {
        let store = TOSPlayerStateStore()
        let video = Video(id: "testVideoId", title: "Test", channelTitle: "Test Channel")
        let api = InnerTubeAPI()

        store.play(video: video, api: api)
        store.stop()
        store.stop()  // must not crash when vm is already nil
        XCTAssertNil(store.vm)
    }
}

@MainActor
@Suite("TOS player replacement")
struct TOSPlayerReplacementTests {
    @Test func swappingAndStoppingRetiresOldSessionsButExpandingDoesNot() throws {
        let store = TOSPlayerStateStore()
        let api = InnerTubeAPI()
        let first = Video(id: "first", title: "A", channelTitle: "Channel")
        let second = Video(id: "second", title: "B", channelTitle: "Channel")
        store.play(video: first, api: api)
        let old = try #require(store.vm)
        let lateNext = old.onPlayNext
        store.minimize()
        store.play(video: first, api: api)
        #expect(store.vm === old)
        #expect(!old.isRetired)
        store.minimize()
        store.play(video: second, api: api)
        let current = try #require(store.vm)
        #expect(old.isRetired)
        #expect(old.onPlayNext == nil)
        #expect(old.onPlayPrevious == nil)
        lateNext?(first)
        #expect(store.vm === current)
        #expect(store.currentVideo?.id == "second")
        #expect(!current.isRetired)
        store.stop()
        #expect(current.isRetired)
        #expect(store.vm == nil)
    }

    @Test func onlyCurrentPresentationCanMoveTheWebViewOrChangeTouches() throws {
        let store = TOSPlayerStateStore()
        defer { store.stop() }
        let video = Video(id: "a", title: "A", channelTitle: "Channel")
        store.play(video: video, api: InnerTubeAPI())
        let player = try #require(store.vm)
        let web = player.webView
        let full = UIView()
        let mini = UIView()
        store.attachPlayer(web, to: full, for: .fullScreen)
        store.minimize()
        store.attachPlayer(web, to: mini, for: .miniPlayer)
        store.attachPlayer(web, to: full, for: .fullScreen)
        #expect(web.superview === mini)
        #expect(!web.isUserInteractionEnabled)

        store.expand()
        store.attachPlayer(web, to: full, for: .fullScreen)
        store.attachPlayer(web, to: mini, for: .miniPlayer)
        #expect(web.superview === full)
        #expect(web.isUserInteractionEnabled)
        #expect(store.vm === player)
    }

    @Test func shareUsesOnlyTheActiveFullscreenVideo() {
        let store = TOSPlayerStateStore()
        let api = InnerTubeAPI()
        let first = Video(id: "first", title: "A", channelTitle: "Channel")
        let second = Video(id: "bazx80pJEak", title: "B", channelTitle: "Channel")
        store.play(video: first, api: api)
        #expect(store.shareURL(for: first.id) == first.shareURL)
        store.play(video: second, api: api)
        #expect(store.shareURL(for: first.id) == nil)
        #expect(store.shareURL(for: second.id)?.absoluteString == "https://www.youtube.com/watch?v=bazx80pJEak")
        store.minimize()
        #expect(store.shareURL(for: second.id) == nil)
        store.expand()
        #expect(store.shareURL(for: second.id) == second.shareURL)
        store.stop()
        #expect(store.shareURL(for: second.id) == nil)
    }

    @Test func startupTimeoutRetriesOnceAndStillAllowsManualRecovery() throws {
        let store = TOSPlayerStateStore()
        defer { store.stop() }
        let video = Video(id: "a", title: "A", channelTitle: "Channel")
        store.play(video: video, api: InnerTubeAPI(), incognito: true)
        let first = try #require(store.vm)
        #expect(store.retryPlayback(first, automatic: true))
        let retry = try #require(store.vm)
        #expect(first.isRetired)
        #expect(retry.isIncognito)
        #expect(!store.retryPlayback(first, automatic: true))
        #expect(!store.retryPlayback(retry, automatic: true))
        store.minimize()
        store.expand()
        #expect(!store.retryPlayback(retry, automatic: true))
        #expect(store.vm === retry)
        #expect(store.retryPlayback(retry))
        let manual = try #require(store.vm)
        #expect(!store.retryPlayback(manual, automatic: true))
        #expect(store.history.isEmpty)

        store.play(video: Video(id: "b", title: "B", channelTitle: "Channel"), api: InnerTubeAPI())
        let next = try #require(store.vm)
        #expect(!store.retryPlayback(manual, automatic: true))
        #expect(store.retryPlayback(next, automatic: true))
        #expect(store.currentVideo?.id == "b")
        #expect(store.history.map(\.id) == ["a"])
    }

    @Test func startupTimeoutCannotInterruptPlaybackOrRestartAnInactivePlayer() throws {
        let store = TOSPlayerStateStore()
        store.play(video: Video(id: "a", title: "A", channelTitle: "Channel"), api: InnerTubeAPI())
        let player = try #require(store.vm)
        store.minimize()
        #expect(!store.retryPlayback(player, automatic: true))
        store.expand()
        player.hasVideoFrame = true
        #expect(!store.retryPlayback(player, automatic: true))
        #expect(!store.retryPlayback(player))
        #expect(store.vm === player)
        store.stop()
        #expect(!store.retryPlayback(player, automatic: true))
        #expect(store.vm == nil)
    }

    @Test func retryReplacesOnlyTheFailedSessionAndIgnoresLateUpdates() throws {
        let store = TOSPlayerStateStore()
        defer { store.stop() }
        let video = Video(id: "a", title: "A", channelTitle: "Channel")
        store.play(video: video, api: InnerTubeAPI(), incognito: true)
        let old = try #require(store.vm)
        let full = UIView()
        store.attachPlayer(old.webView, to: full, for: .fullScreen)
        store.retryPlayback(old)
        let current = try #require(store.vm)
        #expect(current !== old)
        #expect(current.isIncognito)
        #expect(old.isRetired)
        #expect(store.history.isEmpty)
        store.attachPlayer(current.webView, to: full, for: .fullScreen)
        store.attachPlayer(old.webView, to: full, for: .fullScreen)
        store.retryPlayback(old)
        #expect(store.vm === current)
        #expect(old.webView.superview == nil)
        #expect(current.webView.superview === full)
        store.minimize()
        store.retryPlayback(current)
        #expect(store.presentation == .miniPlayer)
        #expect(store.vm === current)
    }
}
#endif

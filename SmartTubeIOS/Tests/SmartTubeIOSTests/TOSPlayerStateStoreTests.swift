#if os(iOS)
import XCTest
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
}
#endif

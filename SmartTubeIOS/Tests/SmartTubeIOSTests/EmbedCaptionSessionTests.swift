#if os(iOS)
import Testing
import SmartTubeIOSCore
@testable import SmartTubeIOS

@MainActor
@Suite("Embed caption handoff")
struct EmbedCaptionSessionTests {
    @Test func keepsSourceUntilFirstTranslatedCueAtResumePosition() {
        let session = EmbedCaptionSession()
        let parser = WebVTTParser()
        session.translationState = .live
        session.installOriginal(
            parser.parseVTT("WEBVTT\n\n00:43:07.000 --> 00:43:10.000\nSource"),
            code: "en", time: 2588)
        session.translatedCaptions.captionCues = parser.parseVTT(
            "WEBVTT\n\n00:00:00.000 --> 00:00:02.000\n片头\n\n00:43:09.000 --> 00:43:12.000\n译文")
        #expect(!session.updatePlayhead(2588))
        #expect(session.liveText == "Source")
        #expect(session.translationState == .live)
        #expect(session.updatePlayhead(2589))
        #expect(session.translatedCaptions.currentCaptionCue?.text == "译文")
        #expect(session.translationState == .overlay)
        #expect(!session.updatePlayhead(2590))
        #expect(!session.updatePlayhead(2592))
        #expect(session.translatedCaptions.currentCaptionCue == nil)
    }

    @Test func briefSourceFlashDoesNotDisableBackup() {
        let session = EmbedCaptionSession()
        session.translationState = .live
        session.receiveLine("Brief", source: "en", time: 2588)
        let cues = WebVTTParser().parseVTT("WEBVTT\n\n00:43:07.000 --> 00:43:10.000\nBackup")
        session.installOriginal(cues, code: "en", time: 2588)
        #expect(session.liveText == "Brief")
        session.receiveLine("", source: "en", time: 2589)
        #expect(session.liveText == "Backup")
        #expect(!session.updatePlayhead(2590))
        #expect(session.liveText.isEmpty)
    }

    @Test func offDiscardsPendingTranslation() {
        let session = EmbedCaptionSession()
        session.translationState = .loading
        session.translatedCaptions.captionCues = WebVTTParser().parseVTT(
            "WEBVTT\n\n00:43:09.000 --> 00:43:12.000\n译文")
        #expect(!session.updatePlayhead(2588))
        session.reset()
        #expect(!session.updatePlayhead(2590))
        #expect(session.translationState == .off)
        #expect(session.translatedCaptions.currentCaptionCue == nil)
    }
}
#endif

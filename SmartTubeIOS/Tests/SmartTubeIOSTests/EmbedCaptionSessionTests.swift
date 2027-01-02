#if os(iOS)
import Testing
import SmartTubeIOSCore
@testable import SmartTubeIOS

@MainActor
@Suite("Embed caption handoff")
struct EmbedCaptionSessionTests {
    @Test func captionsMatchTheOriginalAndScaleWithThePlayer() {
        let session = EmbedCaptionSession()
        session.choose(.automatic)
        session.measureCaptions(size: 32, width: 1024, height: 768, top: 624)
        #expect(session.captionSize(in: .init(width: 1024, height: 768)) == 32)
        #expect(session.originalTop == 0.8125)
        #expect(session.captionSize(in: .init(width: 768, height: 1024)) == 24)
        session.choose(.device)
        #expect(session.captionSize(in: .init(width: 1024, height: 768)) == 32)
        session.measureCaptions(size: 0, width: 0, height: 0, top: nil)
        #expect(session.captionSize(in: .init(width: 512, height: 384)) == 16)
        session.reset()
        #expect(session.originalTop == nil)
        #expect(session.captionSize(in: .init(width: 1000, height: 750)) == 30)
    }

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

    @Test func deviceOnlyAppliesToTheSelectedVideo() {
        let session = EmbedCaptionSession()
        session.choose(.device)
        session.liveOutput = "旧译文"
        let request = session.translationRequest
        #expect(session.usesDeviceTranslation)
        session.reset()
        session.choose(.automatic)
        session.translationState = .live
        session.receiveLine("Next video", source: "en", time: 1)
        #expect(session.translationRequest != request)
        #expect(session.automatic)
        #expect(!session.usesDeviceTranslation)
        #expect(session.liveOutput.isEmpty)
    }

    @Test func switchingBetweenCloudAndDeviceDiscardsOldCues() {
        let session = EmbedCaptionSession()
        session.choose(.device)
        session.liveOutput = "本机"
        session.choose(.language("zh-Hans"))
        session.translationState = .live
        session.receiveLine("English", source: "en", time: 1)
        #expect(session.liveOutput.isEmpty)
        #expect(session.cloudChinese)
        #expect(!session.usesDeviceTranslation)
        session.translatedCaptions.captionCues = WebVTTParser().parseVTT(
            "WEBVTT\n\n00:00:03.000 --> 00:00:05.000\n云端")
        #expect(session.updatePlayhead(3))
        #expect(session.cloudChinese)
        session.choose(.device)
        #expect(!session.cloudChinese)
        #expect(session.usesDeviceTranslation)
        #expect(session.translatedCaptions.captionCues.isEmpty)
        #expect(!session.updatePlayhead(4))
    }

    @Test func noImplicitDeviceTranslationWhenSourceOnly() {
        let session = EmbedCaptionSession()
        for choice in [
            EmbedCaptionSession.Choice.automatic, .language("zh-Hans"), .language("zh-Hant"), .original, .off,
        ] {
            session.choose(.device)
            session.liveOutput = "本机"
            session.choose(choice)
            if choice != .off { session.translationState = .live }
            #expect(session.choice == choice)
            #expect(!session.usesDeviceTranslation)
            #expect(session.liveOutput.isEmpty)
        }
    }

    @Test func automaticFallbackRequiresFailedCloudAndNonChineseInput() {
        guard #available(iOS 18, *) else { return }
        let session = EmbedCaptionSession()
        session.choose(.automatic)
        session.translationState = .live
        session.receiveLine("Original", source: "en", time: 1)
        #expect(!session.usesDeviceTranslation)
        session.cloudFailed = true
        #expect(session.usesDeviceTranslation)
        session.receiveLine("", source: "en", time: 2)
        #expect(session.usesDeviceTranslation)
        session.receiveLine("原字幕", source: "zh-TW", time: 3)
        #expect(!session.usesDeviceTranslation)
        session.choose(.automatic)
        #expect(!session.cloudFailed)
        session.translationState = .live
        session.receiveLine("Next video", source: "en", time: 1)
        #expect(!session.usesDeviceTranslation)
    }

    @Test func automaticRetriesCloudOnceBeforeAllowingDeviceTranslation() {
        let session = EmbedCaptionSession()
        session.choose(.automatic)
        let first = session.translationRequest
        session.translationState = .live
        session.receiveLine("English", source: "en", time: 0)
        session.cloudIssue = .empty
        #expect(session.beginAutomaticCloudRetry())
        #expect(session.automatic)
        #expect(session.translationRequest == first + 1)
        #expect(session.translationCode == "zh-Hans")
        #expect(session.liveText == "English")
        #expect(!session.usesDeviceTranslation)
        session.translationState = .live
        #expect(!session.beginAutomaticCloudRetry())
        #expect(!session.usesDeviceTranslation)
        session.cloudFailed = true
        if #available(iOS 18, *) { #expect(session.usesDeviceTranslation) }
        session.choose(.automatic)
        #expect(!session.retriedCloud)
        #expect(!session.cloudFailed)
    }

    @Test func automaticRetryRespectsLimitsAndExplicitSelections() {
        let session = EmbedCaptionSession()
        session.choose(.automatic)
        session.cloudIssue = .limited
        #expect(!session.beginAutomaticCloudRetry())
        for choice in [EmbedCaptionSession.Choice.off, .language("zh-Hans"), .device, .original] {
            session.choose(choice)
            let request = session.translationRequest
            #expect(!session.beginAutomaticCloudRetry())
            #expect(session.translationRequest == request)
            #expect(session.choice == choice)
        }
    }

    @Test func manualCloudRetryDoesNotSwitchBackToDevice() {
        let session = EmbedCaptionSession()
        session.choose(.device)
        session.choose(.language("zh-Hans"))
        session.translationState = .live
        session.receiveLine("Original", source: "en", time: 1)
        session.cloudFailed = true
        #expect(session.cloudChinese)
        #expect(!session.usesDeviceTranslation)
        session.choose(.off)
        #expect(!session.cloudFailed)
        #expect(!session.usesDeviceTranslation)
    }

    @Test func manualCloudRecoveryAtStartAndResume() {
        let captions = WebVTTParser().parseVTT(
            "WEBVTT\n\n00:00:00.000 --> 00:00:01.500\n片头字幕\n\n00:43:08.000 --> 00:43:09.250\n后续字幕")
        for (time, text) in [(0.0, "片头字幕"), (2588.0, "后续字幕")] {
            let session = EmbedCaptionSession()
            session.choose(.language("zh-Hans"))
            session.translationState = .live
            session.receiveLine("Original", source: "en", time: time)
            session.cloudIssue = .empty
            session.cloudFailed = true
            #expect(!session.usesDeviceTranslation)
            session.translatedCaptions.captionCues = captions
            #expect(session.updatePlayhead(time))
            #expect(session.translationState == .overlay)
            #expect(session.translatedCaptions.currentCaptionCue?.text == text)
            session.choose(.automatic)
            #expect(session.cloudIssue == nil)
            #expect(!session.cloudFailed)
        }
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

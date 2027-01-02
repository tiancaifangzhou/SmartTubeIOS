#if os(iOS)
import Foundation
import SmartTubeIOSCore
import SwiftUI
import WebKit
import Observation

@MainActor
protocol EmbedCaptionPlayer: AnyObject {
    var captionSession: EmbedCaptionSession { get }
    var videoId: String { get }
    var isReady: Bool { get }
    var currentTime: Double { get }
    var api: InnerTubeAPI { get }
    var embedFrameInfo: WKFrameInfo? { get }
    func eval(_ label: String, _ js: String)
}

extension ShortsEmbedPlayerViewModel: EmbedCaptionPlayer {}
extension TOSPlayerViewModel: EmbedCaptionPlayer {}

@MainActor @Observable
final class EmbedCaptionSession {
    enum TranslationState: Equatable {
        case off, loading, embedded, overlay, unavailable, live
    }

    // The source stream is also active while waiting for YouTube's translated file.
    // Receiving a source cue must never change the user's choice of translator.
    enum Choice: Equatable {
        case off, automatic, language(String), original, device
    }

    private(set) var choice: Choice = .off
    var automatic: Bool { choice == .automatic }
    var cloudChinese: Bool { choice == .language("zh-Hans") }

    enum CloudIssue: String {
        case limited, denied, network, untranslated, empty, missing

        var message: String {
            switch self {
            case .limited: return "YouTube 暂时限制字幕请求，请稍后重试"
            case .denied: return "YouTube 拒绝了该字幕请求"
            case .network: return "云端字幕请求未完成"
            case .untranslated: return "云端未返回可用的译文"
            case .empty: return "YouTube 返回了空字幕"
            case .missing: return "播放器未提供可用的字幕轨道"
            }
        }
    }

    var cloudIssue: CloudIssue?
    private(set) var retriedCloud = false

    /// Repeat manual cloud selection once, keeping the automatic preference and
    /// source line. A new request ID invalidates replies from the failed track.
    func beginAutomaticCloudRetry() -> Bool {
        guard automatic, !retriedCloud, cloudIssue != .limited,
            translationState == .loading || translationState == .live,
            translatedCaptions.captionCues.isEmpty
        else { return false }
        retriedCloud = true
        translationRequest += 1
        translationCode = "zh-Hans"
        translationState = .loading
        cloudFailed = false
        cloudIssue = nil
        return true
    }

    // Only a completed cloud failure may trigger an automatic fallback. An
    // interim source cue, a silent gap or an in-flight request is not a failure.
    var cloudFailed = false
    private var receivedSourceText = false
    var usesDeviceTranslation: Bool {
        guard translationState == .live else { return false }
        if choice == .device { return true }
        guard #available(iOS 18, *), automatic, cloudFailed,
            translatedCaptions.captionCues.isEmpty, receivedSourceText
        else { return false }
        return !liveSource.hasPrefix("zh") && !liveSource.hasPrefix("yue") && !liveSource.hasPrefix("cmn")
    }

    private(set) var captionScale: CGFloat?
    private(set) var originalTop: CGFloat?

    // The frame uses width=device-width, initial-scale=1. Preserve the measured
    // proportion when rotating or resizing an iPad window after CC was hidden.
    func measureCaptions(size: CGFloat, width: CGFloat, height: CGFloat, top: CGFloat?) {
        guard (10...120).contains(size), (100...8192).contains(width), (100...8192).contains(height) else { return }
        captionScale = size / min(width, height * 16 / 9)
        originalTop = top.flatMap { (0...height).contains($0) ? $0 / height : nil }
    }

    func captionSize(in viewport: CGSize) -> CGFloat {
        let span = min(viewport.width, viewport.height * 16 / 9)
        if let captionScale { return min(96, max(14, span * captionScale)) }
        return min(48, max(18, span * 0.03))
    }

    func choose(_ selection: Choice) {
        let previousScale = captionScale
        reset()
        captionScale = previousScale
        choice = selection
        switch selection {
        case .off: return
        case .original:
            translationState = .live
        case .device:
            translationCode = "zh-Hans"
            translationState = .live
        case .automatic:
            translationCode = "zh-Hans"
            translationState = .loading
        case .language(let code):
            translationCode = code
            translationState = .loading
        }
    }

    let translatedCaptions = CaptionsManager()
    private let originalCaptions = CaptionsManager()
    @ObservationIgnored private var originalCode = ""
    @ObservationIgnored private var hasLiveLine = false
    var liveSource = ""
    var liveText = ""
    var liveStatus = "等待原文字幕"
    var liveOutput = ""

    func receiveLine(_ text: String, source: String, time: TimeInterval) {
        // A single transient DOM cue does not guarantee continuous captions.
        hasLiveLine = !text.isEmpty
        if !hasLiveLine, !originalCode.isEmpty {
            updateOriginal(at: time)
        } else {
            updateLiveText(text, source: source)
        }
    }

    private func updateLiveText(_ text: String, source: String) {
        if source != liveSource || text.isEmpty || !text.hasPrefix(liveText) { liveOutput = "" }
        if source != liveSource { receivedSourceText = false }
        if !text.isEmpty { receivedSourceText = true }
        liveSource = source
        liveText = text
        if !text.isEmpty, source.hasPrefix("zh") || source.hasPrefix("yue") || source.hasPrefix("cmn") {
            liveStatus = "中文原字幕"
        }
    }

    var translationState: TranslationState = .off
    var translationCode = ""
    var translationLanguages = ["en", "ja", "ko", "fr", "de", "es", "ru"]
    @ObservationIgnored var translationTask: Task<Void, Never>?
    var translationRequest = 0

    func installOriginal(_ cues: [CaptionCue], code: String, time: TimeInterval) {
        originalCode = code
        originalCaptions.captionCues = cues
        updateOriginal(at: time)
    }

    private func updateOriginal(at time: TimeInterval) {
        guard translationState == .live, !originalCode.isEmpty, !hasLiveLine else { return }
        originalCaptions.updateCaptionCue(for: time)
        updateLiveText(originalCaptions.currentCaptionCue?.text ?? "", source: originalCode)
    }

    /// Returns true just once, when a cue is actually ready to replace the source.
    /// A partial file or a gap at the resume position must not turn off working CC.
    func updatePlayhead(_ time: TimeInterval) -> Bool {
        if translationState == .overlay {
            translatedCaptions.updateCaptionCue(for: time)
            return false
        }
        guard translationState == .live || translationState == .loading else { return false }
        if !translatedCaptions.captionCues.isEmpty {
            translatedCaptions.updateCaptionCue(for: time)
            if translatedCaptions.currentCaptionCue != nil {
                translationState = .overlay
                originalCaptions.reset()
                liveOutput = ""
                return true
            }
        }
        updateOriginal(at: time)
        return false
    }

    func reset() {
        originalCode = ""
        captionScale = nil
        originalTop = nil
        hasLiveLine = false
        receivedSourceText = false
        liveText = ""
        liveOutput = ""
        liveSource = ""
        liveStatus = "等待原文字幕"
        translationRequest += 1
        translationTask?.cancel()
        translationTask = nil
        originalCaptions.reset()
        translatedCaptions.reset()
        translationState = .off
        translationCode = ""
        choice = .off
        retriedCloud = false
        cloudFailed = false
        cloudIssue = nil
    }
}

extension EmbedCaptionPlayer {
    static func languageName(_ code: String) -> String {
        Locale(identifier: "zh-Hans").localizedString(forIdentifier: code) ?? code
    }

    // Accept only language identifiers, never JavaScript supplied by the web view.
    static func validLanguage(_ code: String) -> Bool {
        code.count <= 32 && code.range(of: #"^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8})*$"#, options: .regularExpression) != nil
    }

    func selectTranslation(_ code: String, automatic: Bool = false) {
        guard code.isEmpty || Self.validLanguage(code) else { return }
        let selection: EmbedCaptionSession.Choice = automatic ? .automatic : .language(code)
        captionSession.choose(code.isEmpty ? .off : selection)
        requestTranslation(code)
    }

    private func requestTranslation(_ code: String) {
        let request = captionSession.translationRequest
        let retry = captionSession.retriedCloud
        let preferOriginal = captionSession.automatic && !retry
        if embedFrameInfo != nil {
            eval(
                "selectTranslation",
                "window.__smartTubeCaptions?.('\(code)', \(request), \(preferOriginal), \(retry));")
        }
        guard !code.isEmpty else { return }
        // Timed text now runs during player verification (up to 18s). Leave room
        // for track discovery and WebKit timer delays if the bridge stops responding.
        let timeout: Duration = code == "zh-Hans" ? .seconds(24) : .seconds(16)
        captionSession.translationTask = Task { [weak self] in
            if self?.embedFrameInfo != nil {
                try? await Task.sleep(for: timeout)
            }
            guard !Task.isCancelled, let self, self.captionSession.translationRequest == request else { return }
            self.loadTranslationFallback(vtt: nil)
        }
    }

    func updateCaptions(at time: TimeInterval) {
        if captionSession.updatePlayhead(time) {
            eval("clearOriginalCaptions", "window.__smartTubeCaptions?.('', \(captionSession.translationRequest));")
        }
    }

    func startDeviceTranslation() {
        captionSession.choose(.device)
        let request = captionSession.translationRequest
        eval("deviceCaptions", "window.__smartTubeLive?.(\(request));")
        // Some players paint the original without exposing cue text to WebKit.
        captionSession.translationTask = Task { [weak self, api, videoId] in
            guard let info = try? await api.fetchPlayerInfo(videoId: videoId), !Task.isCancelled,
                let source = info.captionTracks.first(where: { !$0.isAutoTranslated && $0.isAutoGenerated })
                    ?? info.captionTracks.first(where: { !$0.isAutoTranslated }),
                let lines = try? await WebVTTParser().fetchCues(from: source.baseURL),
                !Task.isCancelled, let self, self.captionSession.translationRequest == request,
                self.captionSession.usesDeviceTranslation, !lines.isEmpty
            else { return }
            self.captionSession.installOriginal(lines, code: source.languageCode, time: self.currentTime)
        }
    }

    func showOriginalCaptions() {
        captionSession.choose(.original)
        eval("originalCaptions", "window.__smartTubeOriginal?.(\(captionSession.translationRequest));")
    }

    func handleCaptionMessage(_ json: [String: Any], frame: WKFrameInfo) {
        guard frame.securityOrigin.host == "www.youtube.com", !frame.isMainFrame else { return }
        if let id = frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)), id != videoId { return }
        switch json["type"] as? String {
        case "captionStyle":
            guard json["request"] as? Int == captionSession.translationRequest,
                captionSession.choice != .off,
                let size = json["size"] as? Double, let width = json["width"] as? Double,
                let height = json["height"] as? Double
            else { return }
            captionSession.measureCaptions(
                size: size, width: width, height: height, top: (json["top"] as? Double).map { CGFloat($0) })
        case "captionLanguages":
            guard let codes = json["codes"] as? [String] else { return }
            let valid = codes.prefix(250).filter { Self.validLanguage($0) }
            if !valid.isEmpty { captionSession.translationLanguages = Array(Set(valid)).sorted() }
        case "captionChoice":
            guard let code = json["code"] as? String else { return }
            selectTranslation(code)
        case "captionLine":
            guard json["request"] as? Int == captionSession.translationRequest,
                captionSession.translationState == .live, let line = json["line"] as? String
            else { return }
            let source = json["source"] as? String ?? ""
            captionSession.receiveLine(
                String(line.prefix(1000)), source: Self.validLanguage(source) ? source : "", time: currentTime)
        case "captionResult":
            guard json["request"] as? Int == captionSession.translationRequest,
                captionSession.choice != .device, captionSession.choice != .original,
                captionSession.translationState == .loading
                    || (captionSession.translationState == .live
                        && (json["vtt"] != nil || json["enabled"] as? Bool == true
                            || json["cloudFailed"] as? Bool == true))
            else { return }
            if json["sourceOnly"] as? Bool == true {
                // This is progress, not a failed request. Keep the timeout active.
                captionSession.translationState = .live
                return
            }
            captionSession.translationTask?.cancel()
            captionSession.cloudIssue = (json["issue"] as? String).flatMap(
                EmbedCaptionSession.CloudIssue.init(rawValue:))
            if json["enabled"] as? Bool == true {
                captionSession.cloudFailed = false
                if let code = json["code"] as? String, Self.validLanguage(code) {
                    captionSession.translationCode = code
                }
                captionSession.translatedCaptions.reset()
                captionSession.translationState = .embedded
            } else {
                let vtt = json["vtt"] as? String
                if vtt != nil, let code = json["code"] as? String, Self.validLanguage(code) {
                    captionSession.translationCode = code
                }
                loadTranslationFallback(vtt: vtt, cloudFailed: json["cloudFailed"] as? Bool == true)
            }
        default:
            break
        }
    }

    private func retryAutomaticCloud() -> Bool {
        guard embedFrameInfo != nil, captionSession.beginAutomaticCloudRetry() else { return false }
        requestTranslation(captionSession.translationCode)
        return true
    }

    private func loadTranslationFallback(vtt: String?, cloudFailed: Bool = false) {
        let request = captionSession.translationRequest
        let automatic = captionSession.automatic
        let code = captionSession.translationCode
        captionSession.translationTask = Task { [weak self, api, videoId] in
            guard !Task.isCancelled, self?.captionSession.translationRequest == request else { return }
            // A live source means the embed already checked for Chinese tracks.
            // Retry in that session before starting another player-info request.
            if cloudFailed, vtt == nil, self?.captionSession.translationState == .live,
                self?.retryAutomaticCloud() == true
            {
                return
            }
            let parser = WebVTTParser()
            var cues = vtt.map { parser.parseVTT($0) } ?? []
            var applied = code
            var original: CaptionTrack?
            if cues.isEmpty, !Task.isCancelled,
                let info = try? await api.fetchPlayerInfo(videoId: videoId)
            {
                original =
                    info.captionTracks.first { !$0.isAutoTranslated && $0.isAutoGenerated }
                    ?? info.captionTracks.first { !$0.isAutoTranslated }
                let track =
                    automatic
                    ? CaptionTrack.preferredChinese(in: info.captionTracks)
                    : CaptionTrack.matching(code, in: info.captionTracks)
                if let track {
                    applied = track.languageCode
                    cues = (try? await parser.fetchCues(from: track.baseURL)) ?? []
                }
            }
            guard !Task.isCancelled, let self, self.captionSession.translationRequest == request else { return }
            let wantsChinese = code.hasPrefix("zh") || automatic
            let hasChinese =
                !wantsChinese
                || cues.contains { cue in
                    cue.text.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
                }
            guard !cues.isEmpty, hasChinese else {
                if self.retryAutomaticCloud() { return }
                self.captionSession.cloudFailed = true
                guard wantsChinese && self.embedFrameInfo != nil else {
                    self.captionSession.translationState = .unavailable
                    return
                }
                if self.captionSession.translationState != .live {
                    self.captionSession.translationState = .live
                    self.eval("restoreOriginal", "window.__smartTubeLive?.(\(request));")
                }
                // Even if WebKit exposes no source spans, the native track can
                // supply input after all cloud translation paths have failed.
                guard automatic, let original, !self.captionSession.liveSource.hasPrefix("zh"),
                    let lines = try? await parser.fetchCues(from: original.baseURL),
                    !Task.isCancelled, self.captionSession.translationRequest == request,
                    self.captionSession.translationState == .live, !lines.isEmpty
                else { return }
                self.captionSession.installOriginal(lines, code: original.languageCode, time: self.currentTime)
                return
            }
            self.captionSession.cloudFailed = false
            self.captionSession.cloudIssue = nil
            self.captionSession.liveOutput = ""
            self.captionSession.translatedCaptions.captionCues = cues
            self.captionSession.translationCode = applied
            self.updateCaptions(at: self.currentTime)
        }
    }
}

struct TOSCaptionMenu<Player: EmbedCaptionPlayer>: View {
    let vm: Player

    private var buttonTitle: String {
        switch vm.captionSession.translationState {
        case .live:
            if vm.captionSession.usesDeviceTranslation { return "字幕 · 本机" }
            if vm.captionSession.choice == .original { return "字幕 · 原文" }
            if !vm.captionSession.translatedCaptions.captionCues.isEmpty { return "字幕 · 等待译文" }
            if !vm.captionSession.cloudFailed { return "云端翻译中…" }
            return vm.captionSession.liveText.isEmpty ? "等待原文…" : "字幕 · 暂显原文"
        case .off: return "字幕 · 关"
        case .loading: return vm.captionSession.retriedCloud ? "重试云端翻译…" : "加载字幕…"
        case .unavailable: return vm.captionSession.automatic ? "无中文字幕" : "翻译失败"
        case .embedded, .overlay:
            if vm.captionSession.cloudChinese { return "字幕 · 云端" }
            return "字幕 · " + Player.languageName(vm.captionSession.translationCode)
        }
    }

    var body: some View {
        Menu {
            Button {
                vm.selectTranslation("zh-Hans", automatic: true)
            } label: {
                choiceLabel("自动中文", .automatic)
            }
            Button {
                vm.selectTranslation("zh-Hans")
            } label: {
                choiceLabel("云端翻译", .language("zh-Hans"))
            }
            if #available(iOS 18, *) {
                Button {
                    vm.startDeviceTranslation()
                } label: {
                    choiceLabel("本机翻译", .device)
                }
            }
            Button {
                vm.showOriginalCaptions()
            } label: {
                choiceLabel("原文字幕", .original)
            }
            Button {
                vm.selectTranslation("")
            } label: {
                choiceLabel("关闭字幕", .off)
            }
            if vm.captionSession.usesDeviceTranslation {
                if vm.captionSession.automatic { Text("云端翻译失败，已改用本机") }
                Text(vm.captionSession.liveStatus)
            } else if vm.captionSession.cloudFailed {
                Text(vm.captionSession.cloudIssue?.message ?? "云端暂未返回译文")
            }
            if vm.captionSession.cloudFailed {
                Button("重试云端翻译") {
                    if case .language(let code) = vm.captionSession.choice {
                        vm.selectTranslation(code)
                    } else {
                        vm.selectTranslation("zh-Hans", automatic: true)
                    }
                }
            }
            Divider()
            Menu("更多语言") {
                languageButton("zh-Hant")
                ForEach(
                    vm.captionSession.translationLanguages.filter { !["zh-Hans", "zh-Hant"].contains($0) }, id: \.self
                ) {
                    code in languageButton(code)
                }
            }
        } label: {
            Text(buttonTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .disabled(!vm.isReady)
        .accessibilityLabel("字幕")
    }

    @ViewBuilder
    private func choiceLabel(_ name: String, _ choice: EmbedCaptionSession.Choice) -> some View {
        if vm.captionSession.choice == choice {
            Label(name, systemImage: AppSymbol.checkmark)
        } else {
            Text(name)
        }
    }

    private func languageButton(_ code: String) -> some View {
        Button {
            vm.selectTranslation(code)
        } label: {
            choiceLabel(Player.languageName(code), .language(code))
        }
    }
}
#endif

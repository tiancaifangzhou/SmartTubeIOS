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
        case off, loading, embedded, overlay, unavailable
    }

    let translatedCaptions = CaptionsManager()
    var translationState: TranslationState = .off
    var translationCode = ""
    var translationLanguages = ["en", "ja", "ko", "fr", "de", "es", "ru"]
    @ObservationIgnored var translationTask: Task<Void, Never>?
    @ObservationIgnored var translationRequest = 0
    var automatic = false

    func reset() {
        translationRequest += 1
        translationTask?.cancel()
        translatedCaptions.reset()
        translationState = .off
        translationCode = ""
        automatic = false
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
        captionSession.translationTask?.cancel()
        captionSession.translationRequest += 1
        captionSession.translatedCaptions.reset()
        captionSession.automatic = automatic
        captionSession.translationCode = code
        captionSession.translationState = code.isEmpty ? .off : .loading
        let request = captionSession.translationRequest
        if embedFrameInfo != nil {
            eval("selectTranslation", "window.__smartTubeCaptions?.('\(code)', \(request), \(automatic));")
        }
        guard !code.isEmpty else { return }
        // Also recover when the frame was reloaded or never installed the bridge.
        captionSession.translationTask = Task { [weak self] in
            if self?.embedFrameInfo != nil {
                try? await Task.sleep(for: .seconds(12))
            }
            guard !Task.isCancelled, let self, self.captionSession.translationRequest == request else { return }
            self.loadTranslationFallback(vtt: nil)
        }
    }

    func handleCaptionMessage(_ json: [String: Any], frame: WKFrameInfo) {
        guard frame.securityOrigin.host == "www.youtube.com", !frame.isMainFrame else { return }
        switch json["type"] as? String {
        case "captionLanguages":
            guard let codes = json["codes"] as? [String] else { return }
            let valid = codes.prefix(250).filter { Self.validLanguage($0) }
            if !valid.isEmpty { captionSession.translationLanguages = Array(Set(valid)).sorted() }
        case "captionChoice":
            guard let code = json["code"] as? String else { return }
            selectTranslation(code)
        case "captionResult":
            guard json["request"] as? Int == captionSession.translationRequest,
                captionSession.translationState == .loading
            else { return }
            captionSession.translationTask?.cancel()
            if json["enabled"] as? Bool == true {
                if let code = json["code"] as? String, Self.validLanguage(code) {
                    captionSession.translationCode = code
                }
                captionSession.translationState = .embedded
            } else {
                let vtt = json["vtt"] as? String
                if vtt != nil, let code = json["code"] as? String, Self.validLanguage(code) {
                    captionSession.translationCode = code
                }
                loadTranslationFallback(vtt: vtt)
            }
        default:
            break
        }
    }

    private func loadTranslationFallback(vtt: String?) {
        let request = captionSession.translationRequest
        let automatic = captionSession.automatic
        let code = captionSession.translationCode
        captionSession.translationTask = Task { [weak self, api, videoId] in
            let parser = WebVTTParser()
            var cues = vtt.map { parser.parseVTT($0) } ?? []
            var applied = code
            if cues.isEmpty, !Task.isCancelled,
                let info = try? await api.fetchPlayerInfo(videoId: videoId),
                let track = automatic
                    ? CaptionTrack.preferredChinese(in: info.captionTracks)
                    : CaptionTrack.matching(code, in: info.captionTracks)
            {
                applied = track.languageCode
                cues = (try? await parser.fetchCues(from: track.baseURL)) ?? []
            }
            guard !Task.isCancelled, let self, self.captionSession.translationRequest == request else { return }
            guard !cues.isEmpty else {
                self.captionSession.translationState = .unavailable
                return
            }
            // Do not superimpose a source-language caption on the translated cue.
            self.eval("clearOriginalCaptions", "window.__smartTubeCaptions?.('', \(request));")
            self.captionSession.translatedCaptions.captionCues = cues
            self.captionSession.translatedCaptions.updateCaptionCue(for: self.currentTime)
            self.captionSession.translationCode = applied
            self.captionSession.translationState = .overlay
        }
    }
}

struct TOSCaptionMenu: View {
    let vm: TOSPlayerViewModel

    private var buttonTitle: String {
        switch vm.captionSession.translationState {
        case .off: return "字幕 · 关"
        case .loading: return "加载字幕…"
        case .unavailable: return vm.captionSession.automatic ? "无中文字幕" : "翻译失败"
        case .embedded, .overlay: return "字幕 · " + TOSPlayerViewModel.languageName(vm.captionSession.translationCode)
        }
    }

    var body: some View {
        Menu {
            Button("自动中文字幕") { vm.selectTranslation("zh-Hans", automatic: true) }
            Button("关闭字幕") { vm.selectTranslation("") }
            if vm.captionSession.translationState == .unavailable {
                Button("未加载到字幕，点此重试") {
                    vm.selectTranslation(vm.captionSession.translationCode, automatic: vm.captionSession.automatic)
                }
            }
            Divider()
            ForEach(["zh-Hans", "zh-Hant"], id: \.self) { code in languageButton(code) }
            Menu("更多语言") {
                ForEach(
                    vm.captionSession.translationLanguages.filter { !["zh-Hans", "zh-Hant"].contains($0) }, id: \.self
                ) {
                    code in languageButton(code)
                }
            }
        } label: {
            Text(buttonTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .disabled(!vm.isReady)
        .accessibilityLabel("字幕")
    }

    private func languageButton(_ code: String) -> some View {
        Button {
            vm.selectTranslation(code)
        } label: {
            let name = TOSPlayerViewModel.languageName(code)
            if code == vm.captionSession.translationCode
                && (vm.captionSession.translationState == .embedded || vm.captionSession.translationState == .overlay)
            {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }
}
#endif

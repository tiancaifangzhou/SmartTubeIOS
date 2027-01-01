#if os(iOS)
import Foundation
import SmartTubeIOSCore
import SwiftUI
import WebKit

extension TOSPlayerViewModel {
    enum TranslationState: Equatable {
        case off, loading, embedded, overlay, unavailable
    }

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    // Accept only language identifiers, never JavaScript supplied by the web view.
    static func validLanguage(_ code: String) -> Bool {
        code.count <= 32 && code.range(of: #"^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8})*$"#, options: .regularExpression) != nil
    }

    func selectTranslation(_ code: String) {
        guard code.isEmpty || Self.validLanguage(code) else { return }
        translationTask?.cancel()
        translationRequest += 1
        translatedCaptions.reset()
        translationCode = code
        translationState = code.isEmpty ? .off : .loading
        let request = translationRequest
        if embedFrameInfo != nil {
            eval("selectTranslation", "window.__smartTubeCaptions?.('\(code)', \(request));")
        }
        guard !code.isEmpty else { return }
        // Also recover when the frame was reloaded or never installed the bridge.
        translationTask = Task { [weak self] in
            if self?.embedFrameInfo != nil {
                try? await Task.sleep(for: .seconds(12))
            }
            guard !Task.isCancelled, let self, self.translationRequest == request else { return }
            self.loadTranslationFallback(vtt: nil)
        }
    }

    func handleCaptionMessage(_ json: [String: Any], frame: WKFrameInfo) {
        guard frame.securityOrigin.host == "www.youtube.com", !frame.isMainFrame else { return }
        switch json["type"] as? String {
        case "captionLanguages":
            guard let codes = json["codes"] as? [String] else { return }
            let valid = codes.prefix(250).filter { Self.validLanguage($0) }
            if !valid.isEmpty { translationLanguages = Array(Set(valid)).sorted() }
        case "captionChoice":
            guard let code = json["code"] as? String else { return }
            selectTranslation(code)
        case "captionResult":
            guard json["request"] as? Int == translationRequest, translationState == .loading else { return }
            translationTask?.cancel()
            if json["enabled"] as? Bool == true {
                translationState = .embedded
            } else {
                loadTranslationFallback(vtt: json["vtt"] as? String)
            }
        default:
            break
        }
    }

    private func loadTranslationFallback(vtt: String?) {
        let request = translationRequest
        let code = translationCode
        translationTask = Task { [weak self, api, videoId] in
            let parser = WebVTTParser()
            var cues = vtt.map { parser.parseVTT($0) } ?? []
            if cues.isEmpty, !Task.isCancelled,
                let info = try? await api.fetchPlayerInfo(videoId: videoId),
                let track = CaptionTrack.matching(code, in: info.captionTracks)
            {
                cues = (try? await parser.fetchCues(from: track.baseURL)) ?? []
            }
            guard !Task.isCancelled, let self, self.translationRequest == request else { return }
            guard !cues.isEmpty else {
                self.translationState = .unavailable
                return
            }
            // Do not superimpose a source-language caption on the translated cue.
            self.eval("clearOriginalCaptions", "window.__smartTubeCaptions?.('', \(request));")
            self.translatedCaptions.captionCues = cues
            self.translatedCaptions.updateCaptionCue(for: self.currentTime)
            self.translationState = .overlay
        }
    }
}

struct TOSCaptionMenu: View {
    let vm: TOSPlayerViewModel

    private var buttonTitle: String {
        switch vm.translationState {
        case .off: return "译"
        case .loading: return "翻译中…"
        case .unavailable: return "翻译失败"
        case .embedded, .overlay: return "译 · " + TOSPlayerViewModel.languageName(vm.translationCode)
        }
    }

    var body: some View {
        Menu {
            Button("关闭翻译") { vm.selectTranslation("") }
            if vm.translationState == .unavailable {
                Button("未加载到字幕，点此重试") { vm.selectTranslation(vm.translationCode) }
            }
            Divider()
            ForEach(["zh-Hans", "zh-Hant"], id: \.self) { code in languageButton(code) }
            Menu("更多语言") {
                ForEach(vm.translationLanguages.filter { !["zh-Hans", "zh-Hant"].contains($0) }, id: \.self) {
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
        .accessibilityLabel("翻译字幕")
    }

    private func languageButton(_ code: String) -> some View {
        Button {
            vm.selectTranslation(code)
        } label: {
            let name = TOSPlayerViewModel.languageName(code)
            if code == vm.translationCode && (vm.translationState == .embedded || vm.translationState == .overlay) {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }
}
#endif

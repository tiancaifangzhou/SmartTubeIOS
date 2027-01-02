#if os(iOS)
import AVFoundation
import Observation
import SmartTubeIOSCore
import SwiftUI
import WebKit

struct VideoGestureOptions: Codable, Equatable {
    var progress = true
    var volume = true
    var brightness = true
    var autoLandscape = false
    var seekFullWidthSeconds = 0
}

@MainActor @Observable
final class VideoGestureSettings {
    static let shared = VideoGestureSettings()
    private static let key = "videoGestureOptions.v1"

    var options: VideoGestureOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        options =
            UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(VideoGestureOptions.self, from: $0) } ?? VideoGestureOptions()
    }
}

/// Fine tuning only. There is one set of gestures, active for both players.
struct VideoGestureParameters: View {
    @Bindable private var preferences = VideoGestureSettings.shared

    var body: some View {
        Menu("滑动与横屏") {
            Picker("横滑一屏", selection: $preferences.options.seekFullWidthSeconds) {
                Text("根据片长自动调整").tag(0)
                ForEach([15, 30, 60, 120, 300, 600], id: \.self) { span in
                    Text("\(span) 秒").tag(span)
                }
            }
            Picker("屏幕方向", selection: $preferences.options.autoLandscape) {
                Text("跟随设备").tag(false)
                Text("宽视频自动横屏").tag(true)
            }
            Button("恢复默认值") { preferences.options = VideoGestureOptions() }
        }
    }
}

@MainActor @Observable
final class VideoGestureState {
    static let script: String? = {
        guard let url = Bundle.module.url(forResource: "VideoTouchGestures", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    static func install(in controller: WKUserContentController) {
        guard let script else { return }
        controller.addUserScript(
            WKUserScript(
                source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    }

    let isShort: Bool
    private(set) var wide = false
    private(set) var rate: Double?
    let volume = VideoVolumePan()

    init(isShort: Bool) { self.isShort = isShort }

    func reset() {
        wide = false
        rate = nil
        volume.allowFallback(false)
    }

    func configure(webView: WKWebView, run: (String, String) -> Void) {
        guard Self.script != nil else { return }
        let options = VideoGestureSettings.shared.options
        guard let data = try? JSONEncoder().encode(options) else { return }
        volume.attach(to: webView)
        let json = String(decoding: data, as: UTF8.self)
        run("videoGestures", "window.__smartTubeSetGestures?.({...\(json), shortsPlayer:\(isShort)});")
    }

    func receive(_ message: [String: Any], frame: WKFrameInfo, videoID: String) {
        guard !frame.isMainFrame, frame.securityOrigin.protocol == "https",
            frame.securityOrigin.host == "www.youtube.com",
            frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)) == videoID
        else { return }
        let options = VideoGestureSettings.shared.options
        if let value = message["wide"] as? Bool { wide = options.autoLandscape && value }
        if let value = message["rate"] as? Double, (0.25...4.0).contains(value) { rate = value }
        if let value = message["volumePan"] as? Bool { volume.allowFallback(options.volume && value) }
    }
}

// WebKit can expose read-only media volume. The frame can only flag this limitation.
// Only a native pan or a local hardware key event can request a system volume change.
@MainActor @Observable
final class VideoVolumePan: NSObject, UIGestureRecognizerDelegate {
    @ObservationIgnored private weak var recognizer: UIPanGestureRecognizer?
    @ObservationIgnored private var start: Float?
    @ObservationIgnored private var fallback = false
    var pending: Float?
    private(set) var level: Float?
    @ObservationIgnored private var hideKeyboardLevel: Task<Void, Never>?

    func adjustFromKeyboard(percent: Int) {
        guard start == nil else { return }
        let current = level ?? AVAudioSession.sharedInstance().outputVolume
        let next = PlayerKeyboard.adjustedVolume(current, percent: percent)
        level = next
        pending = next
        hideKeyboardLevel?.cancel()
        hideKeyboardLevel = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            self?.level = nil
        }
    }

    func attach(to webView: WKWebView) {
        guard recognizer == nil else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        webView.addGestureRecognizer(pan)
        recognizer = pan
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = gestureRecognizer.view, VideoGestureSettings.shared.options.volume else { return false }
        return touch.type == .direct && touch.location(in: view).x > view.bounds.width * 2 / 3
    }

    func allowFallback(_ value: Bool) {
        fallback = value
        if value, let recognizer { update(recognizer) }
        if !value { level = nil }
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            hideKeyboardLevel?.cancel()
            level = nil
            start = AVAudioSession.sharedInstance().outputVolume
            update(pan)
        case .changed:
            update(pan)
        default:
            start = nil
            allowFallback(false)
        }
    }

    private func update(_ pan: UIPanGestureRecognizer) {
        guard fallback, let start, let view = pan.view, view.bounds.height > 0,
            pan.state == .began || pan.state == .changed
        else { return }
        let delta = pan.translation(in: view)
        guard abs(delta.y) > abs(delta.x) else { return }
        let value = min(1, max(0, start - Float(delta.y / view.bounds.height) * 1.25))
        level = value
        pending = value
    }
}

struct VideoVolumeOverlay: View {
    @Bindable var volume: VideoVolumePan

    var body: some View {
        ZStack {
            SystemVolumeControl(pendingVolume: $volume.pending).frame(width: 0, height: 0)
            if let level = volume.level {
                GestureAdjustmentHUD(info: GestureAdjustmentInfo(kind: .volume, value: level))
                Text("\(Int((level * 100).rounded()))%")
                    .foregroundStyle(.white)
                    .offset(y: 86)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
#endif

#if os(iOS)
import Foundation
import Observation
import SmartTubeIOSCore
import SwiftUI
import WebKit

@MainActor @Observable
final class TOSPlaybackQuality {
    private(set) var levels: [Int] = []
    private(set) var current = 0
    private(set) var status = ""

    func receive(_ message: [String: Any], frame: WKFrameInfo, videoID: String) {
        guard !frame.isMainFrame, frame.securityOrigin.protocol == "https",
            frame.securityOrigin.host == "www.youtube.com",
            frame.request.url.flatMap(ShortsEmbedURL.videoId(fromEmbedURL:)) == videoID,
            let choices = message["levels"] as? [Int], let height = message["current"] as? Int,
            (0...16384).contains(height), let note = message["status"] as? String
        else { return }
        levels = Array(Set(choices.prefix(24).filter { (1...16384).contains($0) })).sorted(by: >)
        current = height
        status = String(note.prefix(64))
    }
}

struct TOSPlaybackSettingsButton: View {
    let vm: TOSPlayerViewModel
    @Binding var isPresented: Bool

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: AppSymbol.settings)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.55), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放设置")
        .accessibilityIdentifier(AccessibilityID.playbackSettings)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            TOSPlaybackSettingsPanel(vm: vm)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct TOSPlaybackSettingsPanel: View {
    let vm: TOSPlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var store

    private var quality: TOSPlaybackQuality { vm.playbackQuality }

    private var qualityNote: String {
        if !vm.isReady { return "正在加载视频…" }
        if quality.levels.isEmpty { return "当前播放器未提供手动画质选项" }
        return quality.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("播放设置").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
            }
            .frame(minHeight: 40)
            Divider()
            Menu {
                Button("自动") { selectQuality(0) }
                ForEach(quality.levels, id: \.self) { height in
                    Button("\(height)p") { selectQuality(height) }
                }
            } label: {
                settingsRow("画质", value: quality.current > 0 ? "\(quality.current)p" : "自动")
            }
            .disabled(!vm.isReady || quality.levels.isEmpty)
            if !qualityNote.isEmpty {
                Text(qualityNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Menu {
                ForEach(1...16, id: \.self) { step in
                    let rate = Double(step) / 4
                    Button {
                        vm.setPlaybackRate(rate)
                    } label: {
                        if abs(currentSpeed - rate) < 0.01 {
                            Label(speedLabel(rate), systemImage: AppSymbol.checkmark)
                        } else {
                            Text(speedLabel(rate))
                        }
                    }
                }
            } label: {
                settingsRow("播放速度", value: speedLabel(currentSpeed))
            }
            .disabled(!vm.isReady)
            Divider()
            VideoGestureParameters()
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(width: 316)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.playbackSettingsPanel)
        .onChange(of: vm.isReady, initial: true) { _, ready in
            if ready { vm.eval("readQuality", "window.__smartTubeQuality?.('open');") }
        }
        .onDisappear {
            vm.eval("stopReadingQuality", "window.__smartTubeQuality?.('close');")
        }
    }

    private var currentSpeed: Double { vm.gestures.rate ?? store.settings.playbackSpeed }

    private func speedLabel(_ rate: Double) -> String {
        rate == 1 ? "正常 (1×)" : String(format: "%.3g×", rate)
    }

    private func settingsRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            Text(value).monospacedDigit()
            Image(systemName: AppSymbol.chevronDown).font(.caption)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func selectQuality(_ height: Int) {
        guard height == 0 || quality.levels.contains(height) else { return }
        vm.eval("selectQuality", "window.__smartTubeQuality?.(\(height));")
    }
}
#endif

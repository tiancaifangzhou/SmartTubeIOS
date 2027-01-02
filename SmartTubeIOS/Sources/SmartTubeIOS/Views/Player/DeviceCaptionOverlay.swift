#if os(iOS)
import SwiftUI
import Translation

/// Keep the working original track visible while translating the current spoken line.
/// A new request or a language change replaces the translator and drops old results.
struct DeviceCaptionOverlay: View {
    let session: EmbedCaptionSession

    var body: some View {
        ZStack {
            if !session.liveOutput.isEmpty {
                CaptionCueView(text: session.liveOutput)
            }
            if #available(iOS 18, *) {
                let source = session.liveSource
                if !source.hasPrefix("zh") && !source.hasPrefix("yue") && !source.hasPrefix("cmn") {
                    LiveTranslator(session: session, source: source, request: session.translationRequest)
                        .id(source)
                        .id(session.translationRequest)
                }
            } else {
                Color.clear.onAppear { session.liveStatus = "本机翻译需 iPadOS 18" }
            }
        }
    }
}

@available(iOS 18, *)
private struct LiveTranslator: View {
    let session: EmbedCaptionSession
    let source: String
    let request: Int
    @State private var input: AsyncStream<String>.Continuation?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onChange(of: session.liveText) { _, text in input?.yield(text) }
            .onDisappear { input?.finish() }
            .translationTask(
                source: source.isEmpty ? nil : Locale.Language(identifier: source),
                target: Locale.Language(identifier: "zh-Hans"),
                action: translate
            )
    }

    private func startLines() -> AsyncStream<String>? {
        guard isCurrent else { return nil }
        // Rolling ASR can update several times while a translation is in flight.
        let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        input?.finish()
        input = continuation
        continuation.yield(session.liveText)
        return lines
    }

    private var isCurrent: Bool {
        !Task.isCancelled && session.translationRequest == request
            && session.liveSource == source && session.translationState == .live
    }

    // Keep the non-Sendable TranslationSession in this single async operation.
    // Only subtitle text crosses back to the UI.
    nonisolated private func translate(_ translator: TranslationSession) async {
        guard let lines = await startLines() else { return }
        for await line in lines {
            guard !line.isEmpty else { continue }
            let active = await MainActor.run {
                guard isCurrent else { return false }
                session.liveStatus = "本机翻译中"
                return true
            }
            guard active else { break }
            do {
                let text = try await translator.translate(line).targetText
                await MainActor.run {
                    guard isCurrent, session.liveText.hasPrefix(line) else { return }
                    session.liveOutput = text
                    session.liveStatus = "本机翻译 · 简体中文"
                }
            } catch {
                await MainActor.run {
                    guard isCurrent else { return }
                    session.liveOutput = ""
                    session.liveStatus = "请检查翻译语言包"
                }
                break
            }
        }
    }
}
#endif

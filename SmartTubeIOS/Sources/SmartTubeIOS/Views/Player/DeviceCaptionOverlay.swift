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
                    LiveTranslator(session: session, source: source)
                        .id(source)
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
    @State private var input: AsyncStream<String>.Continuation?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onChange(of: session.liveText) { _, text in input?.yield(text) }
            .onDisappear { input?.finish() }
            .translationTask(
                source: source.isEmpty ? nil : Locale.Language(identifier: source),
                target: Locale.Language(identifier: "zh-Hans")
            ) { translator in
                let request = session.translationRequest
                // Rolling ASR captions can update several times per second. Keep only
                // the newest pending line while the previous translation is in flight.
                let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
                input = continuation
                continuation.yield(session.liveText)
                for await line in lines {
                    guard !Task.isCancelled, request == session.translationRequest else { break }
                    guard !line.isEmpty else { continue }
                    do {
                        session.liveStatus = "本机翻译中"
                        let response = try await translator.translate(line)
                        guard !Task.isCancelled, request == session.translationRequest,
                            session.liveSource == source, session.translationState == .live
                        else { break }
                        if session.liveText == line || session.liveText.hasPrefix(line) {
                            session.liveOutput = response.targetText
                            session.liveStatus = "本机翻译 · 简体中文"
                        }
                    } catch {
                        guard !Task.isCancelled, request == session.translationRequest else { break }
                        session.liveOutput = ""
                        session.liveStatus = "请检查翻译语言包"
                        break
                    }
                }
            }
    }
}
#endif

import Foundation
import SmartTubeIOSCore

// MARK: - Caption Track Selection (thin wrapper — logic lives in CaptionsManager)

extension PlaybackViewModel {

    public func selectCaption(_ track: CaptionTrack?) {
        captionManuallySelected = true
        captionsManager.selectCaption(track, currentTime: currentTime)
        // Persist the user's choice so it can be re-applied to the next video.
        // nil means "captions off" and clears the preference.
        settings.preferredCaptionLanguage = track?.languageCode
    }

    func updateCaptionCue(for time: TimeInterval) {
        captionsManager.updateCaptionCue(for: time)
    }

    /// Applies the saved caption language preference to the available tracks.
    /// Call this after `availableCaptions` is populated on video load.
    /// On iPad the automatic choice is per video. Explicit selections survive stream fallback.
    func autoApplyCaptionPreference(tracks: [CaptionTrack]) {
        #if os(iOS)
        guard !captionManuallySelected else { return }
        if let match = CaptionTrack.preferredChinese(in: tracks) {
            if !availableCaptions.contains(where: { $0.id == match.id }) { availableCaptions.append(match) }
            captionsManager.selectCaption(match, currentTime: currentTime)
        }
        #else
        guard let code = settings.preferredCaptionLanguage, !code.isEmpty, !tracks.isEmpty else {
            return
        }
        // Exact match first, then BCP-47 prefix match (e.g. "en" matches "en-US").
        let base = code.components(separatedBy: "-").first ?? code
        if let match = tracks.first(where: { $0.languageCode == code })
            ?? tracks.first(where: { $0.languageCode.hasPrefix(base) })
        {
            captionsManager.selectCaption(match, currentTime: currentTime)
        }
        #endif
    }
}

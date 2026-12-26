import AVFoundation
import Foundation

/// The `AVAudioSession` calls narration makes, so a test can see whether a resume really
/// activates the session again. `TTSCoordinator` uses `SharedTTSNarrationAudioSession`.
@MainActor
protocol TTSNarrationAudioSession {
    /// `.playback` / `.spokenAudio` / `.longFormAudio`, then active. Synchronous because
    /// narration does not start when activation fails.
    func activate() throws
    func deactivateNotifyingOthers()
}

#if os(iOS)
struct SharedTTSNarrationAudioSession: TTSNarrationAudioSession {
    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playback,
            mode: .spokenAudio,
            policy: .longFormAudio,
            options: []
        )
        try session.setActive(true)
        ttsLog("[TTS][Coordinator] audio session active category=\(session.category.rawValue) mode=\(session.mode.rawValue) secondarySilenced=\(session.secondaryAudioShouldBeSilencedHint)")
    }

    func deactivateNotifyingOthers() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            ttsLog("[TTS][Coordinator] audio session deactivation failed error=\(error.localizedDescription)")
        }
    }
}
#else
/// A Mac app has no audio session to activate.
struct SharedTTSNarrationAudioSession: TTSNarrationAudioSession {
    func activate() throws {}
    func deactivateNotifyingOthers() {}
}
#endif

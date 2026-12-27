import AVFoundation
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Centralizes AVAudioSession activation off the main thread.
///
/// `setCategory`/`setActive` are synchronous and can block long enough that calling
/// them on the main thread trips Xcode's runtime "AVAudioSession Hang Risk" warning
/// (and can stall the UI). These helpers hop the blocking calls onto a shared serial
/// queue — serial so an `activate` and a following `deactivate` cannot reorder — while
/// callers keep any main-thread-only work (remote-control registration, flags) on the
/// main thread.
///
/// Use only for fire-and-forget activation where the caller does not depend on the
/// synchronous success/failure result. Paths that gate behavior on activation success
/// (e.g. TTS refusing to speak when the session can't activate) must keep their own
/// synchronous handling.
///
/// A Mac app has no audio session: it plays at once, beside every other app, so there the calls
/// do nothing.
enum AudioSessionActivator {
    #if os(iOS)
    private static let queue = DispatchQueue(label: "com.yuedu.audio.session", qos: .userInitiated)

    static func activate(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode = .default,
        options: AVAudioSession.CategoryOptions = []
    ) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(category, mode: mode, options: options)
            try? session.setActive(true)
        }
    }

    /// Toggle activation on an already-configured session (no category change).
    static func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions = []) {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(active, options: options)
        }
    }
    #else
    enum Category { case playback }
    enum Mode { case `default`, spokenAudio, moviePlayback }
    struct SetActiveOptions: OptionSet {
        let rawValue: Int
        static let notifyOthersOnDeactivation = SetActiveOptions(rawValue: 1)
    }

    static func activate(category: Category, mode: Mode = .default) {}
    static func setActive(_ active: Bool, options: SetActiveOptions = []) {}
    #endif

    /// Has the lock screen's and the headphones' buttons reach the app; on the Mac
    /// `MPRemoteCommandCenter` is enough.
    @MainActor
    static func setReceivesRemoteControlEvents(_ receives: Bool) {
        #if os(iOS)
        if receives {
            UIApplication.shared.beginReceivingRemoteControlEvents()
        } else {
            UIApplication.shared.endReceivingRemoteControlEvents()
        }
        #endif
    }
}

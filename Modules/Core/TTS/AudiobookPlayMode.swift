import Foundation

// MARK: - Audiobook play mode

/// legado's `AudioPlay.PlayMode`, in legado's order: the play-mode button moves on to the
/// next case. The raw values are legado's ordinals, which legado-E and legado-with-MD3 save
/// per book (`book.setPlayMode(playMode.ordinal)`).
enum AudiobookPlayMode: Int, Codable, CaseIterable {
    /// `LIST_END_STOP`: on through the book, and stop after the last chapter.
    case listEndStop = 0
    /// `SINGLE_LOOP`: the same chapter again.
    case singleLoop = 1
    /// `RANDOM`: any chapter of the book, drawn when the chapter ends.
    case random = 2
    /// `LIST_LOOP`: on through the book, then from the first chapter again.
    case listLoop = 3

    var next: AudiobookPlayMode {
        switch self {
        case .listEndStop: return .singleLoop
        case .singleLoop: return .random
        case .random: return .listLoop
        case .listLoop: return .listEndStop
        }
    }
}

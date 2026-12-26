/// The reader's half of the 多角色朗讀 screen.
struct TTSRoleCastContext: Equatable {
    let chapterIndex: Int
    /// The current chapter's analysis request; `nil` when the chapter has no text.
    let request: AIDialogueCastService.Request?
    /// Speakers read off the prose, for when the chapter has not been analysed.
    let heuristicSpeakers: [String]
    let knownAliases: [String: String]

    static let empty = TTSRoleCastContext(chapterIndex: 0, request: nil, heuristicSpeakers: [], knownAliases: [:])
}

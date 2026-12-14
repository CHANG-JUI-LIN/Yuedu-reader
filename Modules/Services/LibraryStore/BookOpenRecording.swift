import Foundation

/// Told that a book was opened, by `BookStore.updateLastOpened`, which every reader's open path
/// calls. The app's own store passes `ReadingGenreRecorder.shared` (AI 推薦's genres).
protocol BookOpenRecording: Sendable {
    func bookOpened(_ book: ReadingBook, metadata: ImportedMetadataStore)
}

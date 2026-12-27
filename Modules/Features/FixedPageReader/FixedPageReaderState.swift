import Combine
import Foundation

// MARK: - What the reader and its controls share
//
// `FixedPageReaderViewController` publishes where the reader is; the SwiftUI controls read it
// and ask for changes through the actions.

@MainActor
final class FixedPageReaderState: ObservableObject {
    @Published var chapterTitle: String = ""
    @Published var chapterListItems: [FixedPageChapterListItem] = []
    @Published var currentChapterIndex: Int = 0
    @Published var currentPage: Int = 0
    @Published var totalPages: Int = 0
    @Published var fixedPageReaderConfiguration: FixedPageReaderConfiguration = .recommendedDefault(for: .rtl)
    /// A manga, so the settings sheet offers 漫畫預設模式 (feedback #37).
    @Published var isManga: Bool = false
    /// The book has no reading mode of its own yet: it opened in 漫畫預設模式, and changing
    /// that default here changes it too.
    @Published var followsMangaDefault: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    /// The book opens on the page, as the flowing reader does. The pages are images
    /// with no accessibility element, so under VoiceOver the controls are all there
    /// is to focus: they come up with the book and stay up.
    @Published var showControls: Bool = PlatformAccessibility.isVoiceOverRunning
    @Published var showChapterList: Bool = false
    @Published var isAutoScrolling: Bool = false
    /// The page is moving: a finger, a glide or auto-scroll. The auto-scroll button dims.
    @Published var isContentScrolling: Bool = false

    // Actions wired by the controller.
    var onJumpToPage: ((Int) -> Void)?
    var onSelectChapter: ((Int) -> Void)?
    var onSetConfiguration: ((FixedPageReaderConfiguration) -> Void)?
    var onNextChapter: (() -> Void)?
    var onPrevChapter: (() -> Void)?
    var onReload: (() -> Void)?
    var onToggleAutoScroll: (() -> Void)?
    var onStopAutoScroll: (() -> Void)?
}

struct FixedPageChapterListItem: Identifiable, Equatable {
    let id: UUID
    let index: Int
    let title: String

    static func items(from refs: [OnlineChapterRef]) -> [FixedPageChapterListItem] {
        refs.enumerated().map { offset, ref in
            let trimmedTitle = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return FixedPageChapterListItem(
                id: ref.id,
                index: offset,
                title: trimmedTitle.isEmpty
                    ? String(format: localized("第 %d 章"), offset + 1)
                    : trimmedTitle
            )
        }
    }
}

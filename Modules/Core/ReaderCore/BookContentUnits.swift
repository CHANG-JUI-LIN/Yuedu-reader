import Foundation
import YueduCoreText

/// A book's chapters measured by the size of their source: what reading progress and the
/// progress slider count in once a book is open. Kept for every chapter, laid out or not,
/// so the figures do not move as chapters are laid out and evicted.
///
/// A chapter's position inside it is a character offset, which `characterCount` converts
/// to bytes in proportion: the chapter's character count where its layout knows it, or its
/// byte size, which treats every byte as a character, where it does not.
struct BookContentUnits {
    /// Bytes of each chapter's source in spine order; zero for a chapter not fetched yet.
    private(set) var chapterByteSizes: [Int] = []
    /// Prefix sums of `chapterByteSizes`. Nil for an online book, whose sizes fill in
    /// chapter by chapter, and before the scan finishes.
    private(set) var map: ReaderContentUnitMap?

    init() {}

    /// Every chapter's size is known.
    init(scanned sizes: [Int]) {
        chapterByteSizes = sizes
        map = ReaderContentUnitMap(chapterUnitCounts: sizes)
    }

    /// An online book: no chapter's size is known until it is fetched.
    static func unscanned(chapterCount: Int) -> BookContentUnits {
        var units = BookContentUnits()
        units.chapterByteSizes = [Int](repeating: 0, count: chapterCount)
        return units
    }

    /// Reads every chapter's size in spine order, on the caller's actor. Nil once the task is
    /// cancelled.
    static func scan(
        chapterCount: Int,
        isolation: isolated (any Actor)? = #isolation,
        size: (Int) async -> Int,
        progress: (Int) -> Void = { _ in }
    ) async -> [Int]? {
        var sizes = [Int](repeating: 0, count: chapterCount)
        for index in 0..<chapterCount {
            if Task.isCancelled { return nil }
            sizes[index] = await size(index)
            progress(index)
        }
        return sizes
    }

    /// Records a chapter's size once it is fetched. `rebuildsMap` is false for an online
    /// book, whose map stays off.
    mutating func setSize(_ size: Int, at spineIndex: Int, rebuildsMap: Bool) {
        if spineIndex < chapterByteSizes.count {
            chapterByteSizes[spineIndex] = size
        } else if chapterByteSizes.count == spineIndex {
            chapterByteSizes.append(size)
        }
        if rebuildsMap {
            map = ReaderContentUnitMap(chapterUnitCounts: chapterByteSizes)
        }
    }

    func metrics(spineIndex: Int, charOffset: Int, currentChapterCharacterCount: Int?) -> ReaderContentMetrics? {
        map?.metrics(
            spineIndex: spineIndex,
            localCharacterOffset: charOffset,
            currentChapterCharacterCount: currentChapterCharacterCount
        )
    }

    /// Progress through the book by bytes, 0...1. Nil before any size is known.
    func byteProgress(spineIndex: Int, charOffset: Int, characterCount: Int?) -> Double? {
        guard !chapterByteSizes.isEmpty else { return nil }
        let total = chapterByteSizes.reduce(0, +)
        guard total > 0 else { return 0 }
        let prior = chapterByteSizes.prefix(spineIndex).reduce(0, +)

        // Convert the current chapter's charOffset proportionally to bytes
        let currentChapterBytes = chapterByteSizes.indices.contains(spineIndex) ? chapterByteSizes[spineIndex] : 0
        let currentChapterChars = characterCount ?? currentChapterBytes
        // No further than the chapter: the end of one not laid out is `Int.max`
        // (`CoreTextReadingPosition.chapterEnd`), more than its bytes in an `Int`.
        let offset = min(charOffset, currentChapterChars)
        let scaledOffset = currentChapterChars > 0
            ? Int(Double(offset) / Double(currentChapterChars) * Double(currentChapterBytes)) : 0
        return min(1.0, Double(prior + scaledOffset) / Double(total))
    }

    /// What a progress figure was counted by.
    enum ProgressBasis: Equatable {
        /// The content-unit map: every chapter's size and the current chapter's characters.
        case contentUnits
        /// Bytes: some sizes are known, or the current chapter's characters are not.
        case bytes
        /// Chapter index: no size is known yet.
        case chapters
    }

    /// Progress through a book whose chapters are all scanned (a local one), 0...1, as the
    /// progress bar shows it: by the content-unit map once the scan has finished, by bytes while
    /// it has some sizes, and by chapter index before it has any. `characterCount` is the
    /// current chapter's, where its layout knows it. Every engine reads progress here, so a place
    /// reads as the same percentage whichever engine holds the book.
    func progress(
        spineIndex: Int, charOffset: Int, chapterCount: Int, characterCount: Int?
    ) -> (fraction: Double, basis: ProgressBasis) {
        let total = max(chapterCount, 1)
        let spine = min(max(spineIndex, 0), total - 1)
        if let metrics = metrics(spineIndex: spine, charOffset: charOffset, currentChapterCharacterCount: characterCount),
           metrics.totalUnitCount > 0 {
            return (Double(metrics.currentUnitOffset) / Double(metrics.totalUnitCount), .contentUnits)
        }
        if let bytes = byteProgress(spineIndex: spine, charOffset: charOffset, characterCount: characterCount) {
            return (bytes, .bytes)
        }
        return (min(1.0, Double(spine) / Double(total)), .chapters)
    }

    /// The place `progress` (0...1) falls on in a book whose chapters are all scanned: by bytes
    /// once any size is known, otherwise the start of the chapter that far through the spine.
    func place(
        forProgress progress: Double,
        chapterCount: Int,
        characterCount: (Int) -> Int?
    ) -> (spineIndex: Int, charOffset: Int) {
        guard chapterCount > 0 else { return (0, 0) }
        if let position = position(forProgress: progress, chapterCount: chapterCount, characterCount: characterCount) {
            return position
        }
        let index = Int(progress * Double(max(0, chapterCount - 1)))
        return (max(0, min(index, chapterCount - 1)), 0)
    }

    /// The chapter and character offset `progress` (0...1) falls on, by bytes. Nil before any
    /// size is known; past the last byte, the start of chapter `chapterCount - 1`.
    func position(
        forProgress progress: Double,
        chapterCount: Int,
        characterCount: (Int) -> Int?
    ) -> (spineIndex: Int, charOffset: Int)? {
        guard !chapterByteSizes.isEmpty else { return nil }
        let totalBytes = chapterByteSizes.reduce(0, +)
        guard totalBytes > 0 else { return (0, 0) }
        let targetByte = Int(progress * Double(totalBytes))

        var currentSum = 0
        for (i, size) in chapterByteSizes.enumerated() {
            if currentSum + size > targetByte {
                let byteOffsetInChapter = targetByte - currentSum
                let charLength = characterCount(i) ?? size
                let charOffset = Int(Double(byteOffsetInChapter) / Double(max(1, size)) * Double(charLength))
                return (i, charOffset)
            }
            currentSum += size
        }
        return (max(0, chapterCount - 1), 0)
    }
}

/// A book's reading progress, as the progress bar, the bars' percentage and synced progress read
/// it, and the place a progress figure falls on. It answers for every chapter, laid out or not;
/// a chapter's own character count comes from the caller, the chapter as the engine laid it out
/// (nil for one it has not).
@MainActor
final class BookReadingProgress {
    /// How a book's progress is counted (`BrowserLayoutResourceProviding.progressBasis`).
    enum Basis: Equatable {
        /// By chapter: the chapter's index and how far into it, over the chapter count. An
        /// online book: its chapters arrive one by one, and a count by size moved every place as
        /// they did (chapter 4 read 80% before later chapters were fetched, 7% after).
        case chapters
        /// By each chapter's source size (`chapterDataSize(at:)`), read for every chapter in the
        /// background once counting starts (`BookContentUnits`), and by chapter until then.
        case chapterSizes
    }

    private let resource: any BrowserLayoutResourceProviding
    private let basis: Basis
    private var units = BookContentUnits()
    private var sizeRead: Task<Void, Never>?
    private var bookID: String?
    /// Every chapter's size has been read: a place may now read as another percentage.
    var onSizesRead: (() -> Void)?

    init(resource: any BrowserLayoutResourceProviding) {
        self.resource = resource
        basis = resource.progressBasis
    }

    private var chapterCount: Int { resource.chapterCount }

    /// Starts counting `bookID`: a book counted by size reads every chapter's size in the
    /// background, in spine order, and counts by chapter until all are read. A book counted by
    /// chapter reads nothing.
    func start(bookID: String) {
        sizeRead?.cancel()
        sizeRead = nil
        units = BookContentUnits()
        self.bookID = bookID
        guard basis == .chapterSizes else { return }
        let count = chapterCount
        let resource = resource
        sizeRead = Task { [weak self] in
            let sizes = await BookContentUnits.scan(chapterCount: count, size: { await resource.chapterDataSize(at: $0) })
            guard let self, let sizes, !Task.isCancelled, self.bookID == bookID else { return }
            self.units = BookContentUnits(scanned: sizes)
            AppLogger.render("[BookProgress] chapter sizes read chapters=\(sizes.count) bytes=\(sizes.reduce(0, +))")
            self.onSizesRead?()
        }
    }

    /// The book closed: the size read stops.
    func stop() {
        sizeRead?.cancel()
        sizeRead = nil
    }

    /// Progress through the book, 0...1, of `charOffset` in chapter `spineIndex`, whose
    /// character count is `characterCount` where it is laid out.
    func fraction(forSpine spineIndex: Int, charOffset: Int, characterCount: Int?) -> Double {
        let total = max(chapterCount, 1)
        let spine = min(max(spineIndex, 0), total - 1)
        let count = spineIndex == spine ? characterCount : nil
        switch basis {
        case .chapters:
            let length = count ?? 0
            let inChapter = length > 0 ? min(1.0, max(0.0, Double(charOffset) / Double(length))) : 0
            return min(1.0, (Double(spine) + inChapter) / Double(total))
        case .chapterSizes:
            if let metrics = metrics(forSpine: spineIndex, charOffset: charOffset, characterCount: characterCount),
               metrics.totalUnitCount > 0 {
                return min(1.0, Double(metrics.currentUnitOffset) / Double(metrics.totalUnitCount))
            }
            return units.progress(spineIndex: spineIndex, charOffset: charOffset, chapterCount: total,
                                  characterCount: count).fraction
        }
    }

    /// The book's size and the place in it, in the units progress counts; nil for a book counted
    /// by chapter, and before every chapter's size is read.
    func metrics(forSpine spineIndex: Int, charOffset: Int, characterCount: Int?) -> ReaderContentMetrics? {
        guard basis == .chapterSizes else { return nil }
        return units.metrics(spineIndex: spineIndex, charOffset: charOffset,
                             currentChapterCharacterCount: characterCount)
    }

    /// The chapter and character offset `progress` (0...1) falls on. `characterCount` is a
    /// chapter's, where it is laid out.
    func place(forProgress progress: Double, characterCount: (Int) -> Int?) -> (spineIndex: Int, charOffset: Int) {
        let total = chapterCount
        guard total > 0 else { return (0, 0) }
        switch basis {
        case .chapters:
            let scaled = progress * Double(total)
            let spine = max(0, min(Int(scaled), total - 1))
            let inChapter = max(0.0, min(1.0, scaled - Double(spine)))
            let length = characterCount(spine) ?? 0
            return (spine, length > 0 ? Int(inChapter * Double(length)) : 0)
        case .chapterSizes:
            return units.place(forProgress: progress, chapterCount: total, characterCount: characterCount)
        }
    }
}

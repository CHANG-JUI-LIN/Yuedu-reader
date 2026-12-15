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
        let scaledOffset: Int
        if currentChapterChars > 0 {
            scaledOffset = Int(Double(charOffset) / Double(currentChapterChars) * Double(currentChapterBytes))
        } else {
            scaledOffset = charOffset
        }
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

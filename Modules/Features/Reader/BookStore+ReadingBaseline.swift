import Foundation
import YueduCoreTextTypography

extension BookStore {
    /// `book`'s 排版基準: the one its first open worked out, kept with the book so every later
    /// open sets it the same way, turned to the way it is being read now.
    /// - Parameter chapterTitles: a local book's; an online book's are on its record.
    @MainActor
    func readingBaseline(of book: ReadingBook, chapterTitles: [String], isVertical: Bool,
                         conversion: TextConversion) -> ReadingBaseline {
        if let kept = readerSettings.readingBaseline(for: book.id) {
            return kept.oriented(vertical: isVertical)
        }
        // Text that shows the book's language without reading a chapter: its title and
        // its chapters' titles. What its chapters already decided this session wins.
        let titles = book.onlineChapters?.prefix(40).map(\.title) ?? Array(chapterTitles.prefix(40))
        let sample = ([book.title, book.author] + titles).joined(separator: "\n")
        let decided = book.aozora != nil
            ? .japanese
            : CJKTypographyStyleResolver.shared.decidedStyle(book: book.id, conversion: conversion)
        let resolved = ReadingBaseline.resolve(sample: sample, decided: decided, isVertical: isVertical)
        readerSettings.setReadingBaseline(resolved, for: book.id)
        return resolved
    }
}

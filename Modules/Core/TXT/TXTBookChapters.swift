import Foundation

/// A TXT book's chapters as the reader reads them: titles, hrefs and text, from the whole text
/// (the first open's preview) or from the file mapped in memory with its chapter index.
///
/// A chapter's text is the file's with 繁簡 and the replace rules applied, in that order, as in
/// legado's ContentProcessor: a rule made from a selection holds the characters the reader saw,
/// which are the converted ones. The rules run over the chapter's whole text, its line breaks
/// included, before it is split into paragraphs (`TXTChapterParser.paragraphsForChapterContent`).
struct TXTBookChapters: Sendable {
    private let text: String?
    private let chapterIndexes: [TXTChapterIndex]
    private let mappedTextFile: TXTMappedTextFile?
    private let mappedChapterIndexes: [TXTMappedChapterIndex]

    init(text: String, chapterIndexes: [TXTChapterIndex]) {
        self.text = text
        self.chapterIndexes = chapterIndexes
        self.mappedTextFile = nil
        self.mappedChapterIndexes = []
    }

    init(mappedTextFile: TXTMappedTextFile, chapterIndexes: [TXTMappedChapterIndex]) {
        self.text = nil
        self.chapterIndexes = []
        self.mappedTextFile = mappedTextFile
        self.mappedChapterIndexes = chapterIndexes
    }

    var count: Int {
        mappedChapterIndexes.isEmpty ? chapterIndexes.count : mappedChapterIndexes.count
    }

    func title(at index: Int) -> String {
        if mappedChapterIndexes.indices.contains(index) { return mappedChapterIndexes[index].title }
        return chapterIndexes.indices.contains(index) ? chapterIndexes[index].title : ""
    }

    func sourceHref(at index: Int) -> String? {
        if mappedChapterIndexes.indices.contains(index) { return mappedChapterIndexes[index].sourceHref }
        return chapterIndexes.indices.contains(index) ? chapterIndexes[index].sourceHref : nil
    }

    /// The chapter whose href is `href`, or whose number it is.
    func index(forHref href: String) -> Int? {
        if let numericIndex = Int(href), numericIndex >= 0, numericIndex < count { return numericIndex }
        let normalized = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(normalized), parsed >= 0, parsed < count { return parsed }
        if !mappedChapterIndexes.isEmpty { return mappedChapterIndexes.firstIndex { $0.sourceHref == normalized } }
        return chapterIndexes.firstIndex { $0.sourceHref == normalized }
    }

    /// The chapter's size in the file: its bytes, or its text's UTF-8 bytes in a preview.
    func dataSize(at index: Int) -> Int {
        if mappedChapterIndexes.indices.contains(index) { return mappedChapterIndexes[index].byteRange.count }
        return rawText(at: index)?.lengthOfBytes(using: .utf8) ?? 0
    }

    /// The chapter's text with `conversion`, then `rules`. Nil for a chapter there is not.
    func text(at index: Int, conversion: TextConversion, rules: [ReplaceRule]) -> String? {
        guard var result = rawText(at: index) else { return nil }
        result = result.converted(to: conversion)
        if !rules.isEmpty { result = ReplaceRuleEngine.apply(rules, to: result) }
        return result
    }

    private func rawText(at index: Int) -> String? {
        if mappedChapterIndexes.indices.contains(index), let mappedTextFile {
            return TXTChapterParser.chapterText(mappedTextFile, byteRange: mappedChapterIndexes[index].byteRange)
        }
        if chapterIndexes.indices.contains(index), let text {
            return TXTChapterParser.chapterText(text, range: chapterIndexes[index].contentRange)
        }
        return nil
    }
}

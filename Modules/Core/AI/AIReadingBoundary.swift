import Foundation

/// Offsets are UTF-16 boundaries in the indexed source, never percentages or layout offsets.
struct AIReadingBoundary: Codable, Hashable, Sendable {
    let sourceVersion: String
    let sectionID: String
    let spineIndex: Int
    let utf16Offset: Int
    var wholeBook = false
    let coordinateUnit: String = "sourceUTF16"

    // Keep encoding the fixed unit while decoding always uses the constant above.
    // Explicit keys preserve the existing on-disk format and decoding behavior.
    private enum CodingKeys: String, CodingKey {
        case sourceVersion, sectionID, spineIndex, utf16Offset, wholeBook, coordinateUnit
    }

    func contains(_ chunk: AIContentChunk) -> Bool {
        guard chunk.sourceVersion == sourceVersion else { return false }
        return allows(chunk.end)
    }
    func allows(_ end: AIChunkLocation) -> Bool {
        wholeBook || end.spineIndex < spineIndex ||
            (end.spineIndex == spineIndex && end.charOffset <= utf16Offset)
    }
    func contains(_ earlier: AIReadingBoundary) -> Bool {
        sourceVersion == earlier.sourceVersion &&
            (wholeBook || (!earlier.wholeBook && allows(.init(spineIndex: earlier.spineIndex, charOffset: earlier.utf16Offset, progress: 0))))
    }
}

extension AITextCoordinates {
    /// When extraction and layout differ, a unique literal quote verifies the destination.
    /// This fallback can be removed once every builder supplies a source-to-layout map.
    static func citationOffset(_ citation: LLMCitation, sourceVersion: String, sourceText: String, renderedText: String) -> Int? {
        guard citation.sourceVersion == sourceVersion, citation.coordinateUnit == "sourceUTF16" else { return nil }
        guard citation.charOffset >= 0, citation.charOffset <= Int.max - citation.quote.utf16.count else { return nil }
        let range = NSRange(location: citation.charOffset, length: citation.quote.utf16.count)
        guard let swiftRange = Range(range, in: sourceText), String(sourceText[swiftRange]) == citation.quote else { return nil }
        if let mapped = mappedRange(range, from: sourceText, to: renderedText) { return mapped.location }
        return uniqueRange(of: citation.quote, in: renderedText)?.lowerBound.utf16Offset(in: renderedText)
    }
}

import Foundation

struct CoreTextReadingPosition: Codable, Equatable {
    let spineIndex: Int
    let charOffset: Int
    /// A place inside a translation (整章翻譯): how far into the translation that hangs off
    /// `charOffset`. Nil for the book's own text — and read as the source character once the
    /// translation is not on screen. See `ReaderTranslationLayout`.
    var translationOffset: Int? = nil

    static func chapterStart(_ spineIndex: Int) -> Self {
        Self(spineIndex: spineIndex, charOffset: 0)
    }

    static func chapterEnd(_ spineIndex: Int) -> Self {
        Self(spineIndex: spineIndex, charOffset: .max)
    }
}

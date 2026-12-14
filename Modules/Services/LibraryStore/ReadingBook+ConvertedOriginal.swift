import Foundation

extension ReadingBook {
    /// The original a book converted at import keeps beside its EPUB, in the book files'
    /// folder: it is deleted, synced and sent back to Calibre with the book.
    var convertedOriginalFilename: String? { aozora?.originalFilename ?? mobi?.originalFilename }

    /// Converted into an EPUB at import, from an original kept beside it.
    var isConvertedAtImport: Bool { convertedOriginalFilename != nil }
}

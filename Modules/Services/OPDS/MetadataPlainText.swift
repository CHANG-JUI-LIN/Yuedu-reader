import Foundation
import SwiftSoup

/// Metadata that may carry markup (feed entries, an EPUB's description, Calibre's comments),
/// reduced to bounded plain text (`OPDSClient.plainMetadata`). Apart from the OPDS client so
/// EPUB import builds where OPDS is not ported.
enum MetadataPlainText {
    static func bounded(_ value: String, limit: Int) -> String {
        let bounded = String(value.prefix(limit * 4))
        do { return String(try SwiftSoup.parse(bounded).text().prefix(limit)) }
        catch {
            AppLogger.error("Unable to sanitize OPDS metadata: \(error)")
            return String(bounded.prefix(limit))
        }
    }
}

import Foundation
import ReadiumShared

/// Unified library 1b: what each kind of import knows beyond title and author, as an
/// `ImportedMetadata` for the copy's sidecar. Pure functions over values the import already
/// holds; they never change the copy (design D1).
enum ImportedMetadataCapture {
    // MARK: - EPUB

    static func epub(
        copy: ReadingBook,
        sourceItem: SourceItemKey,
        identifiers: [PublicationSession.OPFIdentifier],
        languages: [String],
        description: String?,
        subjects: [String],
        publishers: [String],
        published: Date?,
        series: EPUBSeries? = nil,
        colophon: EPUBColophon? = nil,
        now: Date = Date()
    ) -> ImportedMetadata {
        let read = epubFields(sourceItem: sourceItem, identifiers: identifiers, languages: languages, description: description,
                              subjects: subjects, publishers: publishers, published: published, series: series,
                              colophon: colophon, now: now)
        return ImportedMetadata(copyID: copy.id, sourceItem: sourceItem, identifiers: read.identifiers, values: read.values)
    }

    /// What an EPUB's package says, for a copy (1b) or for a record WebDAV indexing found (2e):
    /// one reading of the OPF either way.
    static func epubFields(
        sourceItem: SourceItemKey,
        identifiers: [PublicationSession.OPFIdentifier],
        languages: [String],
        description: String?,
        subjects: [String],
        publishers: [String],
        published: Date?,
        series: EPUBSeries? = nil,
        colophon: EPUBColophon? = nil,
        now: Date = Date()
    ) -> (identifiers: [ExternalIdentifier], values: [MetadataValue]) {
        var values: [MetadataValue] = []
        func add(_ field: MetadataField, _ payload: MetadataPayload?) {
            guard let payload else { return }
            values.append(MetadataValue(field: field, value: payload, provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now))
        }
        add(.language, texts(languages))
        add(.intro, text(description.map(plainText)))
        add(.tags, texts(subjects))
        add(.publisher, text(publishers.first))
        add(.publishedDate, published.map(MetadataPayload.date))
        // 系列下一本 (5d-6b) reads the number; one without a series name says nothing.
        if let series, let name = text(series.name) {
            add(.series, name)
            if let position = series.position, position.isFinite { add(.seriesIndex, .number(position)) }
        }
        if let colophon {
            add(.printedSource, text(colophon.source))
            add(.firstAppearance, text(colophon.citation))
            add(.transcribers, texts(colophon.transcribers))
            add(.proofreaders, texts(colophon.proofreaders))
        }
        return (unique(identifiers.compactMap { classify($0, in: identifiers) }), values)
    }

    /// A package's colophon beyond its publisher: `dc:source`, the edition its text was keyed
    /// from (青空文庫's 底本); `dcterms:bibliographicCitation`, where the work first appeared
    /// (初出); and the contributors MARC calls transcriber (`trc`, 入力) and proofreader (`pfr`,
    /// 校正). The Aozora converter writes all four (Aozora plan, Task 19). Readium keeps the
    /// first two in `otherMetadata`, by vocabulary URI and property, and the people, whose roles
    /// it has no field for, in `contributors` with their roles.
    struct EPUBColophon: Hashable, Sendable {
        var source: String?
        var citation: String?
        var transcribers: [String]
        var proofreaders: [String]

        init(source: String?, citation: String?, transcribers: [String], proofreaders: [String]) {
            self.source = source
            self.citation = citation
            self.transcribers = transcribers
            self.proofreaders = proofreaders
        }

        /// Nil when the package names none of them.
        init?(_ metadata: Metadata) {
            func first(_ key: String) -> String? {
                metadata.otherMetadata[key].flatMap { Self.strings(in: $0).first }
            }
            func people(_ role: String) -> [String] {
                metadata.contributors.filter { $0.roles.contains(role) }.map(\.name)
            }
            self.init(source: first("http://purl.org/dc/terms/source"),
                      citation: first("http://purl.org/dc/terms/bibliographicCitation"),
                      transcribers: people("trc"), proofreaders: people("pfr"))
            guard source != nil || citation != nil || !transcribers.isEmpty || !proofreaders.isEmpty else { return nil }
        }

        /// An `otherMetadata` value: the text, a refined meta's `@value`, or each of a repeated
        /// meta's (`OPFMetaList.otherMetadata`).
        private static func strings(in value: Any) -> [String] {
            switch value {
            case let text as String: [text]
            case let refined as [String: Any]: (refined["@value"] as? String).map { [$0] } ?? []
            case let repeated as [Any]: repeated.flatMap(strings(in:))
            default: []
            }
        }
    }

    /// The series an EPUB's package names first, and the book's number in it: Calibre's
    /// `calibre:series`/`series_index`, or EPUB 3's `belongs-to-collection` with
    /// `group-position`, as Readium reads them (`Metadata.belongsToSeries`).
    struct EPUBSeries: Hashable, Sendable {
        var name: String
        var position: Double?

        init(name: String, position: Double?) {
            self.name = name
            self.position = position
        }

        init?(_ metadata: Metadata) {
            guard let first = metadata.belongsToSeries.first else { return nil }
            self.init(name: first.name, position: first.position)
        }
    }

    /// An OPF identifier as an `ExternalIdentifier`: ISBNs as `isbn13`, a Calibre book's uuid
    /// as `calibreUUID`, anything else compared only within `epubUniqueIdentifier`.
    ///
    /// Calibre writes two identifiers: its application id, the book's number in that library
    /// or a random uuid, and the book's uuid, the one its content server names entries by.
    /// - OPF 2 (`metadata_to_opf` in calibre's `opf2.py`): `opf:scheme="calibre"` and
    ///   `opf:scheme="uuid"`.
    /// - OPF 3 (`set_identifiers` in `opf3.py`), which has no `opf:scheme`: the text
    ///   `calibre:<id>` and `uuid:<uuid>`.
    ///
    /// Other tools (Sigil) also write `opf:scheme="UUID"`, so a uuid counts as Calibre's only
    /// in a package that also has Calibre's own identifier.
    static func classify(
        _ identifier: PublicationSession.OPFIdentifier,
        in package: [PublicationSession.OPFIdentifier] = []
    ) -> ExternalIdentifier? {
        let value = identifier.value
        let lowered = value.lowercased()
        let scheme = identifier.scheme?.lowercased()
        if isCalibreApplicationID(identifier) {
            // The application id: a library's book number, or a uuid made for one export.
            return nil
        }
        if package.contains(where: isCalibreApplicationID) {
            if scheme == "uuid", let uuid = ExternalIdentifier.normalized(.calibreUUID, value) { return uuid }
            if scheme == nil, lowered.hasPrefix("uuid:"),
               let uuid = ExternalIdentifier.normalized(.calibreUUID, String(value.dropFirst("uuid:".count))) {
                return uuid
            }
        }
        if scheme == "isbn" {
            return ExternalIdentifier.normalized(.isbn13, value)
        }
        if lowered.hasPrefix("urn:isbn:") || lowered.hasPrefix("isbn:") {
            return ExternalIdentifier.normalized(.isbn13, value)
        }
        let isbnShape = value.allSatisfy { $0.isNumber || $0 == "-" || $0 == " " || $0 == "X" || $0 == "x" }
        if isbnShape, let isbn = ExternalIdentifier.normalized(.isbn13, value) {
            return isbn
        }
        if lowered.hasPrefix("urn:uuid:") {
            return ExternalIdentifier.normalized(.epubUniqueIdentifier, String(lowered.dropFirst("urn:uuid:".count)))
        }
        return ExternalIdentifier.normalized(.epubUniqueIdentifier, value)
    }

    private static func isCalibreApplicationID(_ identifier: PublicationSession.OPFIdentifier) -> Bool {
        let scheme = identifier.scheme?.lowercased()
        return scheme == "calibre" || (scheme == nil && identifier.value.lowercased().hasPrefix("calibre:"))
    }

    // MARK: - Helpers

    static func text(_ value: String?) -> MetadataPayload? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return .text(trimmed)
    }

    static func texts(_ values: [String]) -> MetadataPayload? {
        var seen = Set<String>()
        let cleaned = values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return cleaned.isEmpty ? nil : .texts(cleaned)
    }

    static func unique(_ identifiers: [ExternalIdentifier]) -> [ExternalIdentifier] {
        var seen = Set<ExternalIdentifier>()
        return identifiers.filter { seen.insert($0).inserted }
    }

    /// Descriptions and Calibre comments are often HTML; the sidecar keeps plain text.
    static func plainText(_ html: String) -> String {
        MetadataPlainText.bounded(html, limit: 20_000)
    }

    static func isoDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}

import Foundation
import ReadiumShared

// MARK: - Reading a copy's package again

extension ImportedMetadataCapture {
    /// Reads a local EPUB copy's OPF and writes its sidecar, when it has none yet. A later
    /// work page calls this; nothing in Phase 1 does (Phase 1 plan, decision 8).
    @MainActor
    static func captureIfMissing(copy: ReadingBook, store: BookStore) async {
        guard store.importedMetadata.read(copyID: copy.id) == nil else { return }
        await reread(copy: copy, store: store)
    }

    /// Reads a local EPUB copy's OPF again and merges what it says into the copy's sidecar
    /// (`ImportedMetadataStore.write`: a value replaces the same field from the same place).
    /// Remote copies are skipped: the feed that described them is not at hand. Returns whether
    /// the package was read; a failure is logged.
    @MainActor
    @discardableResult
    static func reread(copy: ReadingBook, store: BookStore) async -> Bool {
        guard copy.remoteSource == nil, copy.source == "local_epub" else { return false }
        let url = StorageLocations.bookFile(copy.contentFilename)
        let package: PublicationSession.LocalPackageMetadata
        do {
            package = try await PublicationSession.localPackageMetadata(sourceURL: url)
        } catch {
            AppLogger.cache("⟐ imported metadata: the copy's EPUB could not be read", error: error,
                            context: ["copy": copy.id.uuidString])
            return false
        }
        let metadata = package.metadata
        let sourceItem = SourceRecord.derived(from: copy, context: .live()).key
        store.importedMetadata.write(epub(
            copy: copy,
            sourceItem: sourceItem,
            identifiers: package.identifiers,
            languages: metadata.languages,
            description: metadata.description,
            subjects: metadata.subjects.map(\.name),
            publishers: metadata.publishers.map(\.name),
            published: metadata.published,
            series: EPUBSeries(metadata),
            colophon: EPUBColophon(metadata)
        ))
        return true
    }
}

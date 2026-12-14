import Foundation

/// A selected item is an immutable snapshot, including bounded display metadata.
/// It never re-reads a changing OPDS result list while constructing a destination.
struct RemoteLibraryBookRoute: Hashable {
    let item: RemoteLibraryItem

    init(item: RemoteLibraryItem) { self.item = item }

    init(entry: OPDSEntry, connectionID: String) {
        item = RemoteLibraryItem(
            id: entry.id,
            connectionID: connectionID,
            title: String(entry.title.prefix(500)),
            author: entry.author.map { String($0.prefix(500)) },
            summary: entry.summary.map { OnlineBookDetailPresentationPolicy.sanitizeIntro($0, indentParagraphs: false) },
            coverURL: entry.coverURL ?? entry.thumbnailURL,
            alternateURL: entry.alternateURL,
            formats: entry.acquisitions.sorted { $0.preference < $1.preference }.map {
                RemoteLibraryFormat(url: $0.url, fileExtension: $0.importExtension ?? $0.url.pathExtension,
                                    mimeType: $0.type, size: $0.size)
            },
            authorNames: entry.authorNames.prefix(20).map { String($0.prefix(500)) },
            language: entry.language,
            identifiers: Array(entry.identifiers.prefix(10))
        )
    }

    init(entry: WebDAVBrowseClient.Entry, connectionID: String) {
        item = RemoteLibraryItem(
            id: entry.id,
            connectionID: connectionID,
            title: String((entry.name as NSString).deletingPathExtension.prefix(500)),
            author: nil,
            summary: nil,
            coverURL: nil,
            formats: [RemoteLibraryFormat(
                url: entry.url,
                fileExtension: entry.fileExtension == "markdown" ? "md" : entry.fileExtension,
                mimeType: RemoteLibraryBrowsePresentation.mimeType(for: entry.fileExtension),
                size: entry.size > 0 ? entry.size : nil
            )]
        )
    }
}

enum RemoteLibraryBrowsePresentation {
    static func filtered(_ entries: [WebDAVBrowseClient.Entry], query: String) -> [WebDAVBrowseClient.Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return entries }
        return entries.filter { $0.name.localizedStandardContains(term) }
    }

    static func mimeType(for fileExtension: String) -> String {
        BookFileFormat(fileExtension: fileExtension)?.mediaType ?? "application/octet-stream"
    }

    static func preferredFormat(in item: RemoteLibraryItem) -> RemoteLibraryFormat? {
        func rank(_ format: RemoteLibraryFormat) -> Int {
            BookFileFormat.document(fileExtension: format.fileExtension)?.readingPreference ?? 9
        }
        return item.formats.filter(\.isSupported).min { rank($0) < rank($1) } ?? item.formats.first
    }
}

import Foundation

// What remote libraries, Calibre's wireless connection, TXT headers and 青空文庫 say about a
// copy beyond title and author, as `ImportedMetadata`.

extension ImportedMetadataCapture {
    static func remote(
        item: RemoteLibraryItem,
        copy: ReadingBook,
        sourceItem: SourceItemKey,
        connectionKind: RemoteLibraryKind?,
        now: Date = Date()
    ) -> ImportedMetadata {
        var values: [MetadataValue] = []
        func add(_ field: MetadataField, _ payload: MetadataPayload?) {
            guard let payload else { return }
            values.append(MetadataValue(field: field, value: payload, provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now))
        }
        add(.intro, text(item.summary))
        if item.authorNames.count > 1 { add(.authors, texts(item.authorNames)) }
        // `.texts`, as every other capture writes it: one field has one shape.
        add(.language, texts([item.language].compactMap { $0 }))
        let kind = connectionKind ?? .opds
        let identifiers = item.identifiers.flatMap { SourceRecord.identifiers(inEntryID: $0, connectionKind: kind) }
            + SourceRecord.identifiers(inEntryID: item.id, connectionKind: kind)
        return ImportedMetadata(copyID: copy.id, sourceItem: sourceItem, identifiers: unique(identifiers), values: values)
    }

    /// From the metadata dictionary Calibre sends with a book: `uuid`, `isbn`,
    /// `identifiers`, `languages`, `tags`, `comments`, `series`, `series_index`, `publisher`
    /// and `pubdate`.
    ///
    /// The copy itself stays a local copy (`sourceItem` is `.copy`), but its values are
    /// Calibre's: they are attributed to the sending library, so they sit beside the OPF's
    /// values from the EPUB import instead of replacing them.
    static func calibre(
        metadata: [String: CalibreJSON],
        copy: ReadingBook,
        libraryID: String,
        now: Date = Date()
    ) -> ImportedMetadata {
        let provider = calibreWirelessInstance(libraryID: libraryID)
        let calibreItem = SourceItemKey(instance: provider, item: metadata["uuid"]?.string?.lowercased() ?? copy.id.uuidString.lowercased())
        var values: [MetadataValue] = []
        func add(_ field: MetadataField, _ payload: MetadataPayload?) {
            guard let payload else { return }
            values.append(MetadataValue(field: field, value: payload, provider: provider, sourceItem: calibreItem, fetchedAt: now))
        }
        var identifiers: [ExternalIdentifier] = []
        if let uuid = metadata["uuid"]?.string, let identifier = ExternalIdentifier.normalized(.calibreUUID, uuid) {
            identifiers.append(identifier)
        }
        let isbns = [metadata["isbn"]?.string, metadata["identifiers"]?.object?["isbn"]?.string].compactMap { $0 }
        identifiers += isbns.compactMap { ExternalIdentifier.normalized(.isbn13, $0) }

        add(.language, texts(metadata["languages"]?.array?.compactMap(\.string) ?? []))
        add(.tags, texts(metadata["tags"]?.array?.compactMap(\.string) ?? []))
        add(.intro, text(metadata["comments"]?.string.map(plainText)))
        add(.series, text(metadata["series"]?.string))
        if case .number(let index) = metadata["series_index"], index.isFinite, metadata["series"]?.string?.isEmpty == false {
            add(.seriesIndex, .number(index))
        }
        add(.publisher, text(metadata["publisher"]?.string))
        add(.publishedDate, metadata["pubdate"]?.string.flatMap(isoDate).map(MetadataPayload.date))
        return ImportedMetadata(copyID: copy.id, sourceItem: .copy(copy.id), identifiers: unique(identifiers), values: values)
    }

    /// What a TXT's own header says beyond title and author: its 文案／内容简介 and 标签 line.
    /// Nil when it says neither.
    static func txt(copy: ReadingBook, metadata: TXTBookMetadata, now: Date = Date()) -> ImportedMetadata? {
        let sourceItem = SourceItemKey.copy(copy.id)
        var values: [MetadataValue] = []
        if let intro = text(metadata.intro) {
            values.append(MetadataValue(field: .intro, value: intro, provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now))
        }
        if let tags = texts(metadata.tags) {
            values.append(MetadataValue(field: .tags, value: tags, provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now))
        }
        guard !values.isEmpty else { return nil }
        return ImportedMetadata(copyID: copy.id, sourceItem: sourceItem, identifiers: [], values: values)
    }

    /// A Calibre library that sends books over the wireless connection. It has no
    /// `RemoteLibraryConnection`, so its id is Calibre's own library id, marked as wireless.
    static func calibreWirelessInstance(libraryID: String) -> SourceInstanceKey {
        SourceInstanceKey(type: .calibre, id: "wireless:\(libraryID)")
    }

    static func aozora(work: AozoraWork, copy: ReadingBook, sourceItem: SourceItemKey, now: Date = Date()) -> ImportedMetadata {
        var values = [MetadataValue(field: .language, value: .texts(["ja"]), provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now)]
        if let tags = texts([work.ndc, work.kanaStyle]) {
            values.append(MetadataValue(field: .tags, value: tags, provider: sourceItem.instance, sourceItem: sourceItem, fetchedAt: now))
        }
        return ImportedMetadata(
            copyID: copy.id,
            sourceItem: sourceItem,
            identifiers: [ExternalIdentifier.normalized(.aozoraWork, work.id)].compactMap { $0 },
            values: values
        )
    }
}

import Foundation

/// What this device held when an automatic restore began, to tell what the reader changed while
/// it downloaded. The restore replaces each store, so a change the backup does not hold would be
/// gone without a word (`BackupPayload.apply(_:bookStore:unlessEditedSince:)`).
///
/// Compared by content, item by item, and not by the stores' revisions: those also move when an
/// iCloud sync puts in what another device changed — the same change the backup brings — and when
/// a page is turned or a chapter check finds a chapter. An item stands in the way only when it
/// changed here *and* the backup holds something else for it.
struct LocalEdits: Sendable {
    /// The restore would replace something the reader changed after it began.
    struct WouldBeLost: Error {}

    /// An item's id and a hash of what the reader set in it.
    typealias Items = [String: String]

    let sourcesRevision: Int
    /// Nil when the sources changed before their file was read: what they were is not known.
    private(set) var sources: [BookSource]?
    let books: [ReadingBook]
    let rules: [ReplaceRule]
    let homeItems: Items
    let settings: Items
    private(set) var modules: Items = [:]
    private(set) var photos: Items = [:]
    /// Each book's saved position. A place never stands in the way of a restore: one read
    /// meanwhile is kept, and the rest of the backup goes in around it.
    private(set) var positions: [String: ReadingPositionSyncItem] = [:]

    /// The stores as they are in this turn of the main actor. `finishReading` adds what is read
    /// from files.
    @MainActor
    init(bookStore: BookStore?, stores: Stores = .shared) throws {
        sourcesRevision = stores.sources.mutationRevision
        books = bookStore?.syncedBooks ?? []
        rules = ReplaceRuleStore.shared.rules
        homeItems = Self.items(of: stores.home.home)
        settings = Self.items(ofSettings: try stores.settings())
    }

    /// False, for a restore that must not run, when the sources' file cannot be read.
    mutating func finishReading(stores: Stores) async throws -> Bool {
        positions = Self.savedPositions()
        guard await stores.sources.readIfNeeded() else { return false }
        sources = await stores.sources.unchangedSources(since: sourcesRevision)
        modules = try await Self.moduleItems(in: stores)
        photos = try await Self.photoItems(in: stores.home)
        return true
    }

    /// The stores a backup holds beside the shelf and the replace rules.
    struct Stores: Sendable {
        let sources: BookSourceStore
        let library: RuleModuleLibrary
        var repositories = RuleModuleRepositoryStore()
        let home: HomePageStore
        let fillOrder: MetadataFillOrderStore
        let aggregation: AggregationSettingsStore

        @MainActor static var shared: Stores {
            Stores(sources: .shared, library: .shared, home: .shared, fillOrder: .shared, aggregation: .shared)
        }

        @MainActor fileprivate func settings() throws -> WebDAVLibraryExtras.Settings {
            WebDAVLibraryExtras.Settings(fillOrder: try fillOrder.syncRecord(), aggregation: aggregation.syncItems)
        }
    }

    // MARK: Comparing

    /// Throws `WouldBeLost` when an item is not what it was at the start, and the backup has it
    /// otherwise — changed, added or deleted here.
    /// - Parameter start: nil when it is not known: anything the backup has otherwise counts.
    static func check(_ now: Items, since start: Items?, against backup: Items) throws {
        for id in Set(now.keys).union((start ?? backup).keys) where now[id] != backup[id] {
            if let start, now[id] == start[id] { continue }
            throw WouldBeLost()
        }
    }

    /// The revision of the sources the check passed for: `restoreLibrary` refuses any other.
    func checkSources(against backup: [BookSource], in store: BookSourceStore) async throws -> Int {
        let (now, revision) = await MainActor.run { (store.sources, store.mutationRevision) }
        // Hashing 50 000 sources takes seconds; nothing changed is the usual case.
        if revision != sourcesRevision {
            try Self.check(Self.items(of: now), since: sources.map(Self.items(of:)), against: Self.items(of: backup))
        }
        return revision
    }

    func checkBooks(_ now: [ReadingBook], against backup: [ReadingBook]) throws {
        try Self.check(Self.items(of: now), since: Self.items(of: books), against: Self.items(of: backup))
    }

    func checkRules(_ now: [ReplaceRule], against backup: [ReplaceRule]) throws {
        try Self.check(Self.items(of: now), since: Self.items(of: rules), against: Self.items(of: backup))
    }

    func checkModules(_ now: WebDAVLibraryExtras.Modules, against backup: WebDAVLibraryExtras.Modules) throws {
        try Self.check(Self.items(of: now), since: modules, against: Self.items(of: backup))
    }

    /// Their switches and values alone, once the backup's modules are in.
    func checkPreferences(_ now: [RuleModulePreferenceSyncItem], against backup: [RuleModulePreferenceSyncItem]) throws {
        let start = modules.filter { $0.key.hasPrefix(Self.preferencePrefix) }
        try Self.check(Self.items(of: now), since: start, against: Self.items(of: backup))
    }

    func checkHome(_ now: HomeConfigurations?, against backup: HomeConfigurations) throws {
        try Self.check(Self.items(of: now), since: homeItems, against: Self.items(of: backup))
    }

    func checkPhotos(against backup: WebDAVLibraryExtras.Photos, in home: HomePageStore) async throws {
        try Self.check(await Self.photoItems(in: home), since: photos, against: Self.items(of: backup))
    }

    @MainActor
    func checkSettings(against backup: WebDAVLibraryExtras.Settings, in stores: Stores) throws {
        var held = Self.items(ofSettings: backup)
        let now = Self.items(ofSettings: try stores.settings())
        // A part the backup does not have is left as it is here (`restoreSettings`).
        if backup.fillOrder == nil { held[Self.fillOrderID] = now[Self.fillOrderID] }
        if backup.aggregation == nil {
            for (id, hash) in now where id != Self.fillOrderID { held[id] = hash }
        }
        try Self.check(now, since: settings, against: held)
    }

    // MARK: Places

    /// `backup` with this device's place in each book read since the start.
    func keepingPlaces(of now: [ReadingBook], in backup: [ReadingBook]) -> [ReadingBook] {
        let before = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let held = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return backup.map { book in
            guard let mine = held[book.id], let start = before[book.id], !mine.isAtPlace(of: start) else { return book }
            var kept = book
            kept.currentPosition = mine.currentPosition
            kept.lastOpenedDate = mine.lastOpenedDate
            kept.mangaChapterIndex = mine.mangaChapterIndex
            kept.mangaPage = mine.mangaPage
            kept.audioChapterIndex = mine.audioChapterIndex
            kept.audioTimeSeconds = mine.audioTimeSeconds
            return kept
        }
    }

    /// The backup's positions, without those of the books read since the start.
    func withoutPlacesMoved(_ backup: [ReadingPositionSyncItem]) -> [ReadingPositionSyncItem] {
        withoutPlacesMoved(backup, now: Self.savedPositions())
    }

    func withoutPlacesMoved(_ backup: [ReadingPositionSyncItem],
                            now: [String: ReadingPositionSyncItem]) -> [ReadingPositionSyncItem] {
        backup.filter { now[$0.bookId] == positions[$0.bookId] }
    }

    private static func savedPositions() -> [String: ReadingPositionSyncItem] {
        Dictionary(JSONFileReadingPositionStore().syncItems().map { ($0.item.bookId, $0.item) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Items

    private static func hash(_ value: some Encodable) -> String { ICloudSyncManager.stableHash(value) }

    private static func items<T>(_ values: [T], id: (T) -> String, hash: (T) -> String) -> Items {
        Dictionary(values.map { (id($0), hash($0)) }, uniquingKeysWith: { first, _ in first })
    }

    static func items(of sources: [BookSource]) -> Items {
        items(sources, id: { $0.id.uuidString }, hash: hash)
    }

    static func items(of rules: [ReplaceRule]) -> Items {
        items(rules, id: \.id, hash: hash)
    }

    /// The shelf, without what reading and the app itself change: the place, when it was opened,
    /// and what a chapter check or an open finds. The versions kept beside it are not looked at:
    /// changing to one changes the shelf.
    static func items(of books: [ReadingBook]) -> Items {
        items(books.filter(\.isInBookshelf), id: { $0.id.uuidString }, hash: { book in
            var set = book.hashedForSync()
            set.currentPosition = 0
            set.lastOpenedDate = nil
            set.mangaChapterIndex = 0
            set.mangaPage = 0
            set.audioChapterIndex = 0
            set.audioTimeSeconds = 0
            set.runtimeVariables = nil
            set.tocURL = nil
            set.coverUrl = nil
            // The reader's own picture has no other mark of which one it is.
            if !set.hasCustomCover { set.coverImagePath = nil }
            set.originalCoverImagePath = nil
            return hash(set)
        })
    }

    /// A module that follows an address is only its id: what it holds is the address's, and
    /// changes without the reader.
    static func items(of backup: WebDAVLibraryExtras.Modules) -> Items {
        items(backup.modules, id: { "module/\($0.id)" }, hash: { $0.subscriptionURL.map(hash) ?? hash($0) })
            .merging(items(of: backup.preferences)) { first, _ in first }
            .merging(items(backup.repositories, id: { "repository/\($0.url.absoluteString)" }, hash: { hash($0.url) })) { first, _ in first }
    }

    private static let preferencePrefix = "preference/"

    private static func items(of preferences: [RuleModulePreferenceSyncItem]) -> Items {
        items(preferences, id: { preferencePrefix + $0.id }, hash: { hash($0.settings) })
    }

    private static func moduleItems(in stores: Stores) async throws -> Items {
        items(of: try await WebDAVLibraryExtras.modules(library: stores.library, repositories: stores.repositories))
    }

    /// 預設 counts only once the reader has changed it: the app makes it and moves it along.
    static func items(of home: HomeConfigurations?) -> Items {
        guard let home else { return [:] }
        var found = items(home.configurations, id: { "configuration/\($0.id.rawValue)" }, hash: hash)
        if home.defaultsUntouched != true { found["defaults"] = hash(home.sections) }
        if home.defaultsDeleted { found["defaultsDeleted"] = "" }
        if let selected = home.selected { found["selected"] = selected.rawValue }
        let order = home.listings.map(\.id.rawValue)
        if order.count > 1 { found["order"] = hash(order) }
        return found
    }

    private static func photoItems(in home: HomePageStore) async throws -> Items {
        guard let scope = await home.photoNames else { return [:] }
        let (configurationPhotos, cardPhotos) = await (home.photos, home.cardPhotos)
        return try items(configurationPhotos.storedPhotos(named: scope.configurations), id: { photoID(.configuration, $0.name) }, hash: \.contentHash)
            .merging(items(cardPhotos.storedPhotos(named: scope.cards), id: { photoID(.card, $0.name) }, hash: \.contentHash)) { first, _ in first }
    }

    static func items(of backup: WebDAVLibraryExtras.Photos) -> Items {
        items(backup.photos, id: { photoID($0.kind, $0.name) }, hash: { HomePhotoSyncItem.contentHash(of: $0.data) })
    }

    private static func photoID(_ kind: HomePhotoSyncItem.Kind, _ name: String) -> String { "\(kind.rawValue)/\(name)" }

    private static let fillOrderID = "fillOrder"

    static func items(ofSettings settings: WebDAVLibraryExtras.Settings) -> Items {
        var found = items(settings.aggregation ?? [], id: { "aggregation/\($0.id)" }, hash: hash)
        if let order = settings.fillOrder { found[fillOrderID] = hash(order) }
        return found
    }
}

private extension ReadingBook {
    func isAtPlace(of other: ReadingBook) -> Bool {
        (currentPosition, mangaChapterIndex, mangaPage, audioChapterIndex, audioTimeSeconds)
            == (other.currentPosition, other.mangaChapterIndex, other.mangaPage, other.audioChapterIndex, other.audioTimeSeconds)
    }
}

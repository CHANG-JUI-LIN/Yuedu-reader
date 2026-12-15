import Combine
import Foundation

/// Completes imports that the Share Extension can only *queue*.
///
/// The Share Extension (`ShareViewController`) runs in its own process and
/// cannot touch app stores directly, so it writes payloads into the App Group:
///   - `shared_import_items_queue` — generic file / remote URL payload metadata
///   - `shared_import_payloads/` — large shared files copied by the extension
///
/// Legacy queues are still drained for users who queued data before upgrading:
///   - `shared_book_sources_queue` — raw Legado book-source JSON `Data` blobs
///   - `shared_source_urls_queue`  — book-source URL strings
///
/// Call `bind(bookStore:)` before draining so local books can be imported into
/// the same `BookStore` instance the UI uses. Call `drain()` on launch and
/// whenever the app returns to the foreground.
@MainActor
final class SharedImportQueueDrainer: ObservableObject {
    static let shared = SharedImportQueueDrainer()

    nonisolated static let appGroupID = "group.com.zhangruilin.yuedureader"
    nonisolated static let payloadQueueKey = "shared_import_items_queue"
    nonisolated static let payloadDirectoryName = "shared_import_payloads"
    nonisolated static let bookSourcesQueueKey = "shared_book_sources_queue"
    nonisolated static let sourceURLsQueueKey = "shared_source_urls_queue"

    /// Result of the most recent non-empty drain, for surfacing user feedback.
    struct Outcome: Equatable {
        var importedCount: Int
        var failureCount: Int
        var importedBookCount = 0
        var importedBookSourceCount = 0
        var importedRSSCount = 0
        var importedReplaceRuleCount = 0
        var bookToOpen: UUID?
        /// Why each failed item failed, as the Files importer lists it: `name: reason`, or
        /// the reason alone for an item that arrived without a name.
        var failures: [String] = []

        mutating func record(_ result: ImportResult) {
            importedCount += result.count
            switch result.category {
            case .book:
                importedBookCount += result.count
                if let bookID = result.bookID { bookToOpen = bookID }
            case .bookSource:
                importedBookSourceCount += result.count
            case .rss:
                importedRSSCount += result.count
            case .replaceRule:
                importedReplaceRuleCount += result.count
            case .customization, .ttsSource:
                break // The presented import flow reports its own applied result.
            }
        }

        mutating func recordFailure(_ error: Error, item: String?) {
            failureCount += 1
            let reason = error.localizedDescription
            failures.append(item.map { $0.isEmpty ? reason : "\($0): \(reason)" } ?? reason)
        }
    }

    enum StorageKind: String, Codable, Equatable {
        case file
        case remoteURL
    }

    struct QueuedPayload: Codable, Equatable {
        var id: String
        var storageKind: StorageKind
        var relativePath: String?
        var remoteURLString: String?
        var suggestedFilename: String?
        var typeIdentifier: String?
        var createdAt: Date

        init(
            id: String = UUID().uuidString,
            storageKind: StorageKind,
            relativePath: String? = nil,
            remoteURLString: String? = nil,
            suggestedFilename: String? = nil,
            typeIdentifier: String? = nil,
            createdAt: Date = Date()
        ) {
            self.id = id
            self.storageKind = storageKind
            self.relativePath = relativePath
            self.remoteURLString = remoteURLString
            self.suggestedFilename = suggestedFilename
            self.typeIdentifier = typeIdentifier
            self.createdAt = createdAt
        }
    }

    enum ImportCategory: Equatable {
        case book
        case bookSource
        case rss
        case replaceRule
        case customization
        case ttsSource
    }

    struct ImportResult: Equatable {
        var count: Int
        var category: ImportCategory
        var bookID: UUID?
    }

    enum ImportError: LocalizedError, DiagnosableError {
        case missingPayloadDirectory
        case missingQueuedFile(String)
        case missingBookStore
        case invalidRemoteURL(String)
        case unsupportedPayload(String)

        var errorDescription: String? {
            switch self {
            case .missingPayloadDirectory, .missingQueuedFile: localized("找不到分享過來的檔案")
            case .missingBookStore: localized("書架還沒準備好，請再分享一次")
            case .invalidRemoteURL: localized("分享過來的網址無效")
            case .unsupportedPayload: localized("不支援這種檔案格式")
            }
        }

        var diagnosticDescription: String {
            switch self {
            case .missingPayloadDirectory:
                return "App Group import directory is unavailable"
            case .missingQueuedFile(let path):
                return "Queued shared file is missing: \(path)"
            case .missingBookStore:
                return "BookStore is not bound before draining shared imports"
            case .invalidRemoteURL(let url):
                return "Invalid shared URL: \(url)"
            case .unsupportedPayload(let name):
                return "Unsupported shared import payload: \(name)"
            }
        }
    }

    /// Set after a drain that processed at least one queued item. The UI observes
    /// this to show an alert, then resets it to `nil` after dismissal.
    @Published var lastOutcome: Outcome?

    struct ReaderRequest: Identifiable, Equatable {
        let id = UUID()
        let bookID: UUID
    }
    @Published private(set) var readerRequest: ReaderRequest?
    @Published private(set) var activeImportCount = 0
    private var openingURLs: Set<URL> = []
    @Published private(set) var customizationRequests: [SharedCustomizationDocument] = []

    var customizationRequest: SharedCustomizationDocument? { customizationRequests.first }

    func didPresentCustomization(requestID: UUID) {
        customizationRequests.removeAll { $0.id == requestID }
    }

    /// Keeps the bottom 匯入中 indicator up while a shared customization file is read —
    /// the stretch between Open In and the first question asked about it, during which
    /// nothing else is on screen.
    func trackingCustomizationRead<Value>(_ read: () async throws -> Value) async rethrows -> Value {
        activeImportCount += 1
        defer { activeImportCount -= 1 }
        return try await read()
    }

    /// A shared book-source pack that has been parsed but not written: it waits for the user
    /// to review it in the import confirmation list, exactly as a shared customization file
    /// waits for its own sheet. Handing the app a file is a request to import, not permission
    /// to overwrite whatever it happens to collide with.
    struct BookSourceReviewRequest: Identifiable {
        let id = UUID()
        let sources: [BookSource]
    }

    @Published private(set) var bookSourceReviewRequests: [BookSourceReviewRequest] = []

    var bookSourceReviewRequest: BookSourceReviewRequest? { bookSourceReviewRequests.first }

    func didPresentBookSourceReview(requestID: UUID) {
        bookSourceReviewRequests.removeAll { $0.id == requestID }
    }

    /// A shared 語音源 (Legado HttpTTS) pack, parsed and waiting for the same confirmation
    /// list 語音源設定's own import opens (FB-325).
    @Published private(set) var ttsSourceReviewRequests: [PendingTTSSourceReview] = []

    var ttsSourceReviewRequest: PendingTTSSourceReview? { ttsSourceReviewRequests.first }

    func didPresentTTSSourceReview(requestID: UUID) {
        ttsSourceReviewRequests.removeAll { $0.id == requestID }
    }

    func didPresentReader(requestID: UUID) {
        if readerRequest?.id == requestID { readerRequest = nil }
    }

    /// Document handoff arrives in the main app, including on a cold launch.
    /// Keep provider access alive through the durable import; never move/delete
    /// the provider's original file. The queue and Open In share classification.
    ///
    /// The app opens in place only a file a provider holds, as the Files app's. Any other app
    /// that hands a file over — AirDrop, Mail, a chat app — gets it copied into
    /// `Documents/Inbox`, and that copy is the app's to delete: it goes once its import is
    /// over, whatever the outcome. Every importer copies what it keeps.
    @discardableResult
    func openFile(_ url: URL) async -> Outcome {
        guard url.isFileURL, openingURLs.insert(url).inserted else {
            return Outcome(importedCount: 0, failureCount: 0)
        }
        activeImportCount += 1
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            openingURLs.remove(url)
            activeImportCount -= 1
        }
        var outcome = Outcome(importedCount: 0, failureCount: 0)
        do {
            outcome.record(try await importFilePayload(url, suggestedFilename: url.lastPathComponent))
        } catch {
            outcome.recordFailure(error, item: url.lastPathComponent)
            AppLogger.error("Document import failed", error: error)
        }
        if url.resolvingSymlinksInPath().deletingLastPathComponent().path == openInInboxPath {
            removeOpenInCopy(url)
        }
        publish(outcome)
        return outcome
    }

    /// Deletes what Open In left in `Documents/Inbox`, except a copy still being imported.
    ///
    /// `openFile` deletes its own copy; this is for the rest. Builds before it deleted none,
    /// so every book handed over was kept twice, in a folder the Files app shows; and an
    /// import the system ends by terminating the app never reaches its own deletion. Run as
    /// the app goes to the background, never at the end of an import: the system copies a
    /// file in before `openFile` registers it, so a sweep then could take a copy whose import
    /// has not started. By the background, every delivered copy is in `openingURLs` or done.
    func removeOpenInCopies() {
        let copies: [URL]
        do {
            copies = try FileManager.default.contentsOfDirectory(at: openInInboxURL, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return // Nothing has been handed over since the app was installed.
        } catch {
            AppLogger.error("Open In inbox could not be listed", error: error)
            return
        }
        // A delivered URL can spell the container /private/var where the listing says /var.
        let importing = Set(openingURLs.map { $0.resolvingSymlinksInPath().path })
        for copy in copies where !importing.contains(copy.resolvingSymlinksInPath().path) {
            removeOpenInCopy(copy)
        }
    }

    private var openInInboxPath: String { openInInboxURL.resolvingSymlinksInPath().path }

    private func removeOpenInCopy(_ copy: URL) {
        do {
            try FileManager.default.removeItem(at: copy)
        } catch {
            AppLogger.error("Open In copy could not be removed", error: error,
                            context: ["file": copy.lastPathComponent])
        }
    }

    private func publish(_ outcome: Outcome) {
        guard outcome.importedCount > 0 || outcome.failureCount > 0 else { return }
        if let bookID = outcome.bookToOpen {
            readerRequest = ReaderRequest(bookID: bookID)
        }
        // Successful book imports open the reader without an extra confirmation.
        // Source/RSS/rule imports and failures still receive their normal result.
        lastOutcome = outcome.bookToOpen != nil && outcome.failureCount == 0
            && outcome.importedCount == outcome.importedBookCount ? nil : outcome
    }

    private let defaults: UserDefaults?
    private let payloadDirectoryURL: URL?
    private let openInInboxURL: URL
    /// Injected only by tests that want the write to happen inline. Production leaves it
    /// `nil` so a shared pack goes through the confirmation list instead.
    private let importDataOverride: ((Data) throws -> Int)?
    private let fetchURL: (URL) async throws -> Data
    private let importBookFileOverride: ((URL) async throws -> Int)?
    private let importOPMLData: (Data) throws -> Int
    private let importLegadoRSSData: (Data) throws -> Int
    private let importReplaceRuleData: (Data) throws -> Int
    private weak var bookStore: BookStore?
    private var isDraining = false

    init(
        defaults: UserDefaults? = UserDefaults(suiteName: SharedImportQueueDrainer.appGroupID),
        payloadDirectoryURL: URL? = SharedImportQueueDrainer.defaultPayloadDirectoryURL(),
        openInInboxURL: URL = SharedImportQueueDrainer.defaultOpenInInboxURL(),
        importData: ((Data) throws -> Int)? = nil,
        fetchURL: @escaping (URL) async throws -> Data = {
            try await URLSession.trusting.data(from: $0).0
        },
        importBookFile: ((URL) async throws -> Int)? = nil,
        importOPMLData: @escaping (Data) throws -> Int = { data in
            let sources = try RSSOPMLParser.parse(data: data)
            return RSSStore.shared.addSourcesReturningAdded(sources).count
        },
        importLegadoRSSData: @escaping (Data) throws -> Int = { data in
            let sources = try LegadoSourceJSONParser.parse(data: data)
            return RSSStore.shared.addSourcesReturningAdded(sources).count
        },
        importReplaceRuleData: @escaping (Data) throws -> Int = {
            try ReplaceRuleStore.shared.importFromLegadoData($0)
        }
    ) {
        self.defaults = defaults
        self.payloadDirectoryURL = payloadDirectoryURL
        self.openInInboxURL = openInInboxURL
        self.importDataOverride = importData
        self.fetchURL = fetchURL
        self.importBookFileOverride = importBookFile
        self.importOPMLData = importOPMLData
        self.importLegadoRSSData = importLegadoRSSData
        self.importReplaceRuleData = importReplaceRuleData
    }

    nonisolated static func defaultPayloadDirectoryURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(payloadDirectoryName, isDirectory: true)
    }

    /// Where the system puts its copy of a file Open In could not open in place.
    nonisolated static func defaultOpenInInboxURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    func bind(bookStore: BookStore) {
        self.bookStore = bookStore
    }

    /// Drain all known queues. Safe to call repeatedly; queues are cleared as
    /// they're read, and a re-entrancy guard prevents overlapping runs.
    @discardableResult
    func drain() async -> Outcome {
        guard let defaults, !isDraining else {
            return Outcome(importedCount: 0, failureCount: 0)
        }
        isDraining = true
        activeImportCount += 1
        defer {
            isDraining = false
            activeImportCount -= 1
        }

        var outcome = Outcome(importedCount: 0, failureCount: 0)

        await drainGenericPayloadQueue(defaults: defaults, outcome: &outcome)
        await drainLegacyBookSourceDataQueue(defaults: defaults, outcome: &outcome)
        await drainLegacyBookSourceURLQueue(defaults: defaults, outcome: &outcome)

        publish(outcome)
        return outcome
    }

    private func drainGenericPayloadQueue(defaults: UserDefaults, outcome: inout Outcome) async {
        guard let queue = defaults.array(forKey: Self.payloadQueueKey) as? [Data],
              !queue.isEmpty else { return }

        defaults.removeObject(forKey: Self.payloadQueueKey)
        let decoder = JSONDecoder()
        for encoded in queue {
            var item: String?
            do {
                let payload = try decoder.decode(QueuedPayload.self, from: encoded)
                item = payload.suggestedFilename ?? payload.remoteURLString
                let result = try await importQueuedPayload(payload)
                outcome.record(result)
            } catch {
                outcome.recordFailure(error, item: item)
                AppLogger.error("Shared payload import failed", error: error)
            }
        }
    }

    private func drainLegacyBookSourceDataQueue(defaults: UserDefaults, outcome: inout Outcome) async {
        guard let jsonQueue = defaults.array(forKey: Self.bookSourcesQueueKey) as? [Data],
              !jsonQueue.isEmpty else { return }

        defaults.removeObject(forKey: Self.bookSourcesQueueKey)
        for data in jsonQueue {
            do {
                outcome.record(
                    .init(
                        count: try importBookSources(data, fileExtension: "json"),
                        category: .bookSource
                    )
                )
            } catch {
                outcome.recordFailure(error, item: nil)
                AppLogger.error("Shared book-source JSON import failed", error: error)
            }
        }
    }

    private func drainLegacyBookSourceURLQueue(defaults: UserDefaults, outcome: inout Outcome) async {
        guard let urlQueue = defaults.array(forKey: Self.sourceURLsQueueKey) as? [String],
              !urlQueue.isEmpty else { return }

        defaults.removeObject(forKey: Self.sourceURLsQueueKey)
        for urlString in urlQueue {
            guard let url = URL(string: urlString) else {
                outcome.recordFailure(ImportError.invalidRemoteURL(urlString), item: nil)
                continue
            }
            do {
                let data = try await fetchURL(url)
                outcome.record(
                    .init(
                        count: try importBookSources(data, fileExtension: "json"),
                        category: .bookSource
                    )
                )
            } catch {
                outcome.recordFailure(error, item: urlString)
                AppLogger.network(
                    "Shared book-source URL import failed",
                    error: error,
                    context: ["url": urlString]
                )
            }
        }
    }

    private func importQueuedPayload(_ payload: QueuedPayload) async throws -> ImportResult {
        switch payload.storageKind {
        case .file:
            guard let fileURL = queuedFileURL(for: payload) else {
                throw ImportError.missingPayloadDirectory
            }
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw ImportError.missingQueuedFile(fileURL.path)
            }
            defer { Self.removeStagedItem(at: fileURL) }
            return try await importFilePayload(fileURL, suggestedFilename: payload.suggestedFilename)

        case .remoteURL:
            guard let rawURL = payload.remoteURLString,
                  let url = URL(string: rawURL) else {
                throw ImportError.invalidRemoteURL(payload.remoteURLString ?? "")
            }
            let data = try await fetchURL(url)
            return try await importDataPayload(
                data,
                fileExtension: url.pathExtension,
                suggestedFilename: url.lastPathComponent
            )
        }
    }

    private func queuedFileURL(for payload: QueuedPayload) -> URL? {
        guard let payloadDirectoryURL,
              let relativePath = payload.relativePath else { return nil }
        return payloadDirectoryURL.appendingPathComponent(relativePath)
    }

    private func importFilePayload(_ url: URL, suggestedFilename: String?) async throws -> ImportResult {
        let fileExtension = effectiveFileExtension(for: url, suggestedFilename: suggestedFilename)
        let contents = try await Self.readFilePayload(
            url,
            fileExtension: fileExtension,
            suggestedFilename: suggestedFilename
        )

        switch contents {
        case .customization(let data, let kind):
            customizationRequests.append(.init(data: data, kind: kind))
            return .init(count: 0, category: .customization)
        case .bookSource(let data, let ext):
            return .init(count: try importBookSources(data, fileExtension: ext), category: .bookSource)
        case .rssOPML(let data):
            return .init(count: try importOPMLData(data), category: .rss)
        case .rssLegadoJSON(let data):
            return .init(count: try importLegadoRSSData(data), category: .rss)
        case .replaceRules(let data):
            return .init(count: try importReplaceRuleData(data), category: .replaceRule)
        case .ttsSources(let data):
            return try importTTSSources(data)
        case .localBook(let staged):
            guard let staged else {
                return try await importBookFile(url)
            }
            defer { Self.removeStagedItem(at: staged.deletingLastPathComponent()) }
            return try await importBookFile(staged)
        }
    }

    /// What a shared file turned out to hold, with the bytes its importer needs already read.
    private enum FilePayloadContents: Sendable {
        case customization(Data, SharedCustomizationKind)
        case bookSource(Data, fileExtension: String)
        case rssOPML(Data)
        case rssLegadoJSON(Data)
        case replaceRules(Data)
        case ttsSources(Data)
        /// The copy under the shared name, when the file on disk is named something else.
        case localBook(staged: URL?)
    }

    /// Every read of a shared file — the classifier's sample, the whole payload, the copy
    /// that restages a book — off the main actor. A file the Files app hands over can live
    /// in a file provider that has not downloaded it; reading it then blocks until the
    /// download ends, and on the main thread that outlasted the scene-update watchdog
    /// (Crashlytics e592cad9, 10 s). The caller keeps the security scope open across this.
    @concurrent
    private nonisolated static func readFilePayload(
        _ url: URL,
        fileExtension: String,
        suggestedFilename: String?
    ) async throws -> FilePayloadContents {
        let classification = try SharedImportPayloadClassifier.classify(
            fileURL: url,
            fileExtension: fileExtension,
            suggestedFilename: suggestedFilename
        )
        switch classification {
        case .customization(let kind):
            return .customization(try Data(contentsOf: url), kind)
        case .bookSource(let ext):
            return .bookSource(try BookSourceStore.importData(contentsOf: url), fileExtension: ext)
        case .rssOPML:
            return .rssOPML(try Data(contentsOf: url))
        case .rssLegadoJSON:
            return .rssLegadoJSON(try Data(contentsOf: url))
        case .replaceRules:
            return .replaceRules(try Data(contentsOf: url))
        case .ttsSources:
            return .ttsSources(try BookSourceStore.importData(contentsOf: url))
        case .localBook(let ext):
            let name = SharedImportPayloadClassifier.stagedFilename(
                suggestedFilename: suggestedFilename ?? url.lastPathComponent,
                fileExtension: ext
            )
            return .localBook(staged: try restagedIfRenamed(url, suggestedFilename: name))
        }
    }

    private func importDataPayload(
        _ data: Data,
        fileExtension: String,
        suggestedFilename: String?
    ) async throws -> ImportResult {
        let classification = try SharedImportPayloadClassifier.classify(
            data: data,
            fileExtension: fileExtension,
            suggestedFilename: suggestedFilename
        )

        switch classification {
        case .customization(let kind):
            customizationRequests.append(.init(data: data, kind: kind))
            return .init(count: 0, category: .customization)
        case .bookSource(let ext):
            return .init(count: try importBookSources(data, fileExtension: ext), category: .bookSource)
        case .rssOPML:
            return .init(count: try importOPMLData(data), category: .rss)
        case .rssLegadoJSON:
            return .init(count: try importLegadoRSSData(data), category: .rss)
        case .replaceRules:
            return .init(count: try importReplaceRuleData(data), category: .replaceRule)
        case .ttsSources:
            return try importTTSSources(data)
        case .localBook(let ext):
            let tempURL = try writeTemporaryPayload(
                data,
                fileExtension: ext,
                suggestedFilename: suggestedFilename
            )
            defer { Self.removeStagedItem(at: tempURL.deletingLastPathComponent()) }
            return try await importBookFile(tempURL)
        }
    }

    private func importBookSources(_ data: Data, fileExtension: String) throws -> Int {
        if let importDataOverride, fileExtension.lowercased() == "json" {
            return try importDataOverride(data)
        }
        // Parse now so a malformed pack still fails here and is reported as a failure, then
        // hand the result to the confirmation list. Returning 0 keeps this out of the
        // "成功匯入 N 個項目" tally — nothing has been written yet — and `publish` skips the
        // alert entirely when a drain carried nothing but sources to review.
        let sources = try BookSourceStore.shared.parseForImport(
            data: data,
            fileExtension: fileExtension
        )
        bookSourceReviewRequests.append(BookSourceReviewRequest(sources: sources))
        return 0
    }

    /// Parsed with the parser 語音源設定's import uses, then held for the review; nothing is
    /// written, so like a book-source pack it counts 0 until the reader confirms.
    private func importTTSSources(_ data: Data) throws -> ImportResult {
        let sources = try TTSSourceJSONParser.parse(data: data)
        ttsSourceReviewRequests.append(PendingTTSSourceReview(sources: sources))
        return .init(count: 0, category: .ttsSource)
    }

    private func importBookFile(_ url: URL) async throws -> ImportResult {
        if let importBookFileOverride {
            return .init(count: try await importBookFileOverride(url), category: .book)
        }
        guard let bookStore else { throw ImportError.missingBookStore }
        let book = try await LocalBookImportService.importBook(at: url, store: bookStore)
        return .init(count: 1, category: .book, bookID: book.id)
    }

    private func effectiveFileExtension(for url: URL, suggestedFilename: String?) -> String {
        if let suggestedFilename {
            let suggestedExt = (suggestedFilename as NSString).pathExtension.lowercased()
            if !suggestedExt.isEmpty { return suggestedExt }
        }
        return url.pathExtension.lowercased()
    }

    /// Stage a shared payload under the name it arrived with.
    ///
    /// The local-book importers fall back to the *file's name* when the document
    /// carries no title of its own, so writing the payload as `<UUID>.pdf` put a
    /// UUID on the shelf instead of the shared file's name. Each payload gets its
    /// own directory so the real name can be used verbatim.
    /// Removes a queued file or a staging directory once its import is over. One already gone
    /// is fine; one that stays behind keeps a whole book in the app's storage, so it is logged.
    private nonisolated static func removeStagedItem(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            AppLogger.error("Shared import left a staged item behind", error: error, context: [
                "item": url.lastPathComponent,
            ])
        }
    }

    private func writeTemporaryPayload(
        _ data: Data,
        fileExtension: String,
        suggestedFilename: String?
    ) throws -> URL {
        let ext = SharedImportPayloadClassifier.normalizedLocalBookExtension(
            fileExtension,
            suggestedFilename: suggestedFilename
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let name = SharedImportPayloadClassifier.stagedFilename(
            suggestedFilename: suggestedFilename,
            fileExtension: ext
        )
        let tempURL = directory.appendingPathComponent(name)
        try data.write(to: tempURL, options: .atomic)
        return tempURL
    }

    /// Re-stage a queued file whose on-disk name isn't the name it was shared with,
    /// for the same reason `writeTemporaryPayload` keeps the suggested name.
    private nonisolated static func restagedIfRenamed(_ url: URL, suggestedFilename: String?) throws -> URL? {
        guard let suggestedFilename, !suggestedFilename.isEmpty,
              suggestedFilename != url.lastPathComponent else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(suggestedFilename)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            AppLogger.error("Shared import could not restage \(suggestedFilename)", error: error)
            Self.removeStagedItem(at: directory)
            throw error
        }
    }
}

enum SharedImportPayloadClassification: Equatable {
    case customization(SharedCustomizationKind)
    case bookSource(fileExtension: String)
    case rssOPML
    case rssLegadoJSON
    case replaceRules
    /// A Legado HttpTTS (語音源) pack.
    case ttsSources
    case localBook(fileExtension: String)
}

enum SharedImportPayloadClassifier {
    private static let directLocalBookExtensions = LocalBookImportService.supportedExtensions
        .subtracting(textLocalBookExtensions)

    private static let textLocalBookExtensions = Set([
        "txt", "md", "markdown", "json"
    ])

    static func classify(
        fileURL: URL,
        fileExtension: String,
        suggestedFilename: String?
    ) throws -> SharedImportPayloadClassification {
        let ext = normalizedExtension(fileExtension, suggestedFilename: suggestedFilename)
        if ext == "yuedustyle" { return .customization(.nativePackage) }
        if ext == "qitheme" || ext == "red" { return .customization(.qiTheme) }
        if ext == "qihighlight" { return .customization(.highlightPack) }

        if directLocalBookExtensions.contains(ext) {
            return .localBook(fileExtension: ext)
        }

        if ["yds", "mrs"].contains(ext) {
            return .bookSource(fileExtension: ext)
        }

        let sample = try readSample(from: fileURL)
        // A shared link's URL often has no extension; a Kindle book says what it is at
        // offset 60. Which of its two formats it holds is read again at import.
        if MOBIFile.isMOBI(sample) {
            return .localBook(fileExtension: "mobi")
        }
        if ext == "opml" || looksLikeOPML(sample) {
            return .rssOPML
        }
        if ext == "xml", looksLikeXML(sample) {
            return .rssOPML
        }

        if ext == "json" || looksLikeJSON(sample) {
            // Read under the import size limit: no JSON this classifies is legitimately
            // larger, and reading a 2.4 GB one whole is how an import aborted the app.
            let data = try BookSourceStore.importData(contentsOf: fileURL)
            return try classify(data: data, fileExtension: ext, suggestedFilename: suggestedFilename)
        }

        if textLocalBookExtensions.contains(ext) || looksLikeText(sample) {
            return .localBook(fileExtension: normalizedLocalBookExtension(ext, suggestedFilename: suggestedFilename))
        }

        throw SharedImportQueueDrainer.ImportError.unsupportedPayload(fileURL.lastPathComponent)
    }

    static func classify(
        data: Data,
        fileExtension: String,
        suggestedFilename: String?
    ) throws -> SharedImportPayloadClassification {
        let ext = normalizedExtension(fileExtension, suggestedFilename: suggestedFilename)
        if ext == "yuedustyle" { return .customization(.nativePackage) }
        if ext == "qitheme" || ext == "red" { return .customization(.qiTheme) }
        if ext == "qihighlight" { return .customization(.highlightPack) }

        if ["yds", "mrs"].contains(ext) {
            return .bookSource(fileExtension: ext)
        }

        if MOBIFile.isMOBI(data) {
            return .localBook(fileExtension: "mobi")
        }

        if ext == "opml" || looksLikeOPML(data) {
            return .rssOPML
        }

        if ext == "xml", looksLikeXML(data) {
            return .rssOPML
        }

        if ext == "json" || looksLikeJSON(data) {
            let root: Any
            do {
                root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            } catch {
                if textLocalBookExtensions.contains(ext) || looksLikeText(data) {
                    let fallbackExt = ext == "json"
                        ? "txt"
                        : normalizedLocalBookExtension(ext, suggestedFilename: suggestedFilename)
                    return .localBook(fileExtension: fallbackExt)
                }
                throw error
            }
            if SharedCustomizationKind.isAppearanceJSON(root) {
                return .customization(.appearanceJSON)
            }
            if looksLikeBookSourceRoot(root) {
                return .bookSource(fileExtension: ext.isEmpty ? "json" : ext)
            }
            if looksLikeRSSRoot(root) {
                return .rssLegadoJSON
            }
            if looksLikeReplaceRuleRoot(root) {
                return .replaceRules
            }
            // Last of the source kinds: `TTSSourceJSONParser` also reads `sourceUrl` /
            // `sourceName`, so an RSS pack would parse as 語音源 if this came first (FB-325).
            if looksLikeHttpTTSRoot(root), try holdsTTSSources(data) {
                return .ttsSources
            }
            return .localBook(fileExtension: "json")
        }

        if directLocalBookExtensions.contains(ext) || textLocalBookExtensions.contains(ext) || looksLikeText(data) {
            return .localBook(fileExtension: normalizedLocalBookExtension(ext, suggestedFilename: suggestedFilename))
        }

        throw SharedImportQueueDrainer.ImportError.unsupportedPayload(suggestedFilename ?? ext)
    }

    /// The name a shared book payload should be staged under: the name it arrived
    /// with when there is one (that's what becomes the book's title for documents
    /// with no title of their own), otherwise a generated one.
    static func stagedFilename(suggestedFilename: String?, fileExtension: String) -> String {
        let trimmed = (suggestedFilename ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return "\(UUID().uuidString).\(fileExtension)"
        }
        let existingExtension = (trimmed as NSString).pathExtension
        if existingExtension.lowercased() == fileExtension.lowercased() { return trimmed }
        let stem = existingExtension.isEmpty ? trimmed : (trimmed as NSString).deletingPathExtension
        return "\(stem).\(fileExtension)"
    }

    static func normalizedLocalBookExtension(_ ext: String, suggestedFilename: String?) -> String {
        let normalized = normalizedExtension(ext, suggestedFilename: suggestedFilename)
        if normalized == "markdown" { return "markdown" }
        if normalized.isEmpty { return "txt" }
        return LocalBookImportService.supportedExtensions.contains(normalized) ? normalized : "txt"
    }

    private static func normalizedExtension(_ ext: String, suggestedFilename: String?) -> String {
        let lower = ext.lowercased()
        if !lower.isEmpty { return lower }
        if let suggestedFilename {
            let suggestedExt = (suggestedFilename as NSString).pathExtension.lowercased()
            if !suggestedExt.isEmpty { return suggestedExt }
        }
        return ""
    }

    private static func readSample(from url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        // convention-allow: silent-try closing a read-only handle after the read has nothing left to lose
        defer { try? handle.close() }
        return try handle.read(upToCount: 4096) ?? Data()
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        guard let byte = data.first(where: { ![9, 10, 13, 32].contains($0) }) else {
            return false
        }
        return byte == 0x7B || byte == 0x5B
    }

    private static func looksLikeXML(_ data: Data) -> Bool {
        guard let string = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() else { return false }
        return string.hasPrefix("<")
    }

    private static func looksLikeOPML(_ data: Data) -> Bool {
        guard let string = String(data: data.prefix(2048), encoding: .utf8)?
            .lowercased() else { return false }
        return string.contains("<opml")
    }

    private static func looksLikeText(_ data: Data) -> Bool {
        if data.isEmpty { return true }
        if data.contains(0) { return false }
        let printableCount = data.reduce(0) { partial, byte in
            if byte == 9 || byte == 10 || byte == 13 { return partial + 1 }
            if (32...126).contains(byte) { return partial + 1 }
            if byte >= 0x80 { return partial + 1 }
            return partial
        }
        return Double(printableCount) / Double(data.count) > 0.85
    }

    private static func looksLikeBookSourceRoot(_ root: Any) -> Bool {
        if let dictionary = root as? [String: Any] {
            if dictionary["bookSources"] != nil { return true }
            return looksLikeBookSource(dictionary)
        }
        if let array = root as? [[String: Any]] {
            return array.contains(where: looksLikeBookSource)
        }
        return false
    }

    private static func looksLikeBookSource(_ dictionary: [String: Any]) -> Bool {
        if dictionary["bookSourceUrl"] != nil || dictionary["bookSourceName"] != nil {
            return true
        }
        if dictionary["searchUrl"] != nil,
           dictionary["ruleSearch"] != nil || dictionary["ruleBookInfo"] != nil || dictionary["ruleContent"] != nil {
            return true
        }
        return false
    }

    private static func looksLikeRSSRoot(_ root: Any) -> Bool {
        if let dictionary = root as? [String: Any] {
            return looksLikeRSSSource(dictionary)
        }
        if let array = root as? [[String: Any]] {
            return array.contains(where: looksLikeRSSSource)
        }
        return false
    }

    private static func looksLikeRSSSource(_ dictionary: [String: Any]) -> Bool {
        if dictionary["sourceUrl"] != nil || dictionary["sourceName"] != nil {
            return true
        }
        return dictionary["ruleArticles"] != nil
    }

    private static func looksLikeReplaceRuleRoot(_ root: Any) -> Bool {
        if let array = root as? [[String: Any]] {
            return array.contains(where: looksLikeReplaceRule)
        }
        guard let dictionary = root as? [String: Any] else {
            return false
        }
        if looksLikeReplaceRule(dictionary) { return true }
        for key in ["replaceRules", "replaceRule", "replaceRuleList", "rules"] {
            if let nested = dictionary[key], looksLikeReplaceRuleRoot(nested) {
                return true
            }
        }
        if let nested = dictionary["data"] {
            return looksLikeReplaceRuleRoot(nested)
        }
        return false
    }

    /// Legado `HttpTTS`: a `name` and a `url`, as one object or an array of them. A book
    /// source has `bookSourceUrl` instead and an RSS source `sourceUrl`, both checked first.
    private static func looksLikeHttpTTSRoot(_ root: Any) -> Bool {
        if let dictionary = root as? [String: Any] {
            return looksLikeHttpTTS(dictionary)
        }
        if let array = root as? [[String: Any]] {
            return array.contains(where: looksLikeHttpTTS)
        }
        return false
    }

    private static func looksLikeHttpTTS(_ dictionary: [String: Any]) -> Bool {
        dictionary["name"] is String && dictionary["url"] is String
    }

    /// Whether 語音源設定's own import would take the pack, so the shared route can never
    /// accept a shape that import rejects.
    private static func holdsTTSSources(_ data: Data) throws -> Bool {
        do {
            _ = try TTSSourceJSONParser.parse(data: data)
            return true
        } catch TTSSourceJSONParserError.noSources {
            return false
        }
    }

    private static func looksLikeReplaceRule(_ dictionary: [String: Any]) -> Bool {
        dictionary["pattern"] != nil
            || dictionary["regex"] != nil
            || dictionary["replaceRegex"] != nil
    }
}

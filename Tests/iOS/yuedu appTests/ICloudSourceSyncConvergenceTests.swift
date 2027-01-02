import Foundation
import Testing
@testable import yuedu_app

/// Offline passes of the book-source step of an iCloud sync, run through the same static
/// functions `mergeType` runs: download → `resolveMerge` → upload decision → apply → shadow
/// commit. MetricKit reports from 3.0.0 (143) sampled the two whole-file writes this step
/// can cause — `book_sources.json` (`BookSourceStore.writeLibrary`) and the upload's
/// temporary file (`uploadData`) — past 1 GB in 24 hours. A sync runs on every trip to and
/// from the background, so a pass that keeps finding something to apply or upload is that
/// gigabyte. These hold the step to: once settled, a pass applies and uploads nothing.
@Suite("iCloud book-source sync convergence")
struct ICloudSourceSyncConvergenceTests {
    /// One device's side of the sync: its source library and its merge shadow.
    struct Device {
        var local: [BookSource]
        var shadow: [String: SyncShadowEntry] = [:]
        var uploads = 0
        var applies = 0
    }

    /// The `sync_file_book_sources` record.
    final class Cloud {
        var blob: Data?
    }

    static func id(_ source: BookSource) -> String { source.id.uuidString }
    static func hash(_ source: BookSource) -> String { ICloudSyncManager.stableHash(source) }
    static func fallback(_ source: BookSource) -> Date {
        Date(timeIntervalSince1970: TimeInterval(max(source.lastUpdateTime, 0)) / 1000)
    }

    static func remote(_ cloud: Cloud) throws -> (records: [FirestoreSyncRecord<BookSource>], payloadHash: String?) {
        guard let blob = cloud.blob else { return ([], nil) }
        return try ICloudSyncManager.decodeCloudSyncBlob(
            blob, recordName: "book_sources", id: id, fallbackUpdatedAt: fallback
        )
    }

    /// One `mergeType` pass for book sources, with the arguments `performSyncPass` gives it.
    static func pass(_ device: inout Device, cloud: Cloud, now: Date) throws {
        let remote = try remote(cloud)
        let result = ICloudSyncManager.resolveMerge(
            local: device.local, remote: remote.records, shadow: device.shadow,
            id: id, hash: hash, fallbackUpdatedAt: fallback,
            kept: BookSourceStore.normalized, keptIsUploaded: true, now: now
        )
        let records = ICloudSyncManager.cloudSyncRecords(values: result.values, shadow: result.shadow, id: id)
        if try ICloudSyncManager.shouldUploadCloudSyncRecords(records, remotePayloadHash: remote.payloadHash) {
            cloud.blob = try ICloudSyncManager.encodeCloudSyncRecords(records)
            device.uploads += 1
        }
        let before = device.local
        if result.shouldApplyLocally {
            // What `replaceSourcesFromSync` keeps.
            device.local = BookSourceStore.normalized(result.values)
            device.applies += 1
        }
        let committed = ICloudSyncManager.shadowToCommit(
            previous: device.shadow, merge: result, local: before, appliedLocally: true, id: id, hash: hash
        )
        // `SyncShadowStore` keeps it as JSON in UserDefaults.
        device.shadow = try JSONDecoder().decode(
            [String: SyncShadowEntry].self, from: JSONEncoder().encode(committed)
        )
    }

    /// A relaunch: the library is read back from its file (`BookSourceStore.readLibrary`).
    static func relaunch(_ device: inout Device) throws {
        let data = try JSONEncoder().encode(device.local)
        device.local = BookSourceStore.normalized(try JSONDecoder().decode([BookSource].self, from: data))
    }

    /// A Legado pack with the quirks the tolerant decoder exists for: numbers as strings,
    /// a rule encoded twice, `respondTime` 0, Double weights, an empty `callBackJs`.
    static func legadoPack(count: Int) -> String {
        let items = (0..<count).map { i in
            """
            {"bookSourceName":"測試源\(i)","bookSourceUrl":"https://s\(i).example.com","bookSourceGroup":"組\(i % 7)",\
            "bookSourceType":"\(i % 3)","enabled":\(i % 2),"enabledExplore":"true","respondTime":0,\
            "lastUpdateTime":"1700000000000","weight":3.0,"customOrder":"\(i)",\
            "header":"{\\"User-Agent\\":\\"Mozilla/5.0\\"}","searchUrl":"/search?q={{key}}&p={{page}}",\
            "exploreUrl":"排行::/rank\\n新書::/new","loginUrl":"","jsLib":"function f(){return 1}",\
            "ruleSearch":"{\\"bookList\\":\\"$.data[*]\\",\\"name\\":\\"$.title\\",\\"author\\":\\"$.author\\"}",\
            "ruleBookInfo":{"init":"@js:result","name":"h1@text","tocUrl":"a.toc@href"},\
            "ruleToc":{"chapterList":"ul li","chapterName":"a@text","chapterUrl":"a@href","isVip":"0"},\
            "ruleContent":{"content":"@css:div#content@html","callBackJs":"","replaceRegex":"##廣告"},\
            "ruleExplore":{"bookList":"div.item"},"ruleReview":{}}
            """
        }
        return "[" + items.joined(separator: ",") + "]"
    }

    /// An import as `importSources` does it for sources new to the library: fresh ids from
    /// the decoder, the import moment on `lastUpdateTime`.
    static func imported(_ json: String, at millis: Int64) throws -> [BookSource] {
        let parsed = try #require(BookSourceStore.parseSources(json))
        return parsed.map { var s = $0; s.lastUpdateTime = millis; return s }
    }

    private let start = Date(timeIntervalSince1970: 1_761_000_000)

    @Test func oneDeviceSettlesAfterItsFirstUpload() throws {
        let cloud = Cloud()
        var phone = Device(local: try Self.imported(Self.legadoPack(count: 60), at: 1_760_000_000_000))
        try Self.relaunch(&phone)
        try Self.pass(&phone, cloud: cloud, now: start)
        #expect(phone.uploads == 1)
        for round in 1...6 {
            try Self.relaunch(&phone)
            try Self.pass(&phone, cloud: cloud, now: start.addingTimeInterval(Double(round) * 600))
        }
        #expect(phone.uploads == 1)
        #expect(phone.applies == 0)
    }

    /// The cloud holds another device's copy of every source this device has — the same
    /// `bookSourceUrl` under another id, older. The merge carries both copies; the store
    /// keeps only this device's, so there is nothing to apply. Until 3.0.0 (143) the apply
    /// ran anyway and rewrote the whole library to what it already held.
    @Test func aMergeThatOnlyAddsAnotherCopyIsNotApplied() throws {
        let cloud = Cloud()
        let pack = Self.legadoPack(count: 40)
        var phone = Device(local: try Self.imported(pack, at: 1_760_000_000_000))
        var pad = Device(local: try Self.imported(pack, at: 1_760_000_500_000))
        try Self.pass(&phone, cloud: cloud, now: start)

        let merged = ICloudSyncManager.resolveMerge(
            local: pad.local, remote: try Self.remote(cloud).records, shadow: pad.shadow,
            id: Self.id, hash: Self.hash, fallbackUpdatedAt: Self.fallback, now: start
        )
        #expect(merged.values.count == 80)
        #expect(merged.shouldApplyLocally, "compared without what the store keeps, it is a change")

        let padLibrary = pad.local
        try Self.pass(&pad, cloud: cloud, now: start.addingTimeInterval(300))
        #expect(pad.applies == 0)
        #expect(pad.uploads == 1, "the cloud still learns of this device's copies")
        #expect(pad.local.map(\.id) == padLibrary.map(\.id))

        // The other way round the copies are newer, and they are applied.
        try Self.pass(&phone, cloud: cloud, now: start.addingTimeInterval(600))
        #expect(phone.applies == 1)
        #expect(phone.local.map(\.id) == padLibrary.map(\.id))
    }

    /// Two devices that each imported the same pack: the same `bookSourceUrl` under two
    /// random ids. Alternating passes, as foreground/background trips on both would run them.
    @Test func twoDevicesWithTheSamePackSettle() throws {
        let cloud = Cloud()
        let pack = Self.legadoPack(count: 40)
        var phone = Device(local: try Self.imported(pack, at: 1_760_000_000_000))
        var pad = Device(local: try Self.imported(pack, at: 1_760_000_500_000))
        var settledRounds = 0
        for round in 0..<10 {
            let t = start.addingTimeInterval(Double(round) * 600)
            let before = (phone.uploads + phone.applies, pad.uploads + pad.applies)
            try Self.relaunch(&phone)
            try Self.pass(&phone, cloud: cloud, now: t)
            try Self.relaunch(&pad)
            try Self.pass(&pad, cloud: cloud, now: t.addingTimeInterval(300))
            settledRounds = (phone.uploads + phone.applies, pad.uploads + pad.applies) == before ? settledRounds + 1 : 0
        }
        #expect(settledRounds >= 5, "phone \(phone.uploads)u \(phone.applies)a, pad \(pad.uploads)u \(pad.applies)a")
        #expect(phone.applies <= 1, "phone takes the pad's newer copies once")
        #expect(pad.applies == 0, "the pad already holds the copies it keeps")
        #expect(Set(phone.local.map(\.bookSourceUrl)).count == 40, "phone keeps every source")
        #expect(Set(pad.local.map(\.bookSourceUrl)).count == 40, "pad keeps every source")
    }

    /// The same, with both copies of every source on the same clock: what two devices hold
    /// after importing one pack on a build from before 2026-07-16, which kept the pack's own
    /// `lastUpdateTime` (stamping the import moment came with ebfd8e96). Each device kept its
    /// own copy of every URL and tombstoned the other's — the copy the other device kept — and
    /// within three rounds both libraries were empty.
    @Test func twoDevicesWithTheSamePackOnTheSameClockKeepEverySource() throws {
        let cloud = Cloud()
        let pack = Self.legadoPack(count: 40)
        var phone = Device(local: try #require(BookSourceStore.parseSources(pack)))
        var pad = Device(local: try #require(BookSourceStore.parseSources(pack)))
        #expect(Set(phone.local.map(\.lastUpdateTime) + pad.local.map(\.lastUpdateTime)).count == 1)
        var settledRounds = 0
        for round in 0..<10 {
            let t = start.addingTimeInterval(Double(round) * 600)
            let before = (phone.uploads + phone.applies, pad.uploads + pad.applies)
            try Self.relaunch(&phone)
            try Self.pass(&phone, cloud: cloud, now: t)
            try Self.relaunch(&pad)
            try Self.pass(&pad, cloud: cloud, now: t.addingTimeInterval(300))
            settledRounds = (phone.uploads + phone.applies, pad.uploads + pad.applies) == before ? settledRounds + 1 : 0
        }
        let state = "phone \(phone.local.count) \(phone.uploads)u \(phone.applies)a, pad \(pad.local.count) \(pad.uploads)u \(pad.applies)a"
        #expect(Set(phone.local.map(\.bookSourceUrl)).count == 40, "phone keeps every source: \(state)")
        #expect(Set(pad.local.map(\.bookSourceUrl)).count == 40, "pad keeps every source: \(state)")
        #expect(Set(phone.local.map(\.id)) == Set(pad.local.map(\.id)), "both keep the same copy of each source")
        #expect(settledRounds >= 7, "settled by the third round: \(state)")
        #expect(phone.applies <= 1 && pad.applies <= 1, "each takes the other's winning copies once: \(state)")

        // Only the copy neither device keeps is deleted in the cloud…
        let kept = Set(phone.local.map(Self.id))
        let records = try Self.remote(cloud).records
        #expect(records.filter(\.deleted).allSatisfy { !kept.contains($0.id) })
        #expect(kept.isSubset(of: Set(records.filter { !$0.deleted }.map(\.id))))
        // …and neither shadow holds a live entry the next pass would read as a deletion here.
        for device in [phone, pad] {
            let live = Set(device.shadow.filter { !$0.value.deleted }.keys)
            #expect(live == Set(device.local.map(Self.id)))
        }
    }

    /// Two devices whose libraries hold two sources under one id (FB-400), one of them in the
    /// other order. The merge keys on the id, so unrepaired it kept one source of the two; read
    /// back with an id each, both sources reach both devices, and the sync settles.
    @Test func sourcesThatSharedAnIDSurviveTheSync() throws {
        let cloud = Cloud()
        var pair = try Self.imported(Self.legadoPack(count: 5), at: 1_760_000_000_000)
        pair[3].id = pair[1].id
        var phone = Device(local: pair)
        var pad = Device(local: pair.reversed())
        var settledRounds = 0
        for round in 0..<10 {
            let t = start.addingTimeInterval(Double(round) * 600)
            let before = (phone.uploads + phone.applies, pad.uploads + pad.applies)
            try Self.relaunch(&phone)
            try Self.pass(&phone, cloud: cloud, now: t)
            try Self.relaunch(&pad)
            try Self.pass(&pad, cloud: cloud, now: t.addingTimeInterval(300))
            settledRounds = (phone.uploads + phone.applies, pad.uploads + pad.applies) == before ? settledRounds + 1 : 0
        }
        let state = "phone \(phone.local.count) \(phone.uploads)u \(phone.applies)a, pad \(pad.local.count) \(pad.uploads)u \(pad.applies)a"
        #expect(Set(phone.local.map(\.bookSourceUrl)) == Set(pair.map(\.bookSourceUrl)), "phone keeps every source: \(state)")
        #expect(Set(pad.local.map(\.bookSourceUrl)) == Set(pair.map(\.bookSourceUrl)), "pad keeps every source: \(state)")
        #expect(Set(phone.local.map(\.id)) == Set(pad.local.map(\.id)), "both know each source by the same id: \(state)")
        #expect(settledRounds >= 5, "settled: \(state)")
    }

    /// The same two devices, for shared ids enough that the one made from it is the smaller of the
    /// two for some: the shared id, which the shelf's books and the pins are under, stays on both.
    @Test(arguments: [Int64(0), 1_000])
    func theSharedIDItselfSurvivesTheSync(padIsNewerBy millis: Int64) throws {
        let pack = try Self.imported(Self.legadoPack(count: 3), at: 1_760_000_000_000)
        var lost: [UUID] = []
        for number in 0..<24 {
            let shared = try #require(UUID(uuidString: String(format: "%02X000000-0000-4000-8000-000000000000", number * 10 + 15)))
            let cloud = Cloud()
            var pair = pack
            pair[1].id = shared
            pair[2].id = shared
            var phone = Device(local: pair)
            var pad = Device(local: pair.reversed().map { var s = $0; s.lastUpdateTime += millis; return s })
            for round in 0..<5 {
                let t = start.addingTimeInterval(Double(round) * 600)
                try Self.relaunch(&phone)
                try Self.pass(&phone, cloud: cloud, now: t)
                try Self.relaunch(&pad)
                try Self.pass(&pad, cloud: cloud, now: t.addingTimeInterval(300))
            }
            #expect(Set(phone.local.map(\.bookSourceUrl)).count == 3 && Set(pad.local.map(\.bookSourceUrl)).count == 3)
            let phoneSource = phone.local.first { $0.id == shared }, padSource = pad.local.first { $0.id == shared }
            if phoneSource == nil || padSource == nil { lost.append(shared) }
            #expect(phoneSource?.bookSourceUrl == padSource?.bookSourceUrl, "one source on both devices")
        }
        #expect(lost.isEmpty, "gone from a device: \(lost)")
    }

    /// Alternating passes of two devices, until both had nothing left to send or take.
    static func settle(_ first: inout Device, _ second: inout Device, from start: Date) throws -> Bool {
        let cloud = Cloud()
        var settledRounds = 0
        for round in 0..<8 {
            let t = start.addingTimeInterval(Double(round) * 600)
            let before = (first.uploads + first.applies, second.uploads + second.applies)
            try relaunch(&first)
            try pass(&first, cloud: cloud, now: t)
            try relaunch(&second)
            try pass(&second, cloud: cloud, now: t.addingTimeInterval(300))
            settledRounds = (first.uploads + first.applies, second.uploads + second.applies) == before ? settledRounds + 1 : 0
        }
        return settledRounds >= 3
    }

    /// Two devices that left a shared id to different sources, each with an edit to the source
    /// that got a made id there. The shared id is kept for one of the two, and both edits stay.
    @Test func anEditUnderAMadeIDSurvivesTheSync() throws {
        let shared = UUID()
        var pair = try Self.imported(Self.legadoPack(count: 2), at: 1_760_000_000_000)
        pair[0].id = shared
        pair[1].id = shared
        func edited(_ library: [BookSource], name: String) -> [BookSource] {
            BookSourceStore.normalized(library).map { source in
                guard source.id != shared else { return source }
                var source = source
                source.bookSourceName = name
                source.lastUpdateTime += 60_000
                return source
            }
        }
        var phone = Device(local: edited(pair, name: "手機改過"))
        var pad = Device(local: edited(pair.reversed(), name: "平板改過"))

        let settled = try Self.settle(&phone, &pad, from: start)
        #expect(settled)

        for device in [phone, pad] {
            #expect(device.local.first { $0.bookSourceUrl == pair[1].bookSourceUrl }?.bookSourceName == "手機改過")
            #expect(device.local.first { $0.bookSourceUrl == pair[0].bookSourceUrl }?.bookSourceName == "平板改過")
            #expect(device.local.contains { $0.id == shared })
        }
    }

    /// The id made second from a shared one: the source with the first had its URL edited, and
    /// the pack was imported again. The shared id still stays.
    @Test @MainActor func theSharedIDSurvivesBesideTheSecondIDMadeFromIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SecondMadeID-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = UUID()
        var pair = try Self.imported(Self.legadoPack(count: 2), at: 1_760_000_000_000)
        pair[0].id = shared
        pair[1].id = shared
        let pack = try #require(String(data: JSONEncoder().encode(pair), encoding: .utf8))
        let store = BookSourceStore(directory: directory)
        _ = try store.importFromJSON(pack)
        var moved = try #require(store.sources.first { $0.id != shared })
        #expect(moved.bookSourceUrl == pair[1].bookSourceUrl)
        let firstMadeID = moved.id
        moved.bookSourceUrl = "https://moved.example.com"
        try store.update(moved)
        _ = try store.importFromJSON(pack)
        let again = try #require(store.sources.first { $0.bookSourceUrl == pair[1].bookSourceUrl })
        #expect(again.id != shared && again.id != firstMadeID)

        // The pad left the shared id to the other source; its clock makes that the one both keep,
        // and the second made id the newer copy of it.
        var phone = Device(local: store.sources.map { source in
            var source = source
            source.lastUpdateTime = source.id == again.id ? 1_760_000_200_000 : 1_760_000_000_000
            return source
        })
        var pad = Device(local: pair.reversed().map { var s = $0; s.lastUpdateTime = 1_760_000_100_000; return s })

        let settled = try Self.settle(&pad, &phone, from: start)
        #expect(settled)

        for device in [phone, pad] {
            #expect(device.local.first { $0.id == shared }?.bookSourceUrl == pair[1].bookSourceUrl)
            #expect(Set(device.local.map(\.bookSourceUrl)) == Set(pair.map(\.bookSourceUrl) + [moved.bookSourceUrl]))
        }
    }

    /// A pin and the books under a made id follow their source to the id the sync keeps it under.
    @Test @MainActor func pinsAndBooksFollowTheirSourceToTheSharedID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MovedSourceID-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = UUID()
        var pair = try Self.imported(Self.legadoPack(count: 2), at: 1_760_000_000_000)
        pair[0].id = shared
        pair[1].id = shared
        let store = BookSourceStore(directory: directory)
        store.replaceSourcesAndSave(pair)
        let madeID = try #require(store.sources.first { $0.id != shared }?.id)
        try store.pinToTop(id: madeID)
        try store.pinToBottom(id: shared)
        // The shelf's book was edited since the last sync on another device, which has not met
        // the kept id yet; the other is read here and on no shelf.
        let shelf = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
        var shelved = ReadingBook(title: "書架上", author: "甲", source: "https://s1.example.com/1", contentFilename: "")
        shelved.isOnline = true
        shelved.bookSourceId = madeID
        var read = ReadingBook(title: "只讀過", author: "乙", source: "https://s1.example.com/2", contentFilename: "")
        read.isOnline = true
        read.bookSourceId = madeID
        read.isInBookshelf = false
        shelf.records = [shelved, read]

        // The other device left the shared id to the other source, and its copies are newer.
        let arriving = pair.reversed().map { var s = $0; s.lastUpdateTime += 1_000; return s }
        let merged = store.sources.filter { $0.id != shared } + BookSourceStore.normalized(arriving)
        #expect(try await store.replaceSourcesFromSync(merged, expectedMutationRevision: store.mutationRevision))

        let first = try #require(store.source(id: shared)), second = try #require(store.sources.first { $0.id != shared })
        #expect(first.bookSourceUrl == pair[1].bookSourceUrl && second.bookSourceUrl == pair[0].bookSourceUrl)
        #expect(store.pinRecord(for: first.id)?.position == .top)
        #expect(store.pinRecord(for: second.id)?.position == .bottom)
        #expect(store.sources.map(\.id) == [first.id, second.id])

        // After a relaunch too: a book another device added can arrive any time later.
        let relaunched = BookSourceStore(directory: directory)
        #expect(relaunched.sources.map(\.id) == [first.id, second.id])
        #expect(relaunched.pinRecord(for: first.id)?.position == .top)
        let synced = Date(timeIntervalSince1970: 1_760_000_500)
        var remote = shelved
        remote.title = "另一台改過"
        let result = ICloudSyncManager.resolveMerge(
            local: shelf.syncedBooks.map { $0.strippedForSync() },
            remote: [FirestoreSyncRecord(id: shelved.id.uuidString, value: remote, updatedAt: synced, deleted: false)],
            shadow: [shelved.id.uuidString: SyncShadowEntry(
                updatedAt: synced.addingTimeInterval(-60), hash: ICloudSyncManager.syncHash(shelved), deleted: false
            )],
            id: { $0.id.uuidString }, hash: { ICloudSyncManager.syncHash($0) }, fallbackUpdatedAt: { _ in .distantPast },
            kept: { $0.map { $0.underCurrentSourceID(in: relaunched) } }, keptIsUploaded: true
        )
        #expect(result.shouldApplyLocally)
        #expect(result.values.map(\.bookSourceId) == [shared], "what goes up")
        #expect(result.shadow[shelved.id.uuidString]?.updatedAt == synced, "the source's id is no edit of the book")
        shelf.replaceBooksFromSync(result.values)
        shelf.moveUnsyncedBooksToCurrentSources(in: relaunched)

        #expect(shelf.readingBook(id: shelved.id)?.title == "另一台改過")
        for id in [shelved.id, read.id] {
            let sourceID = try #require(shelf.readingBook(id: id)?.bookSourceId)
            #expect(relaunched.source(id: sourceID)?.bookSourceUrl == pair[1].bookSourceUrl)
        }
    }

    /// A merge the library would not take, having changed meanwhile, says nothing of where its
    /// ids went: the copy of a URL the merge kept is not here, and the one here is about to go.
    @Test @MainActor func aRefusedMergeNotesNoMovedID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RefusedMerge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = try #require(try Self.imported(Self.legadoPack(count: 1), at: 1_760_000_000_000).first)
        var theirs = mine
        theirs.id = UUID()
        theirs.lastUpdateTime += 1_000
        let store = BookSourceStore(directory: directory)
        store.replaceSourcesAndSave([mine])
        let revision = store.mutationRevision
        store.setRespondTime(id: mine.id, ms: 321)
        #expect(store.mutationRevision != revision)

        #expect(try await !store.replaceSourcesFromSync([mine, theirs], expectedMutationRevision: revision))
        store.noteMovedIDs(of: [mine, theirs], expectedMutationRevision: revision)
        #expect(store.currentID(for: theirs.id) == theirs.id, "a book bound to the kept copy stays bound to it")

        #expect(try await store.replaceSourcesFromSync([mine, theirs], expectedMutationRevision: store.mutationRevision))
        #expect(store.sources.map(\.id) == [theirs.id])
        #expect(store.currentID(for: mine.id) == theirs.id)
        #expect(store.currentID(for: theirs.id) == theirs.id)
    }

    /// A chapter check that began before a sync kept the source under another id, and ends after:
    /// the book is no edit for the next sync, whether that sync's shelf step has run or not.
    @Test(arguments: [true, false])
    @MainActor func aRefreshAcrossAMovedIDLeavesTheBookAlone(shelfHasFollowed: Bool) async throws {
        let sources = BookSourceStore.shared
        let previous = sources.sources
        defer { sources.replaceSourcesAndSave(previous) }
        let old = try #require(try Self.imported(Self.legadoPack(count: 1), at: 1_760_000_000_000).first)
        let kept = {
            var copy = old
            copy.id = UUID()
            copy.lastUpdateTime += 1_000
            return copy
        }()
        sources.replaceSourcesAndSave([old])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RefreshMovedID-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
        let chapters = (0..<3).map { OnlineChapterRef(index: $0, title: "第\($0 + 1)章", url: "https://s0.example.com/1/\($0)") }
        let book = shelf.addOnlineBook(
            name: "書", author: "作者", sourceId: old.id, bookInfoURL: "https://s0.example.com/1",
            tocURL: "https://s0.example.com/1/toc", chapters: chapters
        )
        let before = HashBeforeCommit()
        let fetcher = MidRefreshFetcher(package: TOCPackage(
            sourceId: old.id, sourceName: old.bookSourceName, tocURL: "https://s0.example.com/1/toc",
            runtimeVariables: nil, chapters: chapters, rawHTMLFilename: nil, savedAt: Date()
        )) { @MainActor in
            #expect(try await sources.replaceSourcesFromSync([old, kept], expectedMutationRevision: sources.mutationRevision))
            let index = try #require(shelf.records.firstIndex { $0.id == book.id })
            if shelfHasFollowed { shelf.records[index].bookSourceId = kept.id }
            before.value = ICloudSyncManager.syncHash(shelf.records[index])
        }

        _ = try await shelf.refreshOnlineBookMetadata(bookId: book.id, bookSourceFetcher: fetcher)

        let refreshed = try #require(shelf.records.first { $0.id == book.id })
        #expect(ICloudSyncManager.syncHash(refreshed) == before.value, "an edit for the next sync")
        #expect(refreshed.bookSourceId == (shelfHasFollowed ? kept.id : old.id))
        #expect(refreshed.underCurrentSourceID(in: sources).bookSourceId == kept.id)
    }

    /// What a source's session parses names the source by its id, so a moved source takes a new
    /// one. A 字典規則's source is made for each lookup, and keeps its session.
    @Test func aMovedSourceTakesANewSession() {
        let source = BookSource(bookSourceUrl: "https://\(UUID().uuidString.lowercased()).example.com", bookSourceName: "搬過的")
        var moved = source
        moved.id = UUID()
        #expect(BookSourceSession.session(for: source) === BookSourceSession.session(for: source))
        #expect(BookSourceSession.session(for: moved) !== BookSourceSession.session(for: source))
        #expect(BookSourceSession.session(for: moved).source.id == moved.id)

        var rule = DictionaryRule(name: "字典 \(UUID().uuidString)", urlRule: "https://dict.example.com/{{key}}", showRule: "")
        #expect(BookSourceSession.session(for: rule.bookSource) === BookSourceSession.session(for: rule.bookSource))
        let before = BookSourceSession.session(for: rule.bookSource)
        rule.showRule = "body@html"
        #expect(BookSourceSession.session(for: rule.bookSource) !== before)
    }
}

@MainActor private final class HashBeforeCommit {
    var value = ""
}

/// A table of contents that arrives after `meanwhile` has run.
private struct MidRefreshFetcher: BookSourceFetching {
    let package: TOCPackage
    let meanwhile: @MainActor @Sendable () async throws -> Void

    func fetchBookInfoPackage(
        url: String, source: BookSource, runtimeVariables: [String: String]?, knownBook: OnlineBook?
    ) async throws -> BookInfoPackage {
        throw URLError(.unsupportedURL)
    }

    func fetchTOCPackage(
        tocUrl: String, source: BookSource, runtimeVariables: [String: String]?,
        onFirstPageReady: (([OnlineChapterRef]) -> Void)?, forceRefresh: Bool
    ) async throws -> TOCPackage {
        try await meanwhile()
        onFirstPageReady?(package.chapters)
        return package
    }

    func isChapterCached(
        bookId: UUID, chapterIndex: Int, expectedSourceURL: String?, expectedTOCTitle: String?
    ) -> Bool { false }
    func clearChapterCache(bookId: UUID, chapterIndex: Int) {}
    func clearAllChapterCache(bookId: UUID) {}
    func search(query: String, in source: BookSource) async throws -> [OnlineBook] { [] }
    func search(
        query: String, in source: BookSource, earlyFilter: ((String, String) -> Bool)?
    ) async throws -> [OnlineBook] { [] }
    func loadChapterPackageSync(
        bookId: UUID, chapterIndex: Int, expectedSourceURL: String?, expectedTOCTitle: String?
    ) -> ChapterPackage? { nil }
    func loadNormalizedChapterHTMLSync(
        bookId: UUID, chapterIndex: Int, expectedSourceURL: String?, expectedTOCTitle: String?
    ) -> String? { nil }
}

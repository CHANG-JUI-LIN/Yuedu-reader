import Foundation
import Testing
@testable import yuedu_app

/// Changes made here that no backup has are never replaced without asking: what is changed while
/// an automatic restore downloads, and what a session left when it ended without a backup.
@Suite("WebDAV auto sync keeps unsent changes", .serialized)
@MainActor
struct WebDAVAutoSyncTests {
    private nonisolated static let manifest = "/yuedu/manifest.json"
    private nonisolated static let rules = "/yuedu/replace_rules.json"

    /// Another device's backup, newer than this device's last sync, holding `rules`.
    private static func otherDevice(_ rules: [ReplaceRule]) throws -> [String: Data] {
        [
            manifest: try JSONEncoder().encode(SyncManifest(deviceId: "other", deviceName: "Other", backupDate: Date(), appVersion: "1")),
            Self.rules: try JSONEncoder().encode(rules),
        ]
    }

    private nonisolated static func answer(_ files: [String: Data], _ method: String, _ path: String) -> (status: Int, body: Data) {
        guard method == "GET" else { return (method == "PROPFIND" ? 207 : 201, Data()) }
        return files[path].map { (200, $0) } ?? (404, Data())
    }

    /// Runs `body` with auto sync on against a server, on the app's own stores, which are put
    /// back after.
    private func withServer(
        _ respond: @escaping PathHTTPServer.Respond,
        _ body: (_ manager: WebDAVManager, _ defaults: UserDefaults) async throws -> Void
    ) async throws {
        let server = try await PathHTTPServer(respond: respond)
        let manager = WebDAVManager.shared, store = ReplaceRuleStore.shared, settings = GlobalSettings.shared
        let saved = (manager.serverUrl, manager.username, manager.password, manager.lastSyncDate, store.rules, settings.webDAVAutoSync)
        let suite = "WebDAVAutoSyncTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            server.stop()
            (manager.serverUrl, manager.username, manager.password, manager.lastSyncDate) = (saved.0, saved.1, saved.2, saved.3)
            manager.pendingConflict = nil
            store.replaceRulesFromSync(saved.4)
            settings.webDAVAutoSync = saved.5
            defaults.removePersistentDomain(forName: suite)
        }
        manager.serverUrl = "http://127.0.0.1:\(server.port)"
        (manager.username, manager.password) = ("test", "test")
        manager.lastSyncDate = Date(timeIntervalSince1970: 1_700_000_000)
        manager.pendingConflict = nil
        settings.webDAVAutoSync = true
        try await body(manager, defaults)
    }

    private let mine = ReplaceRule(id: "mine", name: "mine", pattern: "a")
    private let theirs = ReplaceRule(id: "theirs", name: "theirs", pattern: "b")

    @Test("a newer backup is restored when nothing changed here")
    func restores() async throws {
        let files = try Self.otherDevice([theirs])
        try await withServer({ Self.answer(files, $0, $1) }) { manager, defaults in
            ReplaceRuleStore.shared.replaceRulesFromSync([mine])
            let sync = WebDAVAutoSync(manager: manager, defaults: defaults)
            sync.sceneBecameActive()
            await sync.waitForPass()
            #expect(ReplaceRuleStore.shared.rules.map(\.id) == ["theirs"])
            #expect(!sync.isPausedByConflict)
        }
    }

    @Test("a rule added while the backup downloads is kept, and the reader is asked")
    func editDuringTheDownload() async throws {
        let files = try Self.otherDevice([theirs])
        let added = ReplaceRule(id: "added", name: "added", pattern: "c")
        try await withServer({ method, path in
            if path == Self.rules { await MainActor.run { ReplaceRuleStore.shared.add(added) } }
            return Self.answer(files, method, path)
        }) { manager, defaults in
            ReplaceRuleStore.shared.replaceRulesFromSync([mine])
            let sync = WebDAVAutoSync(manager: manager, defaults: defaults)
            sync.sceneBecameActive()
            await sync.waitForPass()
            #expect(Set(ReplaceRuleStore.shared.rules.map(\.id)) == ["mine", "added"])
            #expect(sync.isPausedByConflict)
            #expect(manager.pendingConflict != nil)
        }
    }

    @Test("what iCloud brings during the download, and the backup holds too, is not an edit")
    func sameChangeFromICloud() async throws {
        let files = try Self.otherDevice([mine, theirs])
        let merged = [mine, theirs]
        try await withServer({ method, path in
            if path == Self.rules { await MainActor.run { ReplaceRuleStore.shared.replaceRulesFromSync(merged) } }
            return Self.answer(files, method, path)
        }) { manager, defaults in
            ReplaceRuleStore.shared.replaceRulesFromSync([mine])
            let sync = WebDAVAutoSync(manager: manager, defaults: defaults)
            sync.sceneBecameActive()
            await sync.waitForPass()
            #expect(!sync.isPausedByConflict)
            #expect(ReplaceRuleStore.shared.rules.map(\.id) == ["mine", "theirs"])
        }
    }

    @Test("a session that ended without reaching the background is asked about at the next launch")
    func endedInTheForeground() async throws {
        let files = try Self.otherDevice([theirs])
        try await withServer({ Self.answer(files, $0, $1) }) { manager, defaults in
            ReplaceRuleStore.shared.replaceRulesFromSync([mine])
            // Nothing newer yet: this session starts in step with the server.
            manager.lastSyncDate = .distantFuture
            let first = WebDAVAutoSync(manager: manager, defaults: defaults)
            first.sceneBecameActive()
            await first.waitForPass()
            #expect(first.hasUnsentChanges)

            manager.lastSyncDate = Date(timeIntervalSince1970: 1_700_000_000)
            let second = WebDAVAutoSync(manager: manager, defaults: defaults)
            second.sceneBecameActive()
            await second.waitForPass()
            #expect(second.isPausedByConflict)
            #expect(ReplaceRuleStore.shared.rules.map(\.id) == ["mine"])
        }
    }

    @Test("the backup on the way out clears the mark, unless the reader is back before it is done")
    func backgroundBackup() async throws {
        try await withServer({ Self.answer([:], $0, $1) }) { manager, defaults in
            let sync = WebDAVAutoSync(manager: manager, defaults: defaults)
            sync.sceneBecameActive()
            await sync.waitForPass()
            #expect(sync.hasUnsentChanges)
            sync.sceneEnteredBackground()
            await sync.waitForPass()
            #expect(!sync.hasUnsentChanges)

            sync.sceneBecameActive()
            await sync.waitForPass()
            sync.sceneEnteredBackground()
            sync.sceneBecameActive()
            await sync.waitForPass()
            #expect(sync.hasUnsentChanges)
        }
    }
}

@Suite("Local edits against a backup")
struct LocalEditsTests {
    @Test("only a change the backup does not hold stands in the way")
    func check() throws {
        let start = ["a": "1", "b": "1"]
        // Untouched here: the backup's changes, additions and deletions all come in.
        try LocalEdits.check(start, since: start, against: ["a": "2", "c": "1"])
        // The same change on both sides.
        try LocalEdits.check(["a": "2", "c": "1"], since: start, against: ["a": "2", "c": "1"])
        for now in [["a": "3", "b": "1"], ["a": "1", "b": "1", "d": "1"], ["a": "1"]] {
            #expect(throws: LocalEdits.WouldBeLost.self) {
                try LocalEdits.check(now, since: start, against: ["a": "2", "b": "2"])
            }
        }
        // What was here is not known: anything the backup has otherwise counts.
        #expect(throws: LocalEdits.WouldBeLost.self) { try LocalEdits.check(start, since: nil, against: ["a": "1"]) }
        try LocalEdits.check(start, since: nil, against: start)
    }

    @Test("reading a book is not an edit of it; renaming, grouping or adding one is")
    func books() {
        var book = ReadingBook(title: "書", contentFilename: "a.txt")
        book.isInBookshelf = true
        let before = LocalEdits.items(of: [book])
        var read = book
        read.currentPosition = 0.5
        read.lastOpenedDate = Date()
        read.totalChapterNum = 12
        read.latestChapterTitle = "第十二章"
        read.coverUrl = "https://a.example/c.jpg"
        #expect(LocalEdits.items(of: [read]) == before)
        var renamed = book
        renamed.title = "新書名"
        #expect(LocalEdits.items(of: [renamed]) != before)
        var added = ReadingBook(title: "另一本", contentFilename: "b.txt")
        added.isInBookshelf = true
        #expect(LocalEdits.items(of: [book, added]).count == 2)
    }

    @Test("預設 the app made is not the reader's change")
    func home() {
        var home = HomeConfigurations(sections: [])
        home.defaultsUntouched = true
        #expect(LocalEdits.items(of: home) == LocalEdits.items(of: nil as HomeConfigurations?))
        home.defaultsUntouched = false
        #expect(LocalEdits.items(of: home) != LocalEdits.items(of: nil as HomeConfigurations?))
    }
}

import Foundation
import Testing
@testable import yuedu_app

/// 使用者自己做的設定（主題、字體、標題樣式、高亮規則、圖示）存在 UserDefaults 裡。
/// 解不開的值以前被當成「沒有」，下一次編輯就把它蓋掉；現在先另存一份才准蓋。
@Suite("Stored defaults overwrite", .serialized)
@MainActor
struct StoredDefaultsOverwriteTests {
    private let defaults: UserDefaults
    private let suiteName = "StoredDefaultsOverwriteTests-\(UUID().uuidString)"
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StoredDefaultsOverwriteTests-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    private func kept() throws -> [Data] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .map { try Data(contentsOf: $0) }
    }

    @Test("an undecodable value is kept aside before the next edit replaces it")
    func undecodableValueIsKeptAside() throws {
        defer { cleanUp() }
        let key = "themes-\(UUID().uuidString)"
        let original = Data(#"[{"id": 7}]"#.utf8)
        defaults.set(original, forKey: key)

        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == nil)
        StoredDefaults.save(["新的"], key: key, named: "Test", defaults: defaults)

        #expect(try kept() == [original])
        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == ["新的"])
    }

    @Test("a value that could not be kept aside is neither replaced nor removed")
    func valueThatCannotBeKeptAsideStays() throws {
        defer { cleanUp() }
        let key = "fonts-\(UUID().uuidString)"
        let original = Data("{ not json".utf8)
        defaults.set(original, forKey: key)
        // A file where the folder for kept values would go.
        try Data().write(to: directory)

        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == nil)
        StoredDefaults.save(["新的"], key: key, named: "Test", defaults: defaults)
        StoredDefaults.remove(key: key, named: "Test", defaults: defaults)

        #expect(defaults.data(forKey: key) == original)
    }

    @Test("a value that could not be kept aside is kept, and replaced, once it can be")
    func valueKeptOnceItCan() throws {
        defer { cleanUp() }
        let key = "fonts-\(UUID().uuidString)"
        let original = Data("{ not json".utf8)
        defaults.set(original, forKey: key)
        try Data().write(to: directory)
        _ = StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory)
        StoredDefaults.save(["舊的"], key: key, named: "Test", defaults: defaults)
        #expect(defaults.data(forKey: key) == original)

        // Space freed: the folder for kept values can be made now.
        try FileManager.default.removeItem(at: directory)
        #expect(StoredDefaults.save(["新的"], key: key, named: "Test", defaults: defaults))

        #expect(try kept() == [original])
        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == ["新的"])
    }

    @Test("bubble styles that could not be kept aside take no synced style until they can be")
    func syncedBubbleStylesWaitForTheStoredOnes() throws {
        let settings = GlobalSettings.shared
        let key = GlobalSettings.commentBubbleCustomStylesV2Key
        let saved = UserDefaults.standard.data(forKey: key)
        let before = settings.commentBubbleCustomStyles
        let original = Data("{ not json".utf8)
        UserDefaults.standard.set(original, forKey: key)
        try Data().write(to: directory)
        defer {
            cleanUp()
            UserDefaults.standard.set(saved, forKey: key)
            _ = StoredDefaults.load([ReaderCommentBubbleCustomStyle].self, key: key, named: "Test")
            settings.applyCommentBubbleSync(styles: before)
            UserDefaults.standard.set(saved, forKey: key)
        }
        _ = StoredDefaults.load([ReaderCommentBubbleCustomStyle].self, key: key, named: "Test", keptIn: directory)
        let arrived = ReaderCommentBubbleCustomStyle(name: "別台裝置的氣泡", svg: "<svg/>")

        // Worn but not stored, the style would be missing next launch, and the next sync
        // would read it as deleted here and delete it everywhere.
        #expect(!settings.applyCommentBubbleSync(styles: before + [arrived]))

        #expect(settings.commentBubbleCustomStyles == before)
        #expect(UserDefaults.standard.data(forKey: key) == original)

        // Space freed.
        try FileManager.default.removeItem(at: directory)
        #expect(settings.applyCommentBubbleSync(styles: before + [arrived]))

        #expect(settings.commentBubbleCustomStyles.map(\.id) == before.map(\.id) + [arrived.id])
        #expect(try kept() == [original])
    }

    @Test("the same undecodable bytes are kept once across launches")
    func sameBytesAreKeptOnce() throws {
        defer { cleanUp() }
        let key = "styles-\(UUID().uuidString)"
        defaults.set(Data("{ not json".utf8), forKey: key)

        _ = StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory)
        _ = StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory)
        StoredDefaults.save(["新的"], key: key, named: "Test", defaults: defaults)

        #expect(try kept().count == 1)
    }

    @Test("no value is an empty store that is free to write")
    func missingValueIsEmpty() throws {
        defer { cleanUp() }
        let key = "missing-\(UUID().uuidString)"

        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == nil)
        StoredDefaults.save(["新的"], key: key, named: "Test", defaults: defaults)

        #expect(try kept().isEmpty)
        #expect(StoredDefaults.load([String].self, key: key, named: "Test", defaults: defaults, keptIn: directory) == ["新的"])
    }

    @Test("tab icons that do not decode are kept aside before an icon import replaces them")
    func tabIconsAreKeptAside() throws {
        let key = GlobalSettings.rootTabIconAssetsKey
        let saved = UserDefaults.standard.data(forKey: key)
        let original = Data(#"[{"tabID": 1}]"#.utf8)
        UserDefaults.standard.set(original, forKey: key)
        let keptURL = StoredDefaults.keptDirectory
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: keptURL.path)) ?? [])
        defer {
            UserDefaults.standard.set(saved, forKey: key)
            let after = Set((try? FileManager.default.contentsOfDirectory(atPath: keptURL.path)) ?? [])
            for name in after.subtracting(before) {
                try? FileManager.default.removeItem(at: keptURL.appendingPathComponent(name))
            }
        }

        #expect(GlobalSettings.loadRootTabIconAssets().isEmpty)
        GlobalSettings.saveRootTabIconAssets([RootTabIconAsset(
            tabID: RootTabItem.bookshelf.rawValue, slotRawValue: RootTabIconSlot.light.rawValue, fileName: "a.png",
            originalFileName: "a.png", addedAt: Date(timeIntervalSince1970: 0))])

        let after = Set(try FileManager.default.contentsOfDirectory(atPath: keptURL.path))
        let added = after.subtracting(before).map { keptURL.appendingPathComponent($0) }
        #expect(try added.map { try Data(contentsOf: $0) } == [original])
    }
}

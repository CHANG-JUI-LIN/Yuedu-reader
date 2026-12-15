import Foundation
import Testing
@testable import yuedu_app

/// FB-325: a Legado HttpTTS (語音源) JSON handed to the app lands in the 語音源 import
/// review — from 分享／用閱讀開啟 and from 來源配置's own import — instead of becoming a
/// book on the shelf or a pack of empty 來源配置.
@MainActor
struct SharedImportTTSClassificationTests {
    private static let singleTTS = #"""
    {"id":1700000000000,"name":"示例語音","url":"https://tts.example.com/api?text={{speakText}}","header":"{\"User-Agent\":\"Yuedu\"}","contentType":"audio/mpeg","concurrentRate":"0","loginUrl":""}
    """#

    private static let ttsArray = #"""
    [{"name":"語音甲","url":"https://a.example.com/tts?t={{speakText}}"},
     {"name":"語音乙","url":"https://b.example.com/tts?t={{speakText}}","contentType":"audio/wav"}]
    """#

    private static let bookSourceArray = #"""
    [{"bookSourceName":"示例書源","bookSourceUrl":"https://book.example.com","searchUrl":"/s?q={{key}}","ruleSearch":{}}]
    """#

    private static let rssSource = #"""
    {"sourceName":"示例訂閱","sourceUrl":"https://rss.example.com/feed.xml","url":"https://rss.example.com"}
    """#

    private func classify(_ json: String, ext: String = "json") throws -> SharedImportPayloadClassification {
        try SharedImportPayloadClassifier.classify(
            data: Data(json.utf8),
            fileExtension: ext,
            suggestedFilename: "pack.\(ext)"
        )
    }

    private func temporaryFile(_ json: String, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tts-classify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return url
    }

    @Test("a single HttpTTS object is a TTS pack")
    func singleHttpTTSObject() throws {
        #expect(try classify(Self.singleTTS) == .ttsSources)
    }

    @Test("an HttpTTS array is a TTS pack")
    func httpTTSArray() throws {
        #expect(try classify(Self.ttsArray) == .ttsSources)
    }

    @Test("a file holding HttpTTS JSON is a TTS pack, with or without an extension")
    func httpTTSFile() throws {
        let named = try temporaryFile(Self.ttsArray, name: "tts.json")
        defer { try? FileManager.default.removeItem(at: named.deletingLastPathComponent()) }
        #expect(try SharedImportPayloadClassifier.classify(
            fileURL: named, fileExtension: "json", suggestedFilename: "tts.json") == .ttsSources)

        let bare = try temporaryFile(Self.singleTTS, name: "download")
        defer { try? FileManager.default.removeItem(at: bare.deletingLastPathComponent()) }
        #expect(try SharedImportPayloadClassifier.classify(
            fileURL: bare, fileExtension: "", suggestedFilename: nil) == .ttsSources)
    }

    @Test("a book-source array stays a book-source pack")
    func bookSourceArrayStaysBookSource() throws {
        #expect(try classify(Self.bookSourceArray) == .bookSource(fileExtension: "json"))
    }

    @Test("an RSS source stays a Legado RSS pack, though it also carries url")
    func rssSourceStaysRSS() throws {
        #expect(try classify(Self.rssSource) == .rssLegadoJSON)
    }

    @Test("JSON without an HttpTTS shape is still a local book")
    func plainJSONStaysLocalBook() throws {
        #expect(try classify(#"{"title":"筆記","chapters":["一","二"]}"#) == .localBook(fileExtension: "json"))
        // A name and url alone, the url empty, is not a source the TTS import would take.
        #expect(try classify(#"{"name":"x","url":"   "}"#) == .localBook(fileExtension: "json"))
    }

    @Test("a shared HttpTTS file waits for the 語音源 review and never reaches the shelf")
    func drainerQueuesTTSReview() async throws {
        let suiteName = "test.shared-import-tts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-import-tts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let filename = "voices.json"
        try Data(Self.ttsArray.utf8).write(to: directory.appendingPathComponent(filename))
        let payload = SharedImportQueueDrainer.QueuedPayload(
            storageKind: .file, relativePath: filename, suggestedFilename: filename)
        defaults.set([try JSONEncoder().encode(payload)], forKey: SharedImportQueueDrainer.payloadQueueKey)

        struct WrongRoute: Error {}
        let drainer = SharedImportQueueDrainer(
            defaults: defaults,
            payloadDirectoryURL: directory,
            importData: { _ in throw WrongRoute() },
            fetchURL: { _ in Data() },
            importBookFile: { _ in throw WrongRoute() },
            importOPMLData: { _ in throw WrongRoute() },
            importLegadoRSSData: { _ in throw WrongRoute() },
            importReplaceRuleData: { _ in throw WrongRoute() }
        )

        let outcome = await drainer.drain()

        #expect(outcome == .init(importedCount: 0, failureCount: 0))
        #expect(drainer.lastOutcome == nil)
        let request = try #require(drainer.ttsSourceReviewRequest)
        #expect(request.sources.map(\.name) == ["語音甲", "語音乙"])
        drainer.didPresentTTSSourceReview(requestID: request.id)
        #expect(drainer.ttsSourceReviewRequest == nil)
    }

    @Test("來源配置's own import sends HttpTTS JSON to the 語音源 review, not the 來源配置 list")
    func bookSourceAddFlowRoutesTTS() throws {
        let flow = BookSourceAddFlow()
        flow.importText(Self.ttsArray)
        let review = try #require(flow.ttsSourceReview)
        #expect(review.sources.map(\.urlTemplate) == [
            "https://a.example.com/tts?t={{speakText}}",
            "https://b.example.com/tts?t={{speakText}}",
        ])
        #expect(flow.importCoordinator.pending == nil)
        #expect(flow.message == nil)
    }
}

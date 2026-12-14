import Foundation
import Testing
@testable import yuedu_app

/// 轉碼 read the page's text through WebKit, then tidied it — line trimming and
/// `ChapterContentCleaner`, whose ad patterns were compiled again for every line — in the
/// JS completion, on the main thread (follow-up to 回饋中心 #322).
@Suite("Browser page text cleanup")
@MainActor
struct BrowserPageTextCleanupTests {
    private final class Flags: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func append(_ value: Bool) { lock.lock(); values.append(value); lock.unlock() }
        var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
    }

    private static let paragraph = "這是一段夠長的正文，有逗號，也有句號。"

    @Test func cleansOffTheMainThread() async {
        let flags = Flags()
        let raw = "  第一行：\(Self.paragraph)  \n\n\t第二行：\(Self.paragraph)\r\n"
        let text = await BrowserState.cleanPageText(raw) { text in
            flags.append(Thread.isMainThread)
            return BookSourceFetcher.cleanChapterContent(text)
        }
        #expect(flags.all == [false])
        #expect(text == "第一行：\(Self.paragraph)\n第二行：\(Self.paragraph)")
    }

    /// The cleaner's output pinned on a page with every kind of line it drops.
    @Test func cleanerKeepsItsOutput() {
        let raw = """
        2024-05-01
        作者：某人
        第一章 開始
        正文一：\(Self.paragraph)
        請記住本站域名 example.com
        https://example.com/page
        正文二：\(Self.paragraph)
        正文二：\(Self.paragraph)
        下一章
        重複的句子重複的句子  重複的句子重複的句子
        本章未完，請點擊下一頁繼續閱讀
        """
        #expect(BookSourceFetcher.cleanChapterContent(raw) == """
        正文一：\(Self.paragraph)
        正文二：\(Self.paragraph)
        重複的句子重複的句子
        """)
    }

    /// A long page through the cleaner, for the commit message.
    @Test func largePageCleanupTime() {
        let raw = (0..<6_000).map { "  段落\($0)：\(Self.paragraph)  " }.joined(separator: "\n")
        let t0 = ProcessInfo.processInfo.systemUptime
        let text = BookSourceFetcher.cleanChapterContent(raw)
        let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        #expect(text.hasPrefix("段落0："))
        print(String(format: "BrowserPageTextCleanup perf chars=%d lines=6000 clean=%.0fms", raw.count, ms))
    }
}

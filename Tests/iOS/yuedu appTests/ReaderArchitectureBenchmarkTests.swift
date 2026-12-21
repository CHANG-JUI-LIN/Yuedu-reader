import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// Deterministic stage measurements. No live websites or persistent user content are modified.
@Suite("Reader architecture measurements", .serialized)
struct ReaderArchitectureBenchmarkTests {
    private func report(_ stage: String, fixture: String, iteration: Int, start: TimeInterval, count: Int) {
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        let row: [String: Any] = ["stage": stage, "fixture": fixture, "iteration": iteration,
                                  "ms": ms, "outputCount": count]
        let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        print("READER_ARCH_BENCH " + String(decoding: data, as: UTF8.self))
    }

    @Test("Source session first-use and reuse latency on identical HTML")
    func sourceSessionLatency() async throws {
        let pipeline = BookSourceParsingPipeline()
        for fixture in [CoreTextPerformanceFixtures.plain10K, CoreTextPerformanceFixtures.plain100K] {
            for (kind, rule) in [("css", "body@text"), ("js", "@js:result.replace(/<[^>]*>/g, '')")] {
                for iteration in 0..<5 {
                    var source = BookSource(bookSourceUrl: "https://benchmark-\(UUID().uuidString).invalid",
                                            bookSourceName: "Measurement fixture")
                    source.ruleContent.content = rule
                    let start = ProcessInfo.processInfo.systemUptime
                    let first = try await SourcePerfTrace.spanAsync("benchmark.source.first", thresholdMs: 0) {
                        try await pipeline.parseChapterResult(html: fixture.html,
                            baseURL: source.bookSourceUrl, source: source)
                    }
                    #expect(first.content.utf16.count >= fixture.minimumTextCharacters)
                    report("source.\(kind).first", fixture: fixture.id, iteration: iteration,
                           start: start, count: first.content.utf16.count)
                    let warmStart = ProcessInfo.processInfo.systemUptime
                    let warm = try await SourcePerfTrace.spanAsync("benchmark.source.reuse", thresholdMs: 0) {
                        try await pipeline.parseChapterResult(html: fixture.html,
                            baseURL: source.bookSourceUrl, source: source)
                    }
                    #expect(warm.content == first.content)
                    report("source.\(kind).reuse", fixture: fixture.id, iteration: iteration,
                           start: warmStart, count: warm.content.utf16.count)
                }
            }
        }
    }
}

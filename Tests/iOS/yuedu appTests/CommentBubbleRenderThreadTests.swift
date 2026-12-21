@testable import YueduCoreText
import Foundation
import os
import Testing
import UIKit
@testable import yuedu_app

/// Drawing a 段評 bubble opens a `commentBubble.` span that a sampler on another thread sees
/// among the main thread's open spans (`MainThreadActivity`), so a bubble drawn on the main
/// thread shows up in main-thread diagnostics.
@Suite("Comment bubble render thread", .serialized)
@MainActor
struct CommentBubbleRenderThreadTests {

    /// Reads, from its own thread, the main thread's open `SourcePerfTrace` spans
    /// (`MainThreadActivity`), counting the samples taken inside a bubble span.
    final class MainBubbleSpanSampler: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (samples: 0, inBubble: 0, stop: false))
        private let finished = DispatchSemaphore(value: 0)

        func start() {
            Thread.detachNewThread { [self] in
                while true {
                    let inBubble = MainThreadActivity.snapshot().contains { $0.hasPrefix("commentBubble.") }
                    let stop = state.withLock { state -> Bool in
                        state.samples += 1
                        if inBubble { state.inBubble += 1 }
                        return state.stop
                    }
                    if stop { break }
                    usleep(100)
                }
                finished.signal()
            }
        }

        func stop() -> (samples: Int, inBubble: Int) {
            state.withLock { $0.stop = true }
            finished.wait()
            return state.withLock { ($0.samples, $0.inBubble) }
        }
    }

    @Test("the sampler sees a bubble drawn on the main thread")
    func samplerSeesMainThreadBubble() throws {
        let bubble = try #require(CommentBubbleSVGRecognizer.recognize(src: "svg:", svgContent: Self.bubbleSVG(count: 7, run: UUID())))
        let sampler = MainBubbleSpanSampler()
        sampler.start()
        let start = SourcePerfTrace.now
        while SourcePerfTrace.now - start < 0.05 {
            _ = CommentBubbleSVGRecognizer.draw(svg: bubble, pointSize: 22, themeTextColor: .black)
        }
        let sampled = sampler.stop()
        #expect(sampled.inBubble > 0, "\(sampled.samples) samples")
    }

    /// 起點's bubble shape, unique per test run so no parsed template or drawn image is reused.
    nonisolated private static func bubbleSVG(count: Int, run: UUID) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" data-run=\"\(run.uuidString)\" width=\"200\" height=\"150\" viewBox=\"0 0 1300 1280\">"
            + "<g transform=\"rotate(180 650 640) scale(-1 1) translate(-1300 0)\">"
            + "<path d=\"M1210 640C1210 900 960 1070 650 1070S90 900 90 640 340 210 650 210 1210 380 1210 640ZM760 1060l-110 160-110-160Z\" fill=\"#B3B3B3\"/></g>"
            + "<text x=\"650\" y=\"760\" font-size=\"420\" text-anchor=\"middle\" fill=\"#FFFFFF\">\(count)</text></svg>"
    }
}

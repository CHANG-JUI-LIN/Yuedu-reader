import CloudKit
import Foundation
import Testing
@testable import yuedu_app

/// MetricKit disk-write reports on `ICloudSyncManager.uploadData` (3.0.2–3.0.3): with a full
/// iCloud every sync pass wrote the 14–34 MB source library to a temporary file, the save
/// failed with CKError 25 (`quotaExceeded`), and the next pass seconds later wrote it again —
/// up to 11.8 GB in one process.
@Suite("iCloud upload throttle")
struct ICloudUploadThrottleTests {
    /// A clock the test moves by hand.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private func makeThrottle(_ clock: Clock, defaults: UserDefaults) -> ICloudUploadThrottle {
        ICloudUploadThrottle(defaults: defaults, key: "hold", now: { clock.now })
    }

    private func freshDefaults() -> UserDefaults {
        let name = "ICloudUploadThrottleTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func uploadPass(_ throttle: ICloudUploadThrottle, refusal: CKError?) async -> Error? {
        do {
            try await ICloudSyncManager.writeAssetAndSend(
                Data(repeating: 7, count: 4096),
                recordName: "book_sources_v2",
                throttle: throttle
            ) { _ in
                try await throttle.send {
                    if let refusal { throw refusal }
                }
            }
            return nil
        } catch {
            return error
        }
    }

    private var uploadWrites: Int {
        DiskWriteTally.total(ICloudSyncManager.uploadDiskWriteTallyName).count
    }

    @Test func fullICloudStopsRewritingTheUploadFile() async {
        let clock = Clock()
        let throttle = makeThrottle(clock, defaults: freshDefaults())
        let before = uploadWrites

        for _ in 0..<3 {
            let error = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
            guard case .iCloudFull? = error as? ICloudSyncError else {
                Issue.record("expected iCloudFull, got \(String(describing: error))")
                return
            }
            clock.advance(5)
        }
        #expect(uploadWrites - before == 1)
    }

    @Test func quotaHoldDoublesUpToADayAndEndsWhenASaveGoesThrough() async {
        let clock = Clock()
        let defaults = freshDefaults()
        let throttle = makeThrottle(clock, defaults: defaults)

        _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        #expect(throttle.currentHold?.quotaInterval == ICloudUploadThrottle.firstQuotaInterval)
        clock.advance(ICloudUploadThrottle.firstQuotaInterval + 1)
        #expect(throttle.currentHold == nil)

        _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        #expect(throttle.currentHold?.quotaInterval == ICloudUploadThrottle.firstQuotaInterval * 2)

        // Survives a relaunch.
        #expect(makeThrottle(clock, defaults: defaults).currentHold?.kind == .quotaExceeded)

        for _ in 0..<8 {
            clock.advance(ICloudUploadThrottle.longestQuotaInterval + 1)
            _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        }
        #expect(throttle.currentHold?.quotaInterval == ICloudUploadThrottle.longestQuotaInterval)

        clock.advance(ICloudUploadThrottle.longestQuotaInterval + 1)
        #expect(await uploadPass(throttle, refusal: nil) == nil)
        #expect(throttle.currentHold == nil)
        #expect(defaults.data(forKey: "hold") == nil)
    }

    @Test func aSyncTheUserStartsTriesAgainAtOnce() async {
        let clock = Clock()
        let throttle = makeThrottle(clock, defaults: freshDefaults())
        _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        let before = uploadWrites

        throttle.liftQuotaHold()
        #expect(await uploadPass(throttle, refusal: nil) == nil)
        #expect(uploadWrites - before == 1)
    }

    @Test func retryAfterIsHonoredAndOnlyWhenGiven() async {
        let clock = Clock()
        let throttle = makeThrottle(clock, defaults: freshDefaults())

        let limited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: NSNumber(value: 30)])
        _ = await uploadPass(throttle, refusal: limited)
        #expect(throttle.currentHold?.kind == .retryLater)
        let before = uploadWrites
        #expect(await uploadPass(throttle, refusal: nil) != nil)
        #expect(uploadWrites == before)

        // A user-started sync does not override a server's own "come back later".
        throttle.liftQuotaHold()
        #expect(throttle.currentHold?.kind == .retryLater)

        clock.advance(31)
        #expect(await uploadPass(throttle, refusal: nil) == nil)

        // Without a retry time nothing is held: the next pass tries as before.
        _ = await uploadPass(throttle, refusal: CKError(.serviceUnavailable))
        #expect(throttle.currentHold == nil)
    }

    /// A rate-limit hold with no quota hold before it leaves `quotaInterval` at 0; a full
    /// iCloud after it starts at an hour, not at 0 × 2.
    @Test func quotaAfterARateLimitStartsAtAnHour() async {
        let clock = Clock()
        let throttle = makeThrottle(clock, defaults: freshDefaults())
        let limited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: NSNumber(value: 30)])
        _ = await uploadPass(throttle, refusal: limited)
        clock.advance(31)

        _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        #expect(throttle.currentHold?.kind == .quotaExceeded)
        #expect(throttle.currentHold?.quotaInterval == ICloudUploadThrottle.firstQuotaInterval)
        let before = uploadWrites
        clock.advance(5)
        _ = await uploadPass(throttle, refusal: CKError(.quotaExceeded))
        #expect(uploadWrites == before)
    }
}

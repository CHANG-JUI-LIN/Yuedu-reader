import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// What a 2026-10-05 device trace found behind dropped frames in tapped and swiped
/// page turns, pinned so it cannot quietly come back.
@Suite("Reader page turn smoothness", .serialized)
@MainActor
struct ReaderPageTurnSmoothnessTests {
    @Test("UIKit's curl tap-to-turn is off, its curl pan is not")
    func curlTapRecognizerIsDisabled() {
        let curl = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        _ = curl.view
        let taps = curl.gestureRecognizers.filter { $0 is UITapGestureRecognizer }
        #expect(!taps.isEmpty, "UIKit no longer gives a curl controller a tap recognizer")
        #expect(taps.allSatisfy { $0.isEnabled })

        PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .curl).disableBuiltInTapToTurn(on: curl)

        #expect(taps.allSatisfy { !$0.isEnabled })
        let pans = curl.gestureRecognizers.filter { $0 is UIPanGestureRecognizer }
        #expect(!pans.isEmpty)
        #expect(pans.allSatisfy { $0.isEnabled })
    }

    @Test("the frame-rate request lasts while any turn still holds it")
    func frameRateRequestIsHeldUntilTheLastTurnEnds() {
        let request = ReaderTurnFrameRateRequest()
        #expect(!request.isActive)
        request.begin()
        request.begin()
        request.end()
        #expect(request.isActive)
        request.end()
        #expect(!request.isActive)
        // An unpaired end must not leave the next turn without its request.
        request.end()
        request.begin()
        #expect(request.isActive)
        request.end()
        #expect(!request.isActive)
    }
}

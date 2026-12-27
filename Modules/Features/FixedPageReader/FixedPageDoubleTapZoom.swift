import UIKit
import VisionKit

// MARK: - Double tap to zoom

/// The double tap that zooms. A type of its own so the reader's single tap can wait
/// for exactly this recognizer (`FixedPageReaderControlTapDelegate`) and nothing else.
final class FixedPageDoubleTapZoomGestureRecognizer: UITapGestureRecognizer {
    private let gate = FixedPageDoubleTapZoomGate()

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        numberOfTapsRequired = 2
        delegate = gate
    }
}

/// Keeps the double tap out of the touches it must not see: taps on a control such as
/// the retry button, and every touch while double-tap zoom is off in settings. A
/// recognizer that never receives a touch is never waited for, so switching the
/// setting off makes the single tap act at once — in a reader that is already open too.
@MainActor
final class FixedPageDoubleTapZoomGate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        Self.acceptsDoubleTap(isEnabled: GlobalSettings.shared.fixedPageDoubleTapToZoom, on: touch.view)
    }

    static func acceptsDoubleTap(isEnabled: Bool, on view: UIView?) -> Bool {
        isEnabled && FixedPageReaderControlTapDelegate.acceptsReaderTap(on: view)
    }
}

extension ImageAnalysisInteraction {
    /// Shows or hides the Live Text button — except while its text is picked out: the
    /// button is then the reader's way back out of that, so it stays.
    func setLiveTextButtonHidden(_ hidden: Bool) {
        guard !selectableItemsHighlighted else { return }
        setSupplementaryInterfaceHidden(hidden, animated: true)
    }
}

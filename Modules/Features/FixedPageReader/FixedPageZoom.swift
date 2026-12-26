import CoreGraphics
import QuartzCore

// MARK: - Zoom pieces shared by both layouts
//
// A fixed page zooms with a pinch or a double tap, in the paged and the webtoon
// layout alike. The reader's single tap (turn the page, bring up the controls) waits
// for that double tap to fail, or the first tap of every double tap would act on its
// own; and a double tap switched off in settings must not keep it waiting.

enum FixedPageZoom {
    /// Largest zoom, as a multiple of the fitted size.
    static let maximumScale: CGFloat = 5
    /// Where a double tap on a fitted page zooms to.
    static let doubleTapScale: CGFloat = 2

    /// Zoomed in, past what a spring-back or rounding leaves behind at the fitted size.
    static func isZoomedIn(_ scale: CGFloat) -> Bool {
        scale > 1.01
    }

    /// Live Text's button sits on every page. It shows with the reader's controls and
    /// goes with them, as in Aidoku; zoomed in it goes too, so it never covers what is
    /// being read.
    static func showsLiveTextButton(controlsShown: Bool, zoomScale: CGFloat) -> Bool {
        controlsShown && !isZoomedIn(zoomScale)
    }
}

enum FixedPageAutoScroll {
    /// Points to scroll in one display-link frame.
    ///
    /// `autoScrollSpeed` was tuned as a step per 60Hz frame, the only rate an
    /// iPhone gave this link before Info.plist unlocked ProMotion. Scaling by the
    /// frame's real interval keeps that distance per second at 120Hz instead of
    /// doubling it.
    static func step(speedSetting: Int, frameInterval: CFTimeInterval) -> CGFloat {
        CGFloat(max(1, speedSetting)) * 0.8 * CGFloat(frameInterval * 60)
    }
}

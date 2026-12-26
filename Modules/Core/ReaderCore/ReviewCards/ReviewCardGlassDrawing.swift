#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

extension ReviewCardImage {
    /// The still stand-in for the card's glass, in the current UIKit context: what a picture
    /// of a page draws under the card's text (`ReviewCardGlassDrawing.baked`).
    func drawGlassStandIn(in rect: CGRect) {
        for panel in glassPanels {
            let placed = panel.placed(in: rect, imageSize: size)
            let path = PlatformBezierPath(roundedRect: placed.rect, cornerRadius: placed.cornerRadius)
            // The live glass shows the page through it, barely lifted, with a bright rim: on
            // a paper page it reads as the paper. A denser fill turned the card a white slab
            // on every curl back page (#69).
            PlatformColor.white.withAlphaComponent(isNight ? 0.06 : 0.1).setFill()
            path.fill()
            PlatformColor.white.withAlphaComponent(isNight ? 0.18 : 0.8).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }
}

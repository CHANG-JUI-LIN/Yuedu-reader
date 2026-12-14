#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 頁面右上角的書籤緞帶：這一頁有書籤，這一頁就掛著它——不管書籤是從頂部按鈕、
/// 觸控區還是下拉加的。
///
/// 形狀只有一份（`frame(in:)` + `path(in:)`），畫法有兩條：
/// - **快照**走 Core Graphics，由 `ReaderPageBars.draw` 跟頁眉頁腳一起畫進頁面。
///   仿真翻頁的背面、覆蓋翻頁的截圖、自動閱讀的揭幕圖都是 `renderPage` 畫出來的
///   圖，不是活的 view；緞帶只有畫在這裡，才會在每一種翻頁動畫裡跟著頁走。
/// - **螢幕上那一頁**用 `ReaderBookmarkRibbonView`，因為它得動：加書籤時從頁頂
///   慢慢長出來、移除時縮回去，下拉時跟著手指走。為這個重畫整頁（整頁 CTFrameDraw）
///   每一幀都做不起。
/// 所以活的頁面畫 bars 時要先 `removingBookmarkRibbon()`，不然會兩條各畫一次。
enum ReaderBookmarkRibbon {
    static let width: CGFloat = 16
    /// Page top edge → the tips of the notch. Ends above the header line, whose
    /// chapter name sits at the left and never reaches this corner anyway.
    static let length: CGFloat = 60
    /// Page right edge → the ribbon's right edge. Far enough in that the rounded
    /// screen corner of a full-screen page shaves only the ribbon's top few points.
    static let trailingInset: CGFloat = 32
    static let notchDepth: CGFloat = 6
    /// The top bar's filled bookmark is SwiftUI `.orange`, which is this colour.
    static var color: PlatformColor { .systemOrange }

    /// Where the ribbon hangs on a page with these bounds.
    static func frame(in pageBounds: CGRect) -> CGRect {
        CGRect(
            x: pageBounds.maxX - trailingInset - width,
            y: pageBounds.minY,
            width: width,
            height: length
        )
    }

    /// A strip of ribbon cut with a V at its free end, in UIKit coordinates.
    static func path(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - notchDepth))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    /// The fully hung ribbon, for snapshots. `pageBounds` in UIKit coordinates.
    static func draw(in pageBounds: CGRect, context ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path(in: frame(in: pageBounds)))
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Opacity at a given reveal. Fades in over the first part of the slide so the
    /// notch does not arrive as a hard-edged sliver.
    static func alpha(forReveal reveal: CGFloat) -> CGFloat {
        min(max(reveal, 0) * 1.6, 1)
    }

    /// How far the strip is pulled up into the page top at a given reveal.
    static func retraction(forReveal reveal: CGFloat) -> CGFloat {
        (1 - min(max(reveal, 0), 1)) * length
    }
}

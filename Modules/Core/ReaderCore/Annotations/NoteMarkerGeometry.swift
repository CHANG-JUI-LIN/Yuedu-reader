import CoreGraphics

/// 筆記圓圈標記的幾何。分頁與捲動兩條渲染路徑共用同一份，避免兩邊各長一套尺寸。
enum NoteMarkerGeometry {
    /// 圓圈直徑。比 44pt 小，所以命中判定會另外把它撐到 `minimumTapSize`。
    static let diameter: CGFloat = 22
    /// 圓圈與被標註文字之間的間距。
    static let gap: CGFloat = 3
    /// 命中範圍：圓圈本身只有 22pt，手指按不準，判定時撐到 HIG 的最小點擊尺寸。
    static let minimumTapSize: CGFloat = 44

    /// 由被標註文字第一個字的 rect，算出圓圈要畫在哪。
    ///
    /// 橫排：文字起點正上方，圓心對齊起點左緣（一半壓在左邊界外，和設計稿一致）。
    /// 直排：文字起點右側，圓心對齊該欄頂端——直排的「上方」在版面上是右邊。
    static func badgeRect(anchoredTo anchor: CGRect, isVertical: Bool) -> CGRect {
        let size = CGSize(width: diameter, height: diameter)
        if isVertical {
            return CGRect(
                origin: CGPoint(
                    x: anchor.maxX + gap,
                    y: anchor.minY - diameter / 2
                ),
                size: size
            )
        }
        return CGRect(
            origin: CGPoint(
                x: anchor.minX - diameter / 2,
                y: anchor.minY - diameter - gap
            ),
            size: size
        )
    }

    /// 命中範圍：圓圈置中撐大到 `minimumTapSize`。
    static func tapRect(for badgeRect: CGRect) -> CGRect {
        let inset = (minimumTapSize - diameter) / 2
        return badgeRect.insetBy(dx: -inset, dy: -inset)
    }
}

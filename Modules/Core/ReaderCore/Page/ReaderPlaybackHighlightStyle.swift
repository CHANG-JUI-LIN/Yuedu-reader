#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// How a page washes the text it is asked to show: a search hit in its own fixed wash,
/// whatever 朗讀高亮 says (a hit nobody can see is a jump to nowhere); narration as 朗讀高亮
/// sets it, its colour or its 底色框, or not at all when it is off.
struct ReaderPlaybackHighlightStyle: Equatable {
    /// 朗讀高亮's settings, as `GlobalSettings` holds them.
    struct Settings: Equatable {
        var enabled: Bool
        var colorHex: UInt32
        var boxEnabled: Bool
        var boxStyleRaw: Int
        var boxColorHex: UInt32

        @MainActor static var current: Settings {
            let settings = GlobalSettings.shared
            return Settings(enabled: settings.ttsHighlightEnabled, colorHex: settings.ttsHighlightColorHex,
                            boxEnabled: settings.ttsHighlightBoxEnabled, boxStyleRaw: settings.ttsHighlightBoxStyleRaw,
                            boxColorHex: settings.ttsHighlightBoxColorHex)
        }
    }

    /// The wash, when no box is drawn.
    let fillColor: PlatformColor
    /// The 底色框 drawn instead of the wash.
    let box: (style: ReaderHighlightBox.Style, color: PlatformColor)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fillColor == rhs.fillColor && lhs.box?.style == rhs.box?.style && lhs.box?.color == rhs.box?.color
    }

    /// nil when nothing is to be drawn.
    static func resolve(isSearchHit: Bool, settings: Settings) -> ReaderPlaybackHighlightStyle? {
        if isSearchHit {
            return ReaderPlaybackHighlightStyle(fillColor: DSUIColor.readerSearchHit, box: nil)
        }
        guard settings.enabled else { return nil }
        let fill = PlatformColor(rgbHex: settings.colorHex).withAlphaComponent(0.28)
        guard settings.boxEnabled else { return ReaderPlaybackHighlightStyle(fillColor: fill, box: nil) }
        return ReaderPlaybackHighlightStyle(
            fillColor: fill,
            box: (ReaderHighlightBox.Style(rawValue: settings.boxStyleRaw) ?? .gradientPill,
                  PlatformColor(rgbHex: settings.boxColorHex))
        )
    }
}

#if canImport(UIKit)
/// The spoken sentence's wash on a browser page, in a view of its own the size of the
/// sentence: it changes once per sentence, and repainting the page's text through its
/// `draw(_:)` that often, or a page-sized surface, is a cost the reader can feel.
final class ReaderPlaybackWashView: UIView {
    private(set) var style: ReaderPlaybackHighlightStyle?
    /// In the superview's coordinates.
    private(set) var rects: [CGRect] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    func show(_ rects: [CGRect], style: ReaderPlaybackHighlightStyle) {
        guard let union = rects.dropFirst().reduce(rects.first, { $0?.union($1) }) else {
            clear()
            return
        }
        self.rects = rects
        self.style = style
        frame = union.integral
        isHidden = false
        setNeedsDisplay()
    }

    func clear() {
        rects = []
        style = nil
        isHidden = true
    }

    override func draw(_ rect: CGRect) {
        guard let style, let context = UIGraphicsGetCurrentContext() else { return }
        let local = rects.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        if let box = style.box {
            for rect in local {
                ReaderHighlightBox.fill(rect: rect, baseColor: box.color, style: box.style, in: context)
            }
        } else {
            context.setFillColor(style.fillColor.cgColor)
            for rect in local {
                context.addPath(PlatformBezierPath(roundedRect: rect, cornerRadius: 3).cgPath)
            }
            context.fillPath()
        }
    }
}
#endif

import UIKit
import YueduCoreText

/// The row of a scroll-mode chapter standing on its placeholder (`ScrollChapterPlaceholder`).
/// One VoiceOver element reading the title and the message; activating it opens the reading
/// tools, as activating a row of text does: on a chapter that failed this row can be all
/// there is on screen.
final class ScrollChapterPlaceholderCell: UICollectionViewCell {
    static let reuseIdentifier = "ScrollChapterPlaceholderCell"

    /// VoiceOver's activate: the reader's centre tap.
    var onAccessibilityMenu: (() -> Void)?
    private(set) var placeholder: ScrollChapterPlaceholder?
    /// The chapter gap above the row's text, as last configured.
    private(set) var leadingSpacing: CGFloat = 0
    private let drawView = PlaceholderDrawView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(drawView)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityHint = localized("點兩下展開閱讀工具")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `leadingSpacing`: the gap parting the chapter from the one before, above a horizontal
    /// row. A vertical row stands against the cell's left edge, the gap on its right, as
    /// `BrowserScrollTileCell` places a vertical tile.
    func configure(_ placeholder: ScrollChapterPlaceholder, horizontalInset: CGFloat,
                   leadingSpacing: CGFloat, verticalInset: CGFloat) {
        let changed = self.placeholder !== placeholder
        self.placeholder = placeholder
        self.leadingSpacing = leadingSpacing
        drawView.placeholder = placeholder
        drawView.frame = placeholder.writingMode.isVertical
            ? CGRect(origin: CGPoint(x: 0, y: verticalInset), size: placeholder.size)
            : CGRect(origin: CGPoint(x: horizontalInset, y: leadingSpacing), size: placeholder.size)
        if changed { drawView.setNeedsDisplay() }
        accessibilityLabel = placeholder.accessibilityLabel
    }

    override func accessibilityActivate() -> Bool {
        guard let onAccessibilityMenu else { return false }
        onAccessibilityMenu()
        return true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        placeholder = nil
        drawView.placeholder = nil
        drawView.setNeedsDisplay()
        accessibilityLabel = nil
        onAccessibilityMenu = nil
    }

    private final class PlaceholderDrawView: UIView {
        var placeholder: ScrollChapterPlaceholder?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func draw(_ rect: CGRect) {
            guard let placeholder, let context = UIGraphicsGetCurrentContext() else { return }
            placeholder.draw(in: context)
        }
    }
}

@MainActor
private func placeholderPreviewCell(_ kind: ReaderScrollEngine.ChapterPlaceholder) -> ScrollChapterPlaceholderCell {
    let settings = ReaderRenderSettings(theme: "paper", textColor: .black, backgroundColor: .white,
        fontSize: 18, lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 6, letterSpacing: 0,
        marginH: 20, marginV: 20, footerHeight: 0, contentInsets: .zero)
    let placeholder = ScrollChapterPlaceholder(chapterIndex: 0, kind: kind, title: "第一章", settings: settings,
                                               contentWidth: 350)
    let cell = ScrollChapterPlaceholderCell(frame: CGRect(x: 0, y: 0, width: 390, height: placeholder.size.height))
    cell.configure(placeholder, horizontalInset: 20, leadingSpacing: 0, verticalInset: 0)
    return cell
}

#Preview("載入中") { placeholderPreviewCell(.loading) }

#Preview("章節載入失敗") { placeholderPreviewCell(.failed) }

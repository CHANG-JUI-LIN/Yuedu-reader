import SwiftUI
import UIKit
import YueduCoreText

/// What a settings page previews a style on (`ReaderStylePreview.layout`): the lines and the
/// settings they are laid out under.
struct ReaderStylePreviewRequest: Equatable {
    var title: String?
    var text: String
    var settings: ReaderRenderSettings
}

/// A style previewed on a few lines as a reader page draws them (`ReaderStylePreview`): laid out
/// at the width it is given, as tall as the lines. A change lays them out again; the last layout
/// stays on screen until the next one lands.
struct ReaderStylePreviewBox<Empty: View>: View {
    let request: ReaderStylePreviewRequest
    /// Room on every side of the lines for what a style draws past them: a picture moved by its
    /// offset, a bubble's padding.
    var contentInset: CGFloat = 0
    /// Shown when the lines lay out to nothing (a hidden title).
    @ViewBuilder var empty: () -> Empty

    @State private var width: CGFloat = 0
    @State private var preview: ReaderStylePreview?

    private struct Key: Equatable {
        let request: ReaderStylePreviewRequest
        let width: CGFloat
    }

    var body: some View {
        Group {
            if let preview, preview.isEmpty {
                empty()
            } else if let preview {
                // The lines take their own height in the row, as on a page; what a bubble may
                // paint past its box hangs over the row's padding instead of pushing it apart.
                ReaderStylePreviewCanvas(preview: preview, contentInset: contentInset)
                    .frame(height: preview.drawnHeight + contentInset * 2)
                    .padding(.top, -preview.inkAbove)
                    .padding(.bottom, -preview.inkBelow)
            } else {
                ProgressView()
                    .padding(.vertical, DSSpacing.xl)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: Key(request: request, width: width)) {
            let columnWidth = width - contentInset * 2
            guard columnWidth > 0 else { return }
            do {
                let laidOut = try await ReaderStylePreview.layout(title: request.title, text: request.text,
                                                                   settings: request.settings, width: columnWidth)
                guard !Task.isCancelled else { return }
                preview = laidOut
            } catch is CancellationError {
                return
            } catch {
                // The last layout stays; the lines are the app's own, so a failure is a defect.
                AppLogger.render("settings style preview layout failed", context: ["error": String(describing: error)])
            }
        }
    }
}

extension ReaderStylePreviewBox where Empty == EmptyView {
    init(request: ReaderStylePreviewRequest, contentInset: CGFloat = 0) {
        self.init(request: request, contentInset: contentInset) { EmptyView() }
    }
}

struct ReaderStylePreviewCanvas: UIViewRepresentable {
    let preview: ReaderStylePreview
    let contentInset: CGFloat

    /// 文字底線 is drawn over the layout, not part of it, and drawing observes no setting
    /// (`GlobalSettingsSnapshot`): the owner's body reads it here, so that a change draws again.
    private let underline: ReaderTextUnderline?

    init(preview: ReaderStylePreview, contentInset: CGFloat) {
        self.preview = preview
        self.contentInset = contentInset
        let settings = GlobalSettings.shared
        underline = settings.readerTextUnderlineDecorationEnabled ? ReaderTextUnderline(
            colorHex: settings.readerTextUnderlineDecorationColorHex,
            thickness: CGFloat(settings.readerTextUnderlineThickness),
            offset: CGFloat(settings.readerTextUnderlineOffset),
            style: settings.readerTextUnderlineStyle) : nil
    }

    func makeUIView(context: Context) -> ReaderStylePreviewView {
        ReaderStylePreviewView()
    }

    func updateUIView(_ view: ReaderStylePreviewView, context: Context) {
        view.contentInset = contentInset
        view.underline = underline
        view.preview = preview
    }
}

/// Draws a `ReaderStylePreview` as a page draws its display list (`ReaderDisplayListDrawer`):
/// the package's text, CSS boxes and pictures, then the reader's own decorations.
final class ReaderStylePreviewView: UIView {
    var preview: ReaderStylePreview? {
        didSet { setNeedsDisplay() }
    }
    var contentInset: CGFloat = 0 {
        didSet { if contentInset != oldValue { setNeedsDisplay() } }
    }

    var underline: ReaderTextUnderline? {
        didSet { if underline != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        // A custom-drawn view scrolled out of a List and back is redrawn, not stretched.
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let preview, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.translateBy(x: contentInset, y: contentInset + preview.inkAbove)
        ReaderDisplayListDrawer.draw(preview.displayList, in: context, skipAuthoredBackgroundPaint: true,
                                     underlines: ReaderTextUnderlineLines(preview.displayList.items, style: underline))
        context.restoreGState()
    }
}

#Preview {
    List {
        ReaderStylePreviewBox(request: ReaderStylePreviewRequest(
            title: "第一章 初入江湖",
            text: "「你今天怎麼這麼早？」\n「睡不著，就先過來了。」",
            settings: ReaderRenderSettings(
                theme: "preview", textColor: .label, backgroundColor: .systemBackground,
                fontSize: 17, lineHeightMultiple: 1.2, lineSpacing: 0, paragraphSpacing: 8,
                letterSpacing: 0, marginH: 0, marginV: 0, footerHeight: 0, contentInsets: .zero,
                dialogueBubbleStyle: ReaderDialogueBubbleStyle(isEnabled: true))))
    }
}

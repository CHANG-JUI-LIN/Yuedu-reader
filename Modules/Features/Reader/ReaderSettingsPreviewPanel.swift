import SwiftUI
import YueduCoreText
import YueduCoreTextTypography

/// 閱讀設定's preview: the text of the page behind the sheet from its first
/// paragraph on (`ReaderSettingsPassage`), laid out as a page of a TXT book (`ReaderStylePreview`)
/// under the settings of the page behind the sheet, at their real size and in the page's writing
/// mode. What the panel has no room for fades out.
///
/// The settings are the reader's own values: a book's stylesheet, which 套用書本間距 lets win on
/// the page, is not read here.
struct ReaderSettingsPreviewPanel: View {
    /// What the reader lays its pages out under (`ReaderView.readerRenderSettings`).
    let settings: ReaderRenderSettings
    /// 左右邊距 as set.
    let marginH: CGFloat
    /// The words as the page shows them, then the same begun further and further back, for where
    /// the first do not fill the panel. Nil on a page of no words, which gets the app's own lines,
    /// and while a setting is laying the chapter out again.
    var passage: [String]?

    static let height: CGFloat = 220
    private static let topPadding: CGFloat = 26
    private static let bottomPadding: CGFloat = 22
    private static let fadeLength: CGFloat = 44

    @State private var panelWidth: CGFloat = 0
    @State private var preview: ReaderStylePreview?
    /// The last words `passage` gave: they stay while the chapter is laid out again.
    @State private var lastPassage: [String]?
    /// Which of `texts` fills the panel. It only grows, so that the text does not begin elsewhere
    /// at each step of a slider.
    @State private var opening = 0

    /// What the lines are laid out from: a change of anything in it lays them out again.
    private struct Key: Equatable {
        let settings: ReaderRenderSettings
        let texts: [String]
        let width: CGFloat
    }

    private var texts: [String] {
        passage ?? lastPassage ?? [localized("ReaderSettings.Preview.Sample")]
    }

    /// 左右邊距 as this panel has room for: one set on a wide page can be more than half of it.
    private var sideMargin: CGFloat {
        ReaderReadableWidthPolicy.effectiveMargin(marginH, pageWidth: panelWidth)
    }

    private var textWidth: CGFloat { panelWidth - sideMargin * 2 }

    private var isVertical: Bool { settings.writingMode.isVertical }

    var body: some View {
        Color(platformColor: settings.backgroundColor)
            .frame(height: Self.height)
            // On the panel itself, under the lines: an element around them would be as large as all
            // of them, over the settings below what the panel cuts off.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(texts[min(opening, texts.count - 1)])
            .accessibilityAddTraits(.isStaticText)
            // Lines run down from the top, vertical columns leftwards from the right edge.
            .overlay(alignment: isVertical ? .topTrailing : .topLeading) {
                if let preview {
                    ReaderStylePreviewCanvas(preview: preview, contentInset: 0)
                        .frame(width: preview.width, height: preview.drawnHeight)
                        .padding(.horizontal, sideMargin)
                        .padding(.top, Self.topPadding - preview.inkAbove)
                        .frame(width: panelWidth, height: Self.height, alignment: isVertical ? .topTrailing : .topLeading)
                        .mask { fade(hidesRest: overflows(preview)) }
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
            .onChange(of: passage, initial: true) { _, words in
                if let words { lastPassage = words }
            }
            .task(id: Key(settings: settings, texts: texts, width: textWidth)) {
                await layOut(width: textWidth)
            }
    }

    private func overflows(_ preview: ReaderStylePreview) -> Bool {
        isVertical ? preview.width > textWidth
            : preview.height > Self.height - Self.topPadding - Self.bottomPadding
    }

    /// Shows the panel down to its bottom padding — in vertical writing, leftwards to its margin —
    /// and fades the last of that where there is more text than fits.
    private func fade(hidesRest: Bool) -> some View {
        let length = isVertical ? panelWidth : Self.height
        let end = hidesRest && length > 0 ? 1 - (isVertical ? sideMargin : Self.bottomPadding) / length : 1
        let start = hidesRest && length > 0 ? max(0, end - Self.fadeLength / length) : 1
        return LinearGradient(stops: [.init(color: .black, location: start), .init(color: .clear, location: end)],
                              startPoint: isVertical ? .trailing : .top, endPoint: isVertical ? .leading : .bottom)
    }

    /// The last layout stays on screen until the next one lands.
    private func layOut(width: CGFloat) async {
        guard width > 0 else { return }
        do {
            let texts = texts
            for index in min(opening, texts.count - 1)..<texts.count {
                let laidOut = try await ReaderStylePreview.layout(
                    title: nil, text: texts[index], settings: settings, width: width,
                    verticalColumnHeight: isVertical ? Self.height - Self.topPadding - Self.bottomPadding : nil)
                guard !Task.isCancelled else { return }
                guard overflows(laidOut) || index == texts.count - 1 else { continue }
                opening = index
                preview = laidOut
                return
            }
        } catch is CancellationError {
            return
        } catch {
            // The lines are written as the app's own chapter, so a failure is a defect.
            AppLogger.render("reading settings preview layout failed", context: ["error": String(describing: error)])
        }
    }
}

#Preview("橫排與直排") {
    VStack(spacing: 0) {
        ForEach([ReaderWritingMode.horizontal, .verticalRTL], id: \.self) { mode in
            ReaderSettingsPreviewPanel(
                settings: ReaderRenderSettings(
                    theme: "preview", textColor: .label, backgroundColor: .secondarySystemBackground,
                    fontSize: 18, lineHeightMultiple: 1.65, lineSpacing: 11.7, paragraphSpacing: 14.4,
                    letterSpacing: 0, marginH: 24, marginV: 16, footerHeight: 0, contentInsets: .zero,
                    writingMode: mode),
                marginH: 24)
        }
    }
}

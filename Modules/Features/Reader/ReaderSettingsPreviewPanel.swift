import SwiftUI
import UIKit
import YueduCoreText

/// 閱讀設定's preview: a few paragraphs from the middle of the open book
/// (`ReaderSettingsPassage`), laid out as a page of a TXT book (`ReaderStylePreview`)
/// under the settings of the page behind the sheet, at their real size and in the page's writing
/// mode. What the panel has no room for is cut off at its edge.
///
/// The settings are the reader's own values: a book's stylesheet, which 套用書本間距 lets win on
/// the page, is not read here.
struct ReaderSettingsPreviewPanel: View {
    /// What the reader lays its pages out under (`ReaderView.readerRenderSettings`).
    let settings: ReaderRenderSettings
    /// 左右邊距 as set.
    let marginH: CGFloat
    /// The paragraphs, before 繁簡; nil from a book that has no text to show, which gets the
    /// app's own lines.
    var loadPassage: () async -> String? = { nil }

    static let height: CGFloat = 220
    private static let topPadding: CGFloat = 26
    private static let bottomPadding: CGFloat = 22

    @State private var panelWidth: CGFloat = 0
    @State private var preview: ReaderStylePreview?
    /// Empty until the book's paragraphs are read, so that no other text shows first.
    @State private var text = ""

    /// What the lines are laid out from: a change of anything in it lays them out again.
    private struct Key: Equatable {
        let settings: ReaderRenderSettings
        let text: String
        let width: CGFloat
    }

    private var isVertical: Bool { settings.writingMode.isVertical }

    var body: some View {
        Color(uiColor: settings.backgroundColor)
            .frame(height: Self.height)
            // Lines run down from the top, vertical columns leftwards from the right edge.
            .overlay(alignment: isVertical ? .topTrailing : .topLeading) {
                if let preview {
                    ReaderStylePreviewCanvas(preview: preview, contentInset: 0)
                        .frame(width: preview.width, height: preview.drawnHeight)
                        .padding(.horizontal, marginH)
                        .padding(.top, Self.topPadding - preview.inkAbove)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
            .task(id: settings.textConversion) {
                let passage = await loadPassage()
                guard !Task.isCancelled else { return }
                text = passage?.converted(to: settings.textConversion)
                    ?? localized("ReaderSettings.Preview.Sample")
            }
            .task(id: Key(settings: settings, text: text, width: panelWidth - marginH * 2)) {
                await layOut(width: panelWidth - marginH * 2)
            }
    }

    /// The last layout stays on screen until the next one lands.
    private func layOut(width: CGFloat) async {
        guard width > 0, !text.isEmpty else { return }
        do {
            let laidOut = try await ReaderStylePreview.layout(
                title: nil, text: text, settings: settings, width: width,
                verticalColumnHeight: isVertical ? Self.height - Self.topPadding - Self.bottomPadding : nil)
            guard !Task.isCancelled else { return }
            preview = laidOut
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

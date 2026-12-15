import SwiftUI

/// A book open in the window: one page at a time, turned with the arrow keys, Page Up and Down,
/// the space bar or a click on either half of the page (`MacReaderPageView`).
struct MacReaderView: View {
    let reader: MacReaderSession
    let onClose: () -> Void
    @State private var showsContents = false

    var body: some View {
        Group {
            if let failure = reader.failure {
                ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed",
                                       description: Text(failure))
            } else {
                MacReaderPage(
                    content: reader.content,
                    pageText: reader.pageText,
                    background: reader.pageBackground,
                    onSizeSettled: { size in Task { await reader.layOut(at: size) } },
                    onTurn: turn,
                    onAppearanceChange: { reader.appearanceChanged(to: $0) }
                )
            }
        }
        .navigationTitle(reader.title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: onClose) {
                    Label(localized("返回書架"), systemImage: "chevron.backward")
                }
                .help(localized("返回書架"))
            }
            ToolbarItem {
                Button { showsContents.toggle() } label: {
                    Label(localized("目錄"), systemImage: "list.bullet")
                }
                .help(localized("目錄"))
                .popover(isPresented: $showsContents, arrowEdge: .bottom) {
                    contents
                }
            }
            ToolbarItem(placement: .status) {
                Text(reader.progress, format: .percent.precision(.fractionLength(1)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(localized("閱讀進度"))
                    .accessibilityValue(reader.progress.formatted(.percent.precision(.fractionLength(1))))
            }
        }
    }

    /// The spine's chapters; picking one opens it at its first page.
    private var contents: some View {
        List(Array(reader.chapterTitles.enumerated()), id: \.offset) { index, title in
            Button {
                showsContents = false
                Task { await reader.openChapter(index) }
            } label: {
                Text(title)
                    .fontWeight(index == reader.position.spineIndex ? .semibold : .regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(index == reader.position.spineIndex ? .isSelected : [])
        }
        .frame(width: 320, height: 420)
    }

    /// The page to the right is the next one, unless the book reads right to left.
    private func turn(_ turn: MacPageTurn) {
        switch turn {
        case .forward: reader.turn(by: 1)
        case .backward: reader.turn(by: -1)
        case .left, .right: reader.turn(by: (turn == .right) != reader.readsRightToLeft ? 1 : -1)
        }
    }
}

#Preview {
    MacReaderPage(content: .loading(chapterTitle: "第一章", position: nil), pageText: "")
        .frame(width: 600, height: 800)
}

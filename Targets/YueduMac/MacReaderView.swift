import SwiftUI

/// A book open in the window: one page at a time, turned with the arrow keys, the space bar
/// or a click on either side of the page.
struct MacReaderView: View {
    let reader: MacReaderSession
    @State private var showsContents = false
    @FocusState private var pageFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let failure = reader.failure {
                    ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed",
                                           description: Text(failure))
                } else {
                    MacReaderPage(content: reader.content, pageText: reader.pageText) { size in
                        Task { await reader.layOut(at: size) }
                    }
                    .onTapGesture(coordinateSpace: .local) { location in
                        turn(towardRight: location.x > geometry.size.width / 2)
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($pageFocused)
        .onAppear { pageFocused = true }
        .onKeyPress(.leftArrow) { turn(towardRight: false); return .handled }
        .onKeyPress(.rightArrow) { turn(towardRight: true); return .handled }
        .onKeyPress(.space) { reader.turn(by: 1); return .handled }
        .toolbar {
            ToolbarItem {
                Button { showsContents.toggle() } label: {
                    Label(localized("目錄"), systemImage: "list.bullet")
                }
                .popover(isPresented: $showsContents, arrowEdge: .bottom) {
                    contents
                }
            }
            ToolbarItem(placement: .status) {
                Text(reader.progress, format: .percent.precision(.fractionLength(1)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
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
        }
        .frame(width: 320, height: 420)
    }

    /// The page to the right is the next one, unless the book reads right to left.
    private func turn(towardRight: Bool) {
        reader.turn(by: towardRight != reader.readsRightToLeft ? 1 : -1)
    }
}

#Preview {
    MacReaderPage(content: .loading(chapterTitle: "第一章", position: nil), pageText: "")
        .frame(width: 600, height: 800)
}

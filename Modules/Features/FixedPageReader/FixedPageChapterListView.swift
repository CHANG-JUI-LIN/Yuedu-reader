import SwiftUI

// MARK: - Table of contents

struct FixedPageChapterListView: View {
    @ObservedObject var state: FixedPageReaderState
    /// Whose 正序／倒序 to read and save.
    let bookID: UUID?
    /// Closes this sheet; not `@Environment(\.dismiss)`, for the reason on
    /// `FixedPageReaderSettingsView.onClose`.
    var onClose: () -> Void
    @State private var chosenOrder: ChapterListOrder?

    private var orderBinding: Binding<ChapterListOrder> {
        ChapterListOrder.binding(chosen: $chosenOrder, for: bookID)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(orderBinding.wrappedValue.arranged(state.chapterListItems)) { item in
                        Button {
                            state.onSelectChapter?(item.index)
                        } label: {
                            HStack {
                                Text(item.title)
                                    .foregroundColor(.primary)
                                    .font(DSFont.subheadline)
                                Spacer()
                                if item.index == state.currentChapterIndex {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .interfaceSectionSurface()
                        .id(item.index)
                    }
                }
                .softScrollEdges()
                // Rows need their own transparent surface too — `scrollContentBackground`
                // only clears the list container. docs/design.md §4.1.
                .scrollContentBackground(.hidden)
                .onAppear {
                    proxy.scrollTo(state.currentChapterIndex, anchor: .center)
                }
                // Rows are `.id`'d by chapter index, so the current one is found in either order.
                .onChange(of: orderBinding.wrappedValue) {
                    proxy.scrollTo(state.currentChapterIndex, anchor: .center)
                }
            }
            .background(PageBackgroundView(scope: .settings).ignoresSafeArea())
            .pageBackgroundToolbar(for: .settings)
            .navigationTitle(localized("目錄"))
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onClose) {
                        Label(localized("關閉"), systemImage: "xmark").labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ChapterListOrderMenu(order: orderBinding)
                }
            }
        }
    }
}

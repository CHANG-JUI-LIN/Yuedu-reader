import SwiftUI

/// The toolbar's 書內搜尋 popover: the words to look for, this book's recent searches, and the
/// results by chapter. The search belongs to the reader (`MacReaderSession.search`), so the last
/// results are still here when the popover opens again. Its texts are the iOS reader's
/// (`ReaderBookSearchView`).
struct MacReaderSearchPanel: View {
    let reader: MacReaderSession
    @Bindable private var search: ReaderBookSearchSession
    @State private var query: String
    @AppStorage private var history: RecentSearchQueries
    @FocusState private var fieldIsFocused: Bool

    init(reader: MacReaderSession) {
        self.reader = reader
        _search = Bindable(wrappedValue: reader.search)
        _query = State(initialValue: reader.search.query)
        _history = AppStorage(wrappedValue: RecentSearchQueries(), reader.searchHistoryKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DSSpacing.sm) {
                TextField(localized("Search Book"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldIsFocused)
                    .onSubmit { reader.runSearch(query) }
                Menu {
                    Toggle(localized("正則表達式"), isOn: $search.options.isRegex)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(localized("搜尋選項"))
                .accessibilityLabel(localized("搜尋選項"))
            }
            .padding(DSSpacing.md)
            Divider()
            content
                .frame(maxHeight: .infinity)
        }
        .frame(width: MacReaderPanelMetrics.size.width, height: MacReaderPanelMetrics.size.height)
        .onAppear { fieldIsFocused = true }
        .onChange(of: query) { _, words in
            // The field emptied: back to the recent searches.
            guard words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !search.query.isEmpty else { return }
            reader.endSearchStepping()
            search.clear()
        }
        .onChange(of: search.options) {
            guard !search.query.isEmpty else { return }
            reader.runSearch(search.query)
        }
    }

    @ViewBuilder
    private var content: some View {
        if search.query.isEmpty {
            recentSearches
        } else {
            switch search.phase {
            case .failed(let error):
                ContentUnavailableView(error.title, systemImage: "exclamationmark.magnifyingglass",
                                       description: Text(error.message))
            case .finished where search.hits.isEmpty:
                ContentUnavailableView(localized("無搜尋結果"), systemImage: "doc.text.magnifyingglass",
                                       description: Text(localized("換個關鍵字再試一次。")))
            case .idle, .searching, .finished:
                results
            }
        }
    }

    @ViewBuilder
    private var recentSearches: some View {
        if history.queries.isEmpty {
            ContentUnavailableView(localized("搜尋書籍"), systemImage: "magnifyingglass",
                                   description: Text(localized("輸入關鍵字搜尋整本書。")))
        } else {
            List {
                Section {
                    ForEach(history.queries, id: \.self) { recent in
                        Button {
                            query = recent
                            reader.runSearch(recent)
                        } label: {
                            Label(recent, systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text(localized("最近搜索"))
                        Spacer()
                        Button(localized("清除")) { history = RecentSearchQueries() }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            status
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.sm)
            ScrollViewReader { proxy in
                List {
                    ForEach(search.sections) { section in
                        Section(section.title) {
                            ForEach(section.rows) { row in
                                hitRow(row)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .onAppear {
                    if let current = search.currentHit { proxy.scrollTo(current.id, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if search.phase == .searching {
            HStack(spacing: DSSpacing.sm) {
                ProgressView(value: Double(search.searchedChapterCount), total: Double(max(search.totalChapterCount, 1))) {
                    Text(String(format: localized("已搜尋 %d／%d 章"), search.searchedChapterCount, search.totalChapterCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button(localized("停止")) { search.stop() }
                    .controlSize(.small)
            }
        } else {
            Text(resultCount)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// How many there are, and that the list stops at the limit when it did.
    private var resultCount: String {
        let count = String(format: localized("共 %d 個結果"), search.hits.count)
        guard search.reachedHitLimit else { return count }
        return count + " · " + String(format: localized("只列出前 %d 個結果。"), ReaderBookSearchSession.hitLimit)
    }

    private func hitRow(_ row: ReaderBookSearchSession.Row) -> some View {
        Button {
            reader.openSearchHit(at: row.index)
        } label: {
            Text(row.hit.snippet.attributed(matchStyle: Self.matchStyle))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .macPanelRow(isCurrent: row.index == search.currentHitIndex)
        .id(row.hit.id)
    }

    private static let matchStyle: AttributeContainer = {
        var style = AttributeContainer()
        style.font = .body.weight(.semibold)
        style.foregroundColor = .accentColor
        return style
    }()
}

/// Steps through the results on the page, in the corner of its bottom margin: ‹ the one before,
/// › the next, and ✕ to stop.
struct MacReaderSearchStepper: View {
    let reader: MacReaderSession

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Button { reader.stepSearch(by: -1) } label: { Image(systemName: "chevron.left") }
                .disabled(reader.search.hitIndex(offsetBy: -1) == nil)
                .help(localized("上一個結果"))
                .accessibilityLabel(localized("上一個結果"))
            Text(String(format: localized("%1$d／%2$d"), (reader.search.currentHitIndex ?? 0) + 1, reader.search.hits.count))
                .monospacedDigit()
            Button { reader.stepSearch(by: 1) } label: { Image(systemName: "chevron.right") }
                .disabled(reader.search.hitIndex(offsetBy: 1) == nil)
                .help(localized("下一個結果"))
                .accessibilityLabel(localized("下一個結果"))
            Button { reader.endSearchStepping() } label: { Image(systemName: "xmark") }
                .help(localized("結束搜尋"))
                .accessibilityLabel(localized("結束搜尋"))
        }
        .macPageChip()
    }
}

extension View {
    /// A small control in a corner of the page's bottom margin.
    func macPageChip() -> some View {
        buttonStyle(.borderless)
            .font(.subheadline)
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.xs)
            .background(.quaternary, in: .capsule)
            .padding(DSSpacing.lg)
    }
}

#Preview {
    MacReaderSearchPanel(reader: MacReaderSession(fileURL: URL(fileURLWithPath: "/preview.epub"), bookID: "preview",
                                                  style: MacReaderAppearance().style, pro: MacProStatus()))
}

import SwiftUI

/// The frame of a toolbar popover that lists places in the book: a small grey title over a line,
/// then the list (Technotes/MacLayout-2026-12-16.md §4.4).
private struct MacReaderPanelFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DSSpacing.sm)
            Divider()
            content
                .frame(maxHeight: .infinity)
        }
        .frame(width: MacReaderPanelMetrics.size.width, height: MacReaderPanelMetrics.size.height)
    }
}

enum MacReaderPanelMetrics {
    static let size = CGSize(width: 320, height: 420)
}

extension View {
    /// A row of a popover's list: the one the reader is at has a rounded grey ground.
    func macPanelRow(isCurrent: Bool) -> some View {
        listRowBackground(
            RoundedRectangle(cornerRadius: DSRadius.md)
                .fill(isCurrent ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
                .padding(.horizontal, DSSpacing.sm)
        )
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

// MARK: - 目錄

/// The spine's chapters; picking one opens it at its first page.
struct MacReaderContentsPanel: View {
    let reader: MacReaderSession

    var body: some View {
        MacReaderPanelFrame(title: localized("目錄")) {
            ScrollViewReader { proxy in
                List(Array(reader.chapterTitles.enumerated()), id: \.offset) { index, title in
                    Button {
                        reader.openPanel = nil
                        reader.jump(to: .chapterStart(index))
                    } label: {
                        Text(title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .macPanelRow(isCurrent: index == reader.position.spineIndex)
                }
                // The popover's own material shows its edge: the list's white has none over a white
                // page.
                .scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(reader.position.spineIndex, anchor: .center) }
            }
        }
    }
}

// MARK: - 書籤 and 筆記

/// The book's bookmarks, or its highlights with their notes, chapter by chapter in the book's
/// order. Picking one opens the page it is on.
struct MacReaderMarksPanel: View {
    enum Kind {
        case bookmarks, notes
    }

    let reader: MacReaderSession
    let kind: Kind

    private var items: [Bookmark] {
        (kind == .bookmarks ? reader.marks?.bookmarks : reader.marks?.highlights) ?? []
    }

    var body: some View {
        MacReaderPanelFrame(title: localized(kind == .bookmarks ? "書籤" : "筆記")) {
            if !items.isEmpty {
                List {
                    ForEach(ReaderBookmarkChapterGroup.group(items)) { group in
                        Section(chapterTitle(group)) {
                            ForEach(group.items) { row($0, chapterTitle: chapterTitle(group)) }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            } else if kind == .bookmarks {
                ContentUnavailableView(localized("沒有書籤"), systemImage: "bookmark",
                                       description: Text(localized("Mac.NoBookmarksHint")))
            } else {
                ContentUnavailableView(localized("沒有重點"), systemImage: "highlighter",
                                       description: Text(localized("在閱讀時選取文字，加入底線或螢光筆即可在此查看。")))
            }
        }
    }

    private func chapterTitle(_ group: ReaderBookmarkChapterGroup) -> String {
        reader.chapterTitles.indices.contains(group.chapterIndex)
            ? reader.chapterTitles[group.chapterIndex] : group.items.first?.chapterTitle ?? ""
    }

    private func row(_ mark: Bookmark, chapterTitle: String) -> some View {
        Button {
            reader.openPanel = nil
            reader.jump(to: mark.position)
        } label: {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                if kind == .notes { colorBar(mark) }
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    Text(excerpt(mark, chapterTitle: chapterTitle))
                        .lineLimit(3)
                    if mark.hasNote {
                        Label(mark.note, systemImage: "note.text")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    Text([mark.date.formatted(date: .abbreviated, time: .omitted), reader.progressText(at: mark.position)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // One of another text version has no page here to open.
        .disabled(!mark.indexesReadText(of: reader.marks?.bookID ?? UUID()))
        .padding(.vertical, DSSpacing.xs)
        .contextMenu {
            if kind == .notes {
                Button(localized(mark.hasNote ? "編輯筆記" : "新增筆記…")) {
                    reader.openPanel = nil
                    reader.editNote(on: mark)
                }
            }
            Button(localized("刪除"), role: .destructive) {
                // What goes with a note is asked in the window, over its pages.
                if mark.hasNote { reader.openPanel = nil }
                reader.delete(mark)
            }
        }
    }

    /// The highlight's colour, or the underline's.
    private func colorBar(_ mark: Bookmark) -> some View {
        let color = mark.kind == .underline ? AnnotationRenderer.underlineColor : (mark.annotationColor ?? .yellow).uiColor
        return Capsule()
            .fill(Color(nsColor: color))
            .frame(width: DSSpacing.xs)
            .accessibilityHidden(true)
    }

    /// The chapter's name is the section's title already; a page of pictures alone has no words
    /// and goes by it.
    private func excerpt(_ mark: Bookmark, chapterTitle: String) -> String {
        let text = kind == .bookmarks ? ReaderBookmarkExcerpt.body(of: mark.excerpt, chapterTitle: chapterTitle)
            : ReaderBookmarkExcerpt.plain(mark.excerpt)
        return text.isEmpty ? mark.chapterTitle : text
    }
}

// MARK: - A note

/// A highlight's note, in a popover beside its text. It is written as the popover closes
/// (`MacReaderSession.openNote`), so it has no 完成.
struct MacReaderNoteEditor: View {
    @Bindable var note: MacReaderNote
    let onDelete: () -> Void

    @FocusState private var isFocused: Bool

    private static let width: CGFloat = 300
    private static let textHeight: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            Text(ReaderBookmarkExcerpt.plain(note.mark.excerpt))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            TextEditor(text: $note.text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .focused($isFocused)
                .accessibilityLabel(localized("筆記內容"))
                .overlay(alignment: .topLeading) {
                    if note.text.isEmpty {
                        Text(localized("新增筆記…"))
                            .foregroundStyle(.tertiary)
                            // Where the text view starts its own first line.
                            .padding(.leading, DSSpacing.xs)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(height: Self.textHeight)
            HStack {
                Text(note.mark.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if note.mark.hasNote {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(localized("刪除筆記"))
                    .accessibilityLabel(localized("刪除筆記"))
                }
            }
        }
        .padding(DSSpacing.lg)
        .frame(width: Self.width)
        .onAppear { isFocused = true }
    }
}

#Preview("Note") {
    MacReaderNoteEditor(
        note: MacReaderNote(
            mark: Bookmark(chapterIndex: 0, chapterTitle: "第一章", position: .chapterStart(0), length: 12, kind: .highlight,
                           note: "回頭再查這一段。", excerpt: "城頭上的風，吹了千年。"),
            anchor: .zero),
        onDelete: {}
    )
}

#Preview("Contents") {
    MacReaderContentsPanel(reader: MacReaderSession(fileURL: URL(fileURLWithPath: "/preview.epub"), bookID: "preview",
                                                    style: MacReaderAppearance().style))
}

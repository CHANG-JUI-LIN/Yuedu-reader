//
//  MacReaderSheets.swift
//  Yuedu Mac
//

import SwiftUI

/// What a book window puts up as a sheet, one at a time.
enum MacReaderSheet: Hashable, Identifiable {
    /// 閱讀設定, the whole of it.
    case settings
    /// A saved background, made or changed.
    case background(ReaderBackgroundEditorRoute)
    /// The reader asked for something that needs Pro.
    case pro(PremiumFeature)
    /// 整章翻譯.
    case translation
    /// AI 助手.
    case assistant
    /// AI 查詞 on a word and the sentence it is in.
    case wordLookup(term: String, context: String)
    /// 查字典 in the reader's own dictionaries.
    case dictionary(term: String)

    var id: Self { self }

    /// What it shows is made from the whole book's text.
    var readsWholeText: Bool { self == .assistant }
}

/// The sheet's content.
struct MacReaderSheetView: View {
    let sheet: MacReaderSheet
    let reader: MacReaderSession
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        switch sheet {
        case .settings:
            MacReaderSettingsSheet(reader: reader, appearance: appearance)
        case .background(let route):
            MacReaderBackgroundSheet(route: route, reader: reader, appearance: appearance)
        case .pro(let feature):
            MacProSheet(pro: reader.pro, highlightedFeature: feature)
        case .translation:
            MacReaderTranslationSheet(reader: reader)
        case .assistant:
            MacReaderAssistantSheet(reader: reader)
        case .wordLookup(let term, let context):
            AIWordLookupView(term: term, context: context.isEmpty ? term : context, bookTitle: reader.title,
                             bookID: reader.sourceIdentity.bookID, onAskAI: { reader.sheet = .assistant })
                .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
        case .dictionary(let term):
            ReaderDictionarySheet(term: term)
                .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
        }
    }
}

/// 閱讀設定 for the open book: the iPhone's own page.
private struct MacReaderSettingsSheet: View {
    let reader: MacReaderSession
    @Bindable var appearance: MacReaderAppearance
    /// What the preview shows, picked as the sheet opens.
    @State private var paragraph: ReaderSettingsParagraph?

    var body: some View {
        let book = reader.book
        ReaderSettingsView(
            fontSize: $appearance.fontSize,
            theme: Binding(get: { appearance.style.theme }, set: { appearance.pick($0) }),
            pageSettings: reader.pageSettings(under: appearance.style),
            previewParagraph: paragraph.flatMap { paragraph in
                reader.engine?.chapterText(forSpine: paragraph.spineIndex).flatMap(paragraph.words)
            },
            pageMarginHUpperBound: ReaderReadableWidthPolicy.compactUpperBound,
            readerWindowCanHoldSpread: MacPageArrangement.holdsTwoPages(reader.viewport),
            allowsUserSelectedReaderFont: book?.allowsUserSelectedReaderFont ?? true,
            usesPublicationFontDefault: book?.resolvedPipelineKind ?? .epub == .epub,
            isVerticalWritingMode: reader.isVertical,
            allowsVerticalWritingMode: book?.allowsVerticalWritingMode == true
        )
        .onAppear { paragraph = reader.firstShownParagraph }
        .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
    }
}

private struct MacReaderBackgroundSheet: View {
    let route: ReaderBackgroundEditorRoute
    let reader: MacReaderSession
    let appearance: MacReaderAppearance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReaderCustomBackgroundEditorView(
                original: route.backgroundID.flatMap(GlobalSettings.shared.readerCustomBackground(id:)),
                onSave: { saved in
                    // A new one is made to be worn; an edit leaves what is worn alone.
                    if route == .new { appearance.pick(saved) }
                    dismiss()
                },
                onDelete: { dismiss() },
                onRequestPaywall: { reader.sheet = .pro($0) }
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized("取消")) { dismiss() }
                }
            }
        }
        .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
    }
}

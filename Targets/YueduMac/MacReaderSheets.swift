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

    var id: Self { self }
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
        }
    }
}

/// 閱讀設定 for the open book: the iPhone's own page.
private struct MacReaderSettingsSheet: View {
    let reader: MacReaderSession
    @Bindable var appearance: MacReaderAppearance

    var body: some View {
        let book = reader.book
        ReaderSettingsView(
            fontSize: $appearance.fontSize,
            theme: Binding(get: { appearance.style.theme }, set: { appearance.pick($0) }),
            pageMarginHUpperBound: ReaderReadableWidthPolicy.compactUpperBound,
            readerWindowCanHoldSpread: MacPageArrangement.holdsTwoPages(reader.viewport),
            allowsUserSelectedReaderFont: book?.allowsUserSelectedReaderFont ?? true,
            usesPublicationFontDefault: book?.resolvedPipelineKind ?? .epub == .epub,
            isVerticalWritingMode: reader.isVertical,
            allowsVerticalWritingMode: book?.allowsVerticalWritingMode == true
        )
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

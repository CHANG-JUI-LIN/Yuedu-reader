import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// The reader's 查字典 sheet (FB-307), after Legado's `DictDialog`: one tab per enabled
/// 字典規則 in list order, each looked up when its tab is first shown, with the system
/// dictionary a toolbar button away. Rules are managed in 設定 › 閱讀 › 字典規則, never
/// from here: that list's file importer needs a first-level presenter on iOS 17.
struct ReaderDictionarySheet: View {
    let term: String

    private enum Phase: Equatable {
        case loading
        case loaded(AttributedString)
        case empty
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    private var store: DictionaryRuleStore { .shared }
    @State private var selection: String?
    @State private var phases: [String: Phase] = [:]
    @State private var attempts: [String: Int] = [:]

    /// Up to this many rules show as segments; more go in a menu, as Legado's tab bar
    /// switches to scrolling past four.
    private static let segmentLimit = 4

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(term)
                .toolbarTitleDisplayMode(.inline)
                .background(DSColor.background)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { BarButtonLabel(localized("關閉"), systemImage: "xmark") }
                            .accessibilityLabel(localized("關閉"))
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            ReaderDictionaryLookup.presentSystemDictionary(term: term)
                        } label: {
                            Image(systemName: "character.book.closed")
                        }
                        .accessibilityLabel(localized("系統字典"))
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .task { await store.loadIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        let rules = store.enabledRules
        if !store.isLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(localized("載入中…"))
        } else if rules.isEmpty {
            ContentUnavailableView {
                Label(localized("沒有啟用的字典規則"), systemImage: "character.book.closed")
            } actions: {
                Button(localized("系統字典")) { ReaderDictionaryLookup.presentSystemDictionary(term: term) }
                    .buttonStyle(.bordered)
            }
        } else {
            let selected = rules.first { $0.name == selection } ?? rules[0]
            VStack(spacing: 0) {
                if rules.count > 1 {
                    rulePicker(rules, selected: selected)
                        .padding(.horizontal, DSSpacing.lg)
                        .padding(.vertical, DSSpacing.sm)
                }
                result(for: selected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task(id: LookupKey(rule: selected, attempt: attempts[selected.name, default: 0])) {
                await lookUp(selected)
            }
        }
    }

    @ViewBuilder
    private func rulePicker(_ rules: [DictionaryRule], selected: DictionaryRule) -> some View {
        let binding = Binding<String>(get: { selected.name }, set: { selection = $0 })
        if rules.count <= Self.segmentLimit {
            Picker(localized("字典"), selection: binding) {
                ForEach(rules) { rule in Text(rule.name).tag(rule.name) }
            }
            .pickerStyle(.segmented)
        } else {
            Picker(localized("字典"), selection: binding) {
                ForEach(rules) { rule in Text(rule.name).tag(rule.name) }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func result(for rule: DictionaryRule) -> some View {
        switch phases[rule.name] ?? .loading {
        case .loading:
            ProgressView()
                .accessibilityLabel(localized("查詢中…"))
        case .empty:
            ContentUnavailableView(localized("沒有查到結果"), systemImage: "text.magnifyingglass",
                                   description: Text(rule.name))
        case .failed(let message):
            ContentUnavailableView {
                Label(localized("查詢失敗"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button(localized("重試")) {
                    phases[rule.name] = nil
                    attempts[rule.name, default: 0] += 1
                }
                    .buttonStyle(.bordered)
            }
        case .loaded(let text):
            ScrollView {
                Text(text)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.vertical, DSSpacing.md)
            }
            .softScrollEdges()
        }
    }

    private struct LookupKey: Equatable {
        let rule: DictionaryRule
        let attempt: Int
    }

    private func lookUp(_ rule: DictionaryRule) async {
        // A tab already answered keeps its answer when shown again; 重試 clears it first.
        if let phase = phases[rule.name], phase != .loading { return }
        phases[rule.name] = .loading
        do {
            let result = try await DictionaryLookup.lookUp(term, with: rule)
            try Task.checkCancellation()
            let text = DictionaryResultText.attributed(result)
            phases[rule.name] = text.characters.allSatisfy(\.isWhitespace) ? .empty : .loaded(text)
        } catch where Task.isCancelled || error is CancellationError {
            // Switched away mid-lookup: the tab looks up again when shown.
            phases[rule.name] = nil
        } catch {
            AppLogger.error("⟐ dictionary: lookup failed", error: error, context: ["rule": rule.name])
            phases[rule.name] = .failed(error.localizedDescription)
        }
    }
}

/// A rule's answer as text for the sheet: HTML through UIKit's importer, Markdown through
/// Foundation's, keeping only what reads as text — words, links, bold — so the sheet's own
/// font and colours apply, not the page's. Images are dropped before the import: UIKit's HTML
/// importer loads them synchronously, on the main thread.
@MainActor
enum DictionaryResultText {
    private static let blockedTags = try! NSRegularExpression(
        pattern: #"<(img|link|iframe|video|audio|source)\b[^>]*>"#, options: [.caseInsensitive]
    )

    static func attributed(_ result: DictionaryLookupResult) -> AttributedString {
        let start = SourcePerfTrace.now
        defer { SourcePerfTrace.record("dict.render", "main=\(Thread.isMainThread)", since: start) }
        switch result {
        case .markdown(let text):
            do {
                return try AttributedString(markdown: text, options: .init(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace,
                    failurePolicy: .returnPartiallyParsedIfPossible
                ))
            } catch {
                AppLogger.error("⟐ dictionary: Markdown result unreadable; shown as text", error: error)
                return AttributedString(text)
            }
        case .html(let html):
            guard html.contains("<") || html.contains("&") else {
                return AttributedString(html.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let cleaned = blockedTags.stringByReplacingMatches(
                in: html, range: NSRange(html.startIndex..., in: html), withTemplate: ""
            )
            do {
                let imported = try NSAttributedString(
                    data: Data(cleaned.utf8),
                    options: [.documentType: NSAttributedString.DocumentType.html,
                              .characterEncoding: String.Encoding.utf8.rawValue],
                    documentAttributes: nil
                )
                return textOnly(imported)
            } catch {
                AppLogger.error("⟐ dictionary: HTML result unreadable; shown as text", error: error)
                return AttributedString(cleaned)
            }
        }
    }

    private static func textOnly(_ imported: NSAttributedString) -> AttributedString {
        var output = AttributedString()
        let string = imported.string as NSString
        imported.enumerateAttributes(in: NSRange(location: 0, length: imported.length)) { attributes, range, _ in
            var run = AttributedString(string.substring(with: range))
            if let url = attributes[.link] as? URL {
                run.link = url
            } else if let text = attributes[.link] as? String, let url = URL(string: text) {
                run.link = url
            }
            if let font = attributes[.font] as? PlatformFont, font.fontDescriptor.symbolicTraits.contains(.traitBold) {
                run.inlinePresentationIntent = .stronglyEmphasized
            }
            output += run
        }
        // The importer ends every block with a line break; the last ones are only space.
        while let last = output.characters.last, last.isWhitespace {
            output.characters.removeLast()
        }
        return output
    }
}

#Preview {
    Text(verbatim: "")
        .sheet(isPresented: .constant(true)) { ReaderDictionarySheet(term: "閱讀") }
}

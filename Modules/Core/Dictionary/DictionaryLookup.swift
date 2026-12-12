import Foundation

/// What a 字典規則 answered, as Legado's `DictDialog` reads it: text that starts with `<md>`
/// is Markdown up to its last tag, anything else is HTML (plain text being HTML without tags).
enum DictionaryLookupResult: Equatable, Sendable {
    case html(String)
    case markdown(String)

    init(_ text: String) {
        let trimmed = text.drop { $0.isWhitespace }
        if trimmed.hasPrefix("<md>"), let close = trimmed.range(of: "<", options: .backwards),
           close.lowerBound > trimmed.index(trimmed.startIndex, offsetBy: 4) {
            self = .markdown(String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<close.lowerBound]))
        } else {
            self = .html(text)
        }
    }

    var isEmpty: Bool {
        switch self {
        case .html(let text), .markdown(let text):
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// Looks a word up with one 字典規則 — Legado's `DictRule.search`: fetch the rule's URL with
/// the word as `key`, then read the page with its show rule. Both run in the rule's own
/// `BookSourceSession`, the one path every source rule takes.
enum DictionaryLookup {
    static func lookUp(_ word: String, with rule: DictionaryRule) async throws -> DictionaryLookupResult {
        let session = BookSourceSession.session(for: rule.bookSource)
        let start = SourcePerfTrace.now
        defer { SourcePerfTrace.record("dict.lookup", "rule=\(rule.name)", since: start, mainThreadStallBreadcrumb: false) }
        let (body, url) = try await session.fetch(ruleUrl: rule.urlRule, key: word)
        let showRule = rule.showRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !showRule.isEmpty else { return DictionaryLookupResult(body) }
        let shown = try await session.parse { bridge in
            bridge.parseDictionaryResult(showRule: showRule, html: body, baseURL: url)
        }
        return DictionaryLookupResult(shown)
    }
}

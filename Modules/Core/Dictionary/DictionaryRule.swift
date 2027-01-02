import Foundation

/// One 字典規則 (FB-307), in Legado's `DictRule` shape so a Legado `dictRule` export imports as
/// is: `urlRule` is a rule URL like a source's search URL, with the selected text as `key`
/// (`{{key}}`, `@js:` …); `showRule` reads what the dictionary sheet shows from the fetched
/// page — empty shows the page as fetched. Legado keys rules by `name`, and so does this.
struct DictionaryRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    var name: String
    var urlRule: String
    var showRule: String
    var enabled: Bool
    var sortNumber: Int

    var id: String { name }

    init(name: String, urlRule: String, showRule: String = "", enabled: Bool = true, sortNumber: Int = 0) {
        self.name = name
        self.urlRule = urlRule
        self.showRule = showRule
        self.enabled = enabled
        self.sortNumber = sortNumber
    }

    private enum CodingKeys: String, CodingKey {
        case name, urlRule, showRule, enabled, sortNumber
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        urlRule = try container.decodeIfPresent(String.self, forKey: .urlRule) ?? ""
        showRule = try container.decodeIfPresent(String.self, forKey: .showRule) ?? ""
        // Legado's column defaults: enabled 1, sortNumber 0.
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sortNumber = try container.decodeIfPresent(Int.self, forKey: .sortNumber) ?? 0
    }

    /// Whether the rule can be saved or run: a name to key it by and a URL to fetch.
    var isUsable: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !urlRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The source the rule's URL and show rule run as, so they go through the same engine,
    /// session and JS bridge as a book source's (`BookSourceSession.session(for:)`). The
    /// session is cached by id, URL and `lastUpdateTime`, so an edited rule gets a fresh one.
    var bookSource: BookSource {
        var source = BookSource(bookSourceUrl: "legado-dict:\(name)", bookSourceName: name)
        source.id = Self.sourceID
        var hasher = Hasher()
        hasher.combine(urlRule)
        hasher.combine(showRule)
        source.lastUpdateTime = Int64(hasher.finalize())
        return source
    }
}

extension DictionaryRule {
    /// The one id of every rule's source: each is made anew per lookup, and a new id would take a
    /// new session. Their URLs tell them apart.
    private static let sourceID = UUID()
}

enum DictionaryRuleError: Error, Equatable {
    /// An import whose data holds no rule with both a name and a URL rule.
    case noUsableRule
}

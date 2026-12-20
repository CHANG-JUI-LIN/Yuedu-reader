import Foundation

/// What tells one replace rule's effect from another's, for a chapter resource that keeps the
/// HTML it wrote with some rules: a change to any of these writes the chapter again.
struct ReplaceRuleKey: Equatable {
    let id: String
    let pattern: String
    let replacement: String
    let isRegex: Bool
    let sortOrder: Int

    init(_ rule: ReplaceRule) {
        id = rule.id
        pattern = rule.pattern
        replacement = rule.replacement
        isRegex = rule.isRegex
        sortOrder = rule.sortOrder
    }
}

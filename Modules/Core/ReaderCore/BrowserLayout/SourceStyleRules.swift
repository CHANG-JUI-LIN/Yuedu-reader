import SwiftSoup
import YueduCoreText

/// What a source's own CSS declares on an element, for a decision made before the package styles
/// the chapter (it hands out no computed style). Only the properties asked about, and only what
/// is declared on the element itself: nothing is inherited.
struct SourceStyleRules {
    private let rules: [CSSRule]
    private let properties: Set<String>

    /// `media`: the page `@media` asks about, as the layout's (`BrowserLayoutConfig`).
    init(_ stylesheets: [String], properties: Set<String>, media: CSSMediaEnvironment = CSSMediaEnvironment()) {
        self.properties = properties
        rules = stylesheets.flatMap { CSSParser.parse(css: $0, media: media) }.filter {
            !properties.isDisjoint(with: $0.declarationOrder)
        }
    }

    /// Whether any rule declares what `test` looks for, on whatever element. Values come in lower case.
    func declares(where test: (_ property: String, _ value: String) -> Bool) -> Bool {
        rules.contains { rule in
            [rule.declarations, rule.importantDeclarations].contains { $0.contains { test($0.key, $0.value.lowercased()) } }
        }
    }

    /// The declarations that win on `element`, its `style` attribute's among them. Its document
    /// must still be held: an element does not keep its parents, which selectors ask about. Values
    /// come in lower case.
    func declared(on element: Element) throws -> [String: String] {
        let matching = rules.enumerated()
            .filter { $0.element.selector.matches(element: element, parent: element.parent()) }
            .sorted { ($0.element.specificity, $0.offset) < ($1.element.specificity, $1.offset) }
            .map(\.element)
        let own = CSSParser.parseDeclarationBlock(try element.attr("style"))
        var winning: [String: String] = [:]
        for rule in matching { winning.merge(rule.declarations) { $1 } }
        winning.merge(own.normal) { $1 }
        for rule in matching { winning.merge(rule.importantDeclarations) { $1 } }
        winning.merge(own.important) { $1 }
        return winning.filter { properties.contains($0.key) }.mapValues { $0.lowercased() }
    }
}

import Foundation
import SwiftSoup

/// A `<math>` the engine asks to have drawn (`BrowserExternalRenderRequest.markup`) to the
/// LaTeX iosMath draws, by the legacy engine's rules (`MathMLLatexConverter`): a formula that
/// is one `mtable` is converted cell by cell into an environment; any other goes whole
/// through the bundled mathml-to-latex script.
///
/// The markup comes from an HTML parser: names are lower case and a prefix stays in the
/// name (`m:mi`). The script is given each element by its local name, in the MathML
/// namespace, as the legacy serializer gave it.
enum BrowserMathMarkup {
    static let namespace = "http://www.w3.org/1998/Math/MathML"

    static func latex(from markup: String) async -> String? {
        let math: Element
        do {
            guard let found = try mathElement(in: markup) else {
                AppLogger.render("[MathEmbed] no <math> in markup: \(markup.prefix(120))")
                return nil
            }
            math = found
        } catch {
            AppLogger.render("[MathEmbed] markup did not parse: \(error) markup=\(markup.prefix(120))")
            return nil
        }
        if let table = directTable(in: math) {
            return await latex(fromTable: table)
        }
        guard let converted = await MathMLToLatexJSBridge.shared.convertOffMain(serialize(math, asRoot: true)) else {
            return nil
        }
        let latex = MathMLLatexConverter.normalizeLatex(converted)
        return latex.isEmpty ? nil : latex
    }

    static func localName(_ tag: String) -> String {
        tag.split(separator: ":").last.map { String($0).lowercased() } ?? tag.lowercased()
    }

    private static func mathElement(in markup: String) throws -> Element? {
        let fragment = try SwiftSoup.parseBodyFragment(markup)
        return try fragment.body()?.getAllElements().array().first { localName($0.tagName()) == "math" }
    }

    // MARK: - A formula that is one table

    private static func directTable(in element: Element) -> Element? {
        let texts = element.textNodes().map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
        guard texts.allSatisfy(\.isEmpty) else { return nil }
        let children = element.children().array()
        guard children.count == 1, let child = children.first else { return nil }
        switch localName(child.tagName()) {
        case "mtable": return child
        case "mrow", "semantics": return directTable(in: child)
        default: return nil
        }
    }

    private static func latex(fromTable table: Element) async -> String? {
        var rows: [[String]] = []
        for row in table.children().array() where ["mtr", "mlabeledtr"].contains(localName(row.tagName())) {
            var cells: [String] = []
            for cell in row.children().array() where localName(cell.tagName()) == "mtd" && hasVisibleContent(cell) {
                let wrapped = "<math xmlns=\"\(namespace)\"><mrow>"
                    + cell.getChildNodes().map(serialize(node:)).joined() + "</mrow></math>"
                guard let converted = await MathMLToLatexJSBridge.shared.convertOffMain(wrapped) else { continue }
                let latex = MathMLLatexConverter.normalizeLatex(converted)
                if !latex.isEmpty { cells.append(latex) }
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        guard !rows.isEmpty else { return nil }
        if rows.count == 1, let row = rows.first { return row.joined(separator: #" \quad "#) }
        switch Set(rows.map(\.count)) {
        case [1]: return environment("displaylines", rows: rows)
        case [2]: return environment("aligned", rows: rows)
        case [3]: return environment("eqnarray", rows: rows)
        default: return environment("displaylines", rows: rows.map { [$0.joined(separator: #" \quad "#)] })
        }
    }

    private static func environment(_ name: String, rows: [[String]]) -> String {
        let body = rows.map { $0.joined(separator: " & ") }.joined(separator: #" \\ "#)
        return #"\begin{\#(name)}\#(body)\end{\#(name)}"#
    }

    private static func hasVisibleContent(_ element: Element) -> Bool {
        if element.textNodes().contains(where: { !$0.text().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return true
        }
        return element.children().array().contains { child in
            switch localName(child.tagName()) {
            case "mspace", "malignmark": return false
            case "mi", "mn", "mo", "ms", "mtext": return true
            default: return hasVisibleContent(child)
            }
        }
    }

    // MARK: - Serializing

    private static func serialize(_ element: Element, asRoot: Bool = false) -> String {
        let tag = localName(element.tagName())
        var attributes: [(String, String)] = (element.getAttributes()?.asList() ?? []).compactMap { attribute in
            let key = attribute.getKey().lowercased()
            // Namespace declarations are the HTML parser's attributes; the root gets MathML's.
            guard key != "xmlns", !key.hasPrefix("xmlns:") else { return nil }
            return (key, attribute.getValue())
        }
        if asRoot { attributes.append(("xmlns", namespace)) }
        let attributeText = attributes.sorted { $0.0 < $1.0 }
            .map { " \($0.0)=\"\(escape($0.1, attribute: true))\"" }.joined()
        let children = element.getChildNodes().map(serialize(node:)).joined()
        return "<\(tag)\(attributeText)>\(children)</\(tag)>"
    }

    private static func serialize(node: Node) -> String {
        if let element = node as? Element { return serialize(element) }
        if let text = node as? TextNode { return escape(text.getWholeText(), attribute: false) }
        return ""
    }

    private static func escape(_ text: String, attribute: Bool) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        if attribute { escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;") }
        return escaped
    }
}

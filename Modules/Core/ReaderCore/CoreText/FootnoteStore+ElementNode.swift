import Foundation

// The legacy CoreText builder's tree: its chapters publish their footnotes through
// this. The browser engine collects its own and calls `index(notes:spineIndex:)`.
extension FootnoteStore {
    /// Walks a freshly built chapter body and records every footnote item it finds.
    static func index(body: HTMLAttributedStringBuilder.ElementNode, spineIndex: Int) {
        var map: [String: String] = [:]
        collect(node: body, into: &map)
        index(notes: map, spineIndex: spineIndex)
    }

    private static func collect(node: HTMLAttributedStringBuilder.ElementNode, into map: inout [String: String]) {
        if node.tag == "li",
           !node.id.isEmpty,
           node.classes.contains(where: { $0.contains("footnote") }) {
            let body = normalizedText(of: node)
            if !body.isEmpty {
                map[node.id] = body
            }
        }
        for child in node.children {
            if case .element(let element) = child {
                collect(node: element, into: &map)
            }
        }
    }

    private static func normalizedText(of node: HTMLAttributedStringBuilder.ElementNode) -> String {
        let raw = plainText(of: node)
        let collapsed = raw.replacingOccurrences(
            of: "[ \\t\\r\\n\\x{000C}]+",
            with: " ",
            options: .regularExpression
        )
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func plainText(of node: HTMLAttributedStringBuilder.ElementNode) -> String {
        var result = ""
        for child in node.children {
            switch child {
            case .text(let text):
                result += text.text
            case .lineBreak:
                result += "\n"
            case .pageBreak:
                break
            case .element(let element):
                result += plainText(of: element)
            }
        }
        return result
    }
}

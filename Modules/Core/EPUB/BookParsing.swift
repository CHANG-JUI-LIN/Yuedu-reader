import Foundation

/// Unified chapter model consumed by CoreText layout/render pipeline.
/// Any external format parser should normalize into this structure.
struct UnifiedChapter: Identifiable, Equatable {
    var id: Int { index }
    let index: Int
    let title: String
    let paragraphs: [String]
    let sourceHref: String?

    var plainText: String {
        paragraphs.joined(separator: "\n")
    }
}

struct ParsedBookDocument: Equatable {
    let title: String
    let author: String
    let chapters: [String]
}

extension ParsedBookDocument {
    /// Concatenates chapter titles + body for plain-text persistence.
    var storageText: String {
        chapters
            .map {
                $0
                    .removingIllegalStorageCharacters()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
            .removingIllegalStorageCharacters()
    }
}

protocol BookParser: Sendable {
    func parse(url: URL) async throws -> ParsedBookDocument
}

enum BookParserRegistryError: LocalizedError, DiagnosableError {
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return localized("不支援這種檔案格式")
        }
    }

    var diagnosticDescription: String { "Unsupported file format" }
}

private extension String {
    func removingIllegalStorageCharacters() -> String {
        let filteredScalars = unicodeScalars.filter { scalar in
            if scalar.value == 9 || scalar.value == 10 || scalar.value == 13 {
                return true
            }
            return !CharacterSet.controlCharacters.contains(scalar)
        }
        return String(String.UnicodeScalarView(filteredScalars))
    }
}

import Foundation

/// How the reader shows 整章翻譯. Part of `ReaderRenderSettings`, so switching it re-runs layout.
struct ReaderTranslationPresentation: Equatable, Codable, Sendable {
    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        case off, bilingual, translationOnly
        var id: String { rawValue }
    }

    var mode: Mode = .off
    var language: AIAnswerLanguage = .current

    static let off = ReaderTranslationPresentation(mode: .off)
    var isActive: Bool { mode != .off }
}

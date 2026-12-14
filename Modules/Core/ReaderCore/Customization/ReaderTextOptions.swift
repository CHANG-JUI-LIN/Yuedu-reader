import Foundation

// MARK: - Reader Text Conversion

enum TextConversion: String, CaseIterable {
    case original = "原文"
    case toTraditional = "繁體"
    case toSimplified = "简体"
}

// MARK: - Reader Text Underline Decoration Style

enum ReaderTextUnderlineStyle: Int, CaseIterable, Codable {
    case solid = 0
    case dashed = 1
    case dotted = 2

    var localizedTitleKey: String {
        switch self {
        case .solid: return "底線樣式.實線"
        case .dashed: return "底線樣式.虛線"
        case .dotted: return "底線樣式.點線"
        }
    }

    var localizedTitle: String { localized(localizedTitleKey) }

    var systemImageName: String {
        switch self {
        case .solid: return "line.diagonal"
        case .dashed: return "lines.measurement.horizontal"
        case .dotted: return "ellipsis"
        }
    }
}

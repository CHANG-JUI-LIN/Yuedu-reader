import Foundation

enum ReaderCommentBubblePresetMode: String, CaseIterable, Identifiable {
    case builtin
    case square
    case custom

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .builtin: return "氣泡"
        case .square: return "方泡"
        case .custom: return "自訂 SVG"
        }
    }

    var localizedTitle: String { localized(titleKey) }
}

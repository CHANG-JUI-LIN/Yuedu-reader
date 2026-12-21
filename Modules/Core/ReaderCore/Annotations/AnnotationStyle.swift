import Foundation

// MARK: - Annotation Style & Color

enum AnnotationStyle: String, Codable, CaseIterable {
    case highlight
    case underline
}

enum AnnotationColor: String, Codable, CaseIterable {
    case yellow
    case green
    case blue
    case pink
    case orange
}

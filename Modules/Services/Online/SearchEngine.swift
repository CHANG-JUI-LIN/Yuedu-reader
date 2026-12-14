import Foundation

enum SearchEngine: String, CaseIterable, Identifiable {
    case google = "Google"
    case baidu = "百度"
    case bing = "Bing"

    var id: String { rawValue }
    var searchURL: String {
        switch self {
        case .google: return "https://www.google.com/search?q="
        case .baidu: return "https://www.baidu.com/s?wd="
        case .bing: return "https://www.bing.com/search?q="
        }
    }
    var startURL: String {
        switch self {
        case .google: return "https://www.google.com"
        case .baidu: return "https://www.baidu.com"
        case .bing: return "https://www.bing.com"
        }
    }
    var icon: String {
        switch self {
        case .google: return "G"
        case .baidu: return "百"
        case .bing: return "B"
        }
    }
    var faviconURL: String {
        switch self {
        case .google: return "https://www.google.com/favicon.ico"
        case .baidu: return "https://www.baidu.com/favicon.ico"
        case .bing: return "https://www.bing.com/favicon.ico"
        }
    }
}

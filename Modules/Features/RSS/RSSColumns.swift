import Observation
import SwiftUI

/// What 訂閱's list opens.
enum RSSFeedRoute {
    case smart(RSSSmartFeedKind)
    case source(RSSSource)

    /// The same feed, whatever was edited of it since.
    var id: String {
        switch self {
        case .smart(let kind): "smart \(kind.id)"
        case .source(let source): "source \(source.id)"
        }
    }

    @MainActor @ViewBuilder
    var page: some View {
        switch self {
        case .smart(let kind): RSSSmartFeedView(kind: kind)
        case .source(let source): RSSFeedView(source: source)
        }
    }
}

/// The feed and the article open beside the list, in a window wide enough for all three (the Mac).
/// In the environment where they stand side by side; without it each opens on top of the last.
@MainActor
@Observable
final class RSSColumns {
    var feed: RSSFeedRoute? {
        didSet {
            if feed?.id != oldValue?.id { articleID = nil }
        }
    }
    var articleID: String?
}

/// A feed's row: opens it in the next column, or pushes it.
struct RSSFeedLink<Label: View>: View {
    let route: RSSFeedRoute
    @ViewBuilder let label: Label
    @Environment(RSSColumns.self) private var columns: RSSColumns?

    var body: some View {
        if let columns {
            let isOpen = columns.feed?.id == route.id
            Button { columns.feed = route } label: {
                label.background(isOpen ? DSColor.accent.opacity(0.15) : .clear)
            }
            .accessibilityAddTraits(isOpen ? .isSelected : [])
        } else {
            NavigationLink(destination: route.page) { label }
        }
    }
}

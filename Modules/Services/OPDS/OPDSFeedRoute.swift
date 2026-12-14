import Foundation

/// Feed routes freeze the selected location rather than resolving a live list.
struct OPDSFeedRoute: Hashable {
    /// The view the feed opens in. The bookshelf's libraries list a feed and the public-library
    /// storefront shows it as a grid; both push this route, and Explore's home pushes both on one
    /// stack (unified library 5c, decision 5), so the route names its view rather than the stack.
    enum Presentation: Hashable {
        case list
        case storefront
    }

    let catalogID: String
    let url: String
    let title: String
    var presentation = Presentation.list
}

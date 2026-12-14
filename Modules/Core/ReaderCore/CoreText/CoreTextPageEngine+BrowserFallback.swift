import UIKit

/// The iOS half of what `BrowserLayoutPageEngine` asks of the engine behind it
/// (`BrowserFallbackEngine`): the legacy paginator's layouts, which `PagedReaderEngine`
/// exposes with its offset store, and the view controllers and snapshots of the pages that
/// engine lays out.
@MainActor
protocol BrowserFallbackPageVending: AnyObject {
    var layouts: [Int: CoreTextPaginator.ChapterLayout] { get }
    var offsetStore: CharOffsetStore { get }
    func pageViewController(at index: Int) -> UIViewController
    func pageViewController(for position: CoreTextReadingPosition) -> UIViewController
    func renderSnapshot(forPage globalPage: Int) -> UIImage?
}

extension CoreTextPageEngine: BrowserFallbackEngine, BrowserFallbackPageVending {}

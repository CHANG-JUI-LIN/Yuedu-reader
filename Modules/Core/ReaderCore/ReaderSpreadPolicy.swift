import CoreGraphics
import Foundation

enum ReaderSpreadMode: String, CaseIterable, Codable, Equatable, Hashable {
    case singlePage
    case doublePage
    case auto

    static let settingsCases: [ReaderSpreadMode] = [.singlePage, .doublePage]

    var normalizedForUserSelection: ReaderSpreadMode {
        self == .auto ? .singlePage : self
    }

    /// 頁面顯示 until the reader picks one: one page on iOS, two on the Mac, whose windows are made
    /// as wide as the reader wants them (Technotes/MacLayout-2026-12-16.md §4.4).
    #if os(macOS)
    static let platformDefault = ReaderSpreadMode.doublePage
    #else
    static let platformDefault = ReaderSpreadMode.singlePage
    #endif

    /// Where 頁面顯示 is stored.
    static let defaultsKey = "yd_reader_spread_mode"

    /// 頁面顯示 as stored, or `fallback` when none is.
    static func stored(default fallback: ReaderSpreadMode = platformDefault) -> ReaderSpreadMode {
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        return ReaderSpreadMode(rawValue: raw)?.normalizedForUserSelection ?? fallback
    }

    func persist() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
    }
}

enum ReaderSpreadPolicy {
    /// The smallest window two pages share, asked of the window and never of the device:
    /// an unfolded iPhone Duo (about 951×669pt) holds a spread, a large iPhone on its side
    /// (956×440) is too short for one, and an iPad window holds one when it is big enough
    /// (maintainer, 2026-10-27).
    static let minimumDoublePageWindowWidth: CGFloat = 900
    static let minimumDoublePageWindowHeight: CGFloat = 600

    static func effectiveMode(
        preferredMode: ReaderSpreadMode,
        viewportSize: CGSize,
        horizontalSizeClassIsRegular: Bool,
        isScrollMode: Bool,
        fixedLayoutSpread: FixedLayoutSpread? = nil,
        fixedLayoutOrientation: FixedLayoutOrientation? = nil
    ) -> ReaderSpreadMode {
        guard preferredMode.normalizedForUserSelection == .doublePage,
              canUseDoublePageWindow(
                viewportSize: viewportSize,
                horizontalSizeClassIsRegular: horizontalSizeClassIsRegular
              ),
              !isScrollMode
        else {
            return .singlePage
        }

        if let fixedLayoutSpread, let fixedLayoutOrientation {
            guard fixedLayoutAllowsDoublePageSpread(
                spread: fixedLayoutSpread,
                orientation: fixedLayoutOrientation,
                viewportSize: viewportSize
            ) else {
                return .singlePage
            }
        }

        return .doublePage
    }

    static func canUseDoublePageWindow(
        viewportSize: CGSize,
        horizontalSizeClassIsRegular: Bool
    ) -> Bool {
        horizontalSizeClassIsRegular &&
            viewportSize.width > viewportSize.height &&
            viewportSize.width >= minimumDoublePageWindowWidth &&
            viewportSize.height >= minimumDoublePageWindowHeight
    }

    /// Whether this window, turned on its side, holds a spread. 頁面顯示 is offered when it
    /// does, so it can be chosen on an iPad held upright and on an unfolded iPhone Duo,
    /// and is never offered where it could not take effect.
    static func windowCanHoldSpread(viewportSize: CGSize) -> Bool {
        max(viewportSize.width, viewportSize.height) >= minimumDoublePageWindowWidth &&
            min(viewportSize.width, viewportSize.height) >= minimumDoublePageWindowHeight
    }

    private static func fixedLayoutAllowsDoublePageSpread(
        spread: FixedLayoutSpread,
        orientation: FixedLayoutOrientation,
        viewportSize: CGSize
    ) -> Bool {
        let isLandscape = viewportSize.width > viewportSize.height

        switch orientation {
        case .portrait:
            return false
        case .landscape:
            guard isLandscape else { return false }
        case .auto:
            break
        }

        switch spread {
        case .none:
            return false
        case .landscape, .auto, .both:
            return isLandscape
        case .portrait:
            return false
        }
    }
}

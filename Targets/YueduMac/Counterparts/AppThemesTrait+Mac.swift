import AppKit
import SwiftUI

/// The Mac's side of `AppThemesTrait`: a dynamic colour reads the themes on screen from
/// `AppearanceThemePreset.activeAppThemes`, which the app sets, and SwiftUI reads them from its
/// environment, as on iOS. An `NSAppearance` carries nothing of the app's own, so a change of
/// theme redraws the windows (`apply`).
struct AppThemesTrait {
    /// Has every window work its colours out again.
    @MainActor
    static func apply(_ themes: ActiveAppThemes) {
        for window in NSApp.windows {
            window.contentView?.needsDisplayInSubtree()
        }
    }
}

extension PlatformTraits {
    subscript(_ trait: AppThemesTrait.Type) -> ActiveAppThemes {
        get { themes ?? AppearanceThemePreset.activeAppThemes }
        set { themes = newValue }
    }
}

private extension NSView {
    func needsDisplayInSubtree() {
        needsDisplay = true
        subviews.forEach { $0.needsDisplayInSubtree() }
    }
}

private struct AppThemesKey: EnvironmentKey {
    static let defaultValue = ActiveAppThemes()
}

extension EnvironmentValues {
    /// The appearance themes on screen — see `AppThemesTrait`.
    var appThemes: ActiveAppThemes {
        get { self[AppThemesKey.self] }
        set { self[AppThemesKey.self] = newValue }
    }
}

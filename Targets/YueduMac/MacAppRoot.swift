import AppKit
import SwiftUI

/// What every window of the app wears around its page: the stores and services the shared pages
/// read, the way a book opens (its own window), and the reader's 外觀主題, as `ContentView` wears
/// it on iOS.
struct MacAppRoot: ViewModifier {
    let library: BookStore
    @ObservedObject private var subscriptionStore = SubscriptionStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Bindable private var gs = GlobalSettings.shared

    private var effectiveColorScheme: ColorScheme {
        gs.effectiveAppearanceColorScheme(systemColorScheme: colorScheme)
    }

    func body(content: Content) -> some View {
        let themes = AppThemesEnvironment.themes(subscriptionStore: subscriptionStore)
        let accent = themes.theme(for: effectiveColorScheme)?.accentColor
        // Plain globals, for what reads them outside a view (`ContentView`).
        AppearanceThemePreset.activeAppThemes = themes
        GlobalAppTypography.activate(postScriptName: gs.resolvedGlobalFontPostScript, boldText: false)
        return content
            .formStyle(.grouped)
            .font(DSFont.body)
            .tint(accent)
            .accentColor(accent)
            .environmentObject(library)
            .environment(library.filledCovers)
            .environmentObject(subscriptionStore)
            .environment(\.appDependencies, .live)
            .environment(\.openBookWindow, MacWindows.shared.opener)
            .modifier(AppThemesEnvironment(subscriptionStore: subscriptionStore))
            .onAppear { MacWindows.shared.use(openWindow, dismissWindow) }
            // On the app, not the window: a menu, a panel or an alert follows it too.
            .onChange(of: gs.appearanceWindowColorScheme, initial: true) { _, scheme in
                NSApp.appearance = switch scheme {
                case .light?: NSAppearance(named: .aqua)
                case .dark?: NSAppearance(named: .darkAqua)
                default: nil
                }
            }
            .onChange(of: effectiveColorScheme, initial: true) { _, scheme in
                gs.noteAppearanceOnScreen(scheme, in: scenePhase)
            }
            .onChange(of: themes, initial: true) { _, themes in AppThemesTrait.apply(themes) }
            // Views that set a font of their own redraw on the revision this bumps.
            .onChange(of: gs.resolvedGlobalFontPostScript) { gs.typographyDidChange() }
    }
}

extension View {
    func macAppRoot(library: BookStore) -> some View { modifier(MacAppRoot(library: library)) }
}

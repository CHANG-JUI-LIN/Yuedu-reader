import AppKit
import Observation

/// 閱讀背景, 字體大小 and 雙頁: what every open book is drawn with, as the reader left it. One for
/// the app, so a change shows in every book window. The values, their keys and the rule for light
/// and dark are the iOS app's (`ReaderTheme`, `ReaderMode`, `ReaderFontSizeSetting`,
/// `ReaderSpreadMode`); the one difference is 雙頁, on until it is turned off.
@MainActor
@Observable
final class MacReaderAppearance {
    /// The background picked last. The one worn is `style.theme`: 黑色 in dark mode, whatever was picked.
    private var picked: ReaderTheme
    private var mode: ReaderMode
    private(set) var fontSize: CGFloat
    private var spreadMode: ReaderSpreadMode

    @ObservationIgnored private var deviceAppearance: NSKeyValueObservation?

    init() {
        let theme = ReaderTheme.loadPersisted()
        let defaults = UserDefaults.standard
        picked = theme
        mode = ReaderMode(
            isDark: ReaderMode.startingDark(stored: defaults.object(forKey: ReaderMode.darkKey) as? Bool,
                                            theme: theme, wornBackgroundIsDark: false, binds: false),
            followsDevice: ReaderMode.startingFollowsDevice(
                stored: defaults.object(forKey: ReaderMode.followsDeviceKey) as? Bool,
                hasPickedBackground: ReaderTheme.hasPersistedChoice)
        )
        fontSize = ReaderFontSizeSetting.clamped(ReaderFontSizeSetting.stored)
        spreadMode = ReaderSpreadMode.stored(default: .doublePage)
    }

    /// What a book window lays out and draws with.
    var style: MacReaderStyle {
        MacReaderStyle(theme: mode.isDark ? .night : ReaderTheme.lightTheme(worn: picked),
                       fontSize: fontSize, allowsTwoPages: allowsTwoPages)
    }

    /// Follows the Mac's light and dark appearance from here on. Called once the app has finished
    /// launching: before that the application does not know its appearance, and a reader set
    /// against the device would take the wrong one for the device coming round to it.
    func followDevice() {
        deviceAppearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.deviceAppearanceChanged() }
        }
    }

    private func deviceAppearanceChanged() {
        var aligned = mode
        aligned.align(deviceIsDark: Self.deviceIsDark)
        wear(aligned)
    }

    /// A background picked in the panel. 黑色 is the reader's dark mode; the light one stays the
    /// light mode's and comes back with it.
    func pick(_ theme: ReaderTheme) {
        picked = theme
        theme.persist()
        var chosen = mode
        chosen.set(dark: theme == .night, deviceIsDark: Self.deviceIsDark)
        wear(chosen)
        // Stored even when it did not change: with a background picked and no mode stored, the
        // next launch would take the reader for one who stopped following the Mac.
        chosen.persist()
    }

    private func wear(_ newMode: ReaderMode) {
        guard newMode != mode else { return }
        mode = newMode
        newMode.persist()
    }

    /// 放大 and 縮小: `delta` points larger (negative: smaller), kept in range.
    func stepFontSize(by delta: CGFloat) {
        setFontSize(ReaderFontSizeSetting.stepped(fontSize, by: delta))
    }

    /// 實際大小.
    func resetFontSize() {
        setFontSize(ReaderFontSizeSetting.defaultValue)
    }

    var canEnlargeFont: Bool { fontSize < ReaderFontSizeSetting.range.upperBound }
    var canShrinkFont: Bool { fontSize > ReaderFontSizeSetting.range.lowerBound }

    private func setFontSize(_ size: CGFloat) {
        guard size != fontSize else { return }
        fontSize = size
        ReaderFontSizeSetting.persist(size)
    }

    /// 雙頁: two pages side by side in a window wide enough for them.
    var allowsTwoPages: Bool {
        get { spreadMode == .doublePage }
        set {
            guard newValue != allowsTwoPages else { return }
            spreadMode = newValue ? .doublePage : .singlePage
            spreadMode.persist()
        }
    }

    private static var deviceIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// What a book window lays its pages out and draws them with (`MacReaderAppearance.style`).
struct MacReaderStyle: Equatable {
    var theme: ReaderTheme
    var fontSize: CGFloat
    var allowsTwoPages: Bool
}

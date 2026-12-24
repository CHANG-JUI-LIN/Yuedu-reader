#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The reader's four built-in reading backgrounds (閱讀背景), how the picked one is stored, and the
/// colours each is drawn in on its own. What an appearance theme paints over them is the iOS app's
/// (`GlobalSettings.swift`).
enum ReaderTheme: String, CaseIterable {
    case night = "夜間"
    case white = "白天"
    case green = "護眼綠"
    case sepia = "護眼"

    private static let userDefaultsKey = "yd_reader_theme"
    private static let lastLightThemeKey = "lastLightTheme"

    var titleKey: String {
        switch self {
        case .night: return "黑色"
        case .white: return "白色"
        case .green: return "護眼綠"
        case .sepia: return "棕色"
        }
    }

    var localizedTitle: String { localized(titleKey) }

    static func loadPersisted() -> ReaderTheme {
        let raw = UserDefaults.standard.string(forKey: userDefaultsKey) ?? ""
        return ReaderTheme(rawValue: raw) ?? .white
    }

    /// Whether the reader has ever been given a background: none is stored until one is.
    static var hasPersistedChoice: Bool {
        UserDefaults.standard.string(forKey: userDefaultsKey) != nil
    }

    /// The most recently used non-night theme: the light mode's built-in background
    /// while the reader sits on 黑色.
    static var lastLightTheme: ReaderTheme {
        let raw = UserDefaults.standard.string(forKey: lastLightThemeKey) ?? ""
        return ReaderTheme(rawValue: raw) ?? .white
    }

    func persist() {
        UserDefaults.standard.set(rawValue, forKey: Self.userDefaultsKey)
        if self != .night {
            UserDefaults.standard.set(rawValue, forKey: Self.lastLightThemeKey)
        }
    }

    /// The light mode's background for a reader sitting on `worn`: itself, or from 黑色 the last
    /// light one used.
    static func lightTheme(worn: ReaderTheme) -> ReaderTheme {
        worn == .night ? lastLightTheme : worn
    }

    var builtInBackgroundColor: PlatformColor {
        switch self {
        case .white: return PlatformColor(rgbHex: 0xF4F5F7)
        case .green: return PlatformColor(rgbHex: 0xCFE8CC)
        case .sepia: return PlatformColor(rgbHex: 0xF4ECD8)
        case .night: return PlatformColor(rgbHex: 0x000000)
        }
    }

    var builtInTextColor: PlatformColor {
        switch self {
        case .white: return PlatformColor(rgbHex: 0x333333)
        case .green: return PlatformColor(rgbHex: 0x2F3D2F)
        case .sepia: return PlatformColor(rgbHex: 0x5B4636)
        case .night: return PlatformColor(rgbHex: 0xD9D9D9)
        }
    }

    var epubJSName: String {
        switch self {
        case .white: return "white"
        case .green: return "green"
        case .sepia: return "sepia"
        case .night: return "night"
        }
    }
}

/// The reader's light or dark mode, and whether it follows the device: the rule without
/// 綁定閱讀主題, where no switch shows. A mode set against the device holds until the device comes
/// round to it, and follows from there (the user's call, 2026-09-30).
struct ReaderMode: Equatable {
    static let darkKey = "yd_reader_dark_mode"
    static let followsDeviceKey = "yd_reader_follow_system_theme"

    var isDark: Bool
    var followsDevice: Bool

    /// Set by hand: a background picked, the 深色／白天 button.
    mutating func set(dark: Bool, deviceIsDark: Bool) {
        isDark = dark
        followsDevice = dark == deviceIsDark
    }

    /// The device's appearance, as the reader opens and whenever it changes.
    mutating func align(deviceIsDark: Bool) {
        if followsDevice {
            isDark = deviceIsDark
        } else if isDark == deviceIsDark {
            followsDevice = true
        }
    }

    func persist() {
        UserDefaults.standard.set(isDark, forKey: Self.darkKey)
        UserDefaults.standard.set(followsDevice, forKey: Self.followsDeviceKey)
    }

    // MARK: - Starting values

    /// The mode a reader with none stored starts in: read off what the mode used to be
    /// read from, so the update changes nothing on screen — 黑色 is dark mode, unless it
    /// is only what a dark saved background sits on.
    static func startingDark(stored: Bool?, theme: ReaderTheme, wornBackgroundIsDark: Bool, binds: Bool) -> Bool {
        if let stored { return stored }
        return theme == .night && (binds || !wornBackgroundIsDark)
    }

    /// Whether the reader starts out following the device. One never given a background
    /// does. One that was keeps the mode it is in — an update must not flip it — and
    /// follows from the moment the device agrees with it (`align`).
    static func startingFollowsDevice(stored: Bool?, hasPickedBackground: Bool) -> Bool {
        stored ?? !hasPickedBackground
    }
}

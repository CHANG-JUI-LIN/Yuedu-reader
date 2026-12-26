//
//  PlatformSystem.swift
//  yuedu app
//
//  The system services shared code asks for by one name on iOS and the Mac: the pasteboard,
//  VoiceOver, opening a link outside the app, the app coming forward and going back, and the
//  device's name.
//

import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum PlatformPasteboard {
    /// The text on the general pasteboard; setting it replaces what is there.
    @MainActor
    static var string: String? {
        get {
            #if canImport(UIKit)
            UIPasteboard.general.string
            #else
            NSPasteboard.general.string(forType: .string)
            #endif
        }
        set {
            #if canImport(UIKit)
            UIPasteboard.general.string = newValue
            #else
            NSPasteboard.general.clearContents()
            if let newValue { NSPasteboard.general.setString(newValue, forType: .string) }
            #endif
        }
    }
}

@MainActor
enum PlatformAccessibility {
    static var isVoiceOverRunning: Bool {
        #if canImport(UIKit)
        UIAccessibility.isVoiceOverRunning
        #else
        NSWorkspace.shared.isVoiceOverEnabled
        #endif
    }

    static var isReduceMotionEnabled: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// Has VoiceOver say `message`.
    static func announce(_ message: String) {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: message)
        #else
        NSAccessibility.post(element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #endif
    }

    /// Tells VoiceOver the screen's content changed.
    static func screenChanged() {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        #else
        if let window = NSApp.mainWindow { NSAccessibility.post(element: window, notification: .layoutChanged) }
        #endif
    }
}

@MainActor
enum PlatformApp {
    /// Opens `url` in the app that handles it; `completion` hears whether one took it.
    static func open(_ url: URL, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        #if canImport(UIKit)
        UIApplication.shared.open(url) { opened in completion?(opened) }
        #else
        let opened = NSWorkspace.shared.open(url)
        completion?(opened)
        #endif
    }

    /// The app's page in the system's settings.
    static var systemSettingsURL: URL? {
        #if canImport(UIKit)
        URL(string: UIApplication.openSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")
        #endif
    }

    static var isActive: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .active
        #else
        NSApp.isActive
        #endif
    }

    /// Whether the app is off screen, where iOS suspends it. A Mac app is never suspended.
    static var isInBackground: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    /// Whether files that lock with the device can be read.
    static var isProtectedDataAvailable: Bool {
        #if canImport(UIKit)
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }

    static func registerForRemoteNotifications() {
        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApp.registerForRemoteNotifications()
        #endif
    }

    static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #endif
    }

    static var systemVersion: String {
        #if canImport(UIKit)
        UIDevice.current.systemVersion
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #endif
    }

    /// "iOS" or "macOS".
    nonisolated static var systemName: String {
        #if canImport(UIKit)
        "iOS"
        #else
        "macOS"
        #endif
    }
}

extension Notification.Name {
    static var platformAppDidBecomeActive: Notification.Name {
        #if canImport(UIKit)
        UIApplication.didBecomeActiveNotification
        #else
        NSApplication.didBecomeActiveNotification
        #endif
    }

    static var platformAppWillResignActive: Notification.Name {
        #if canImport(UIKit)
        UIApplication.willResignActiveNotification
        #else
        NSApplication.willResignActiveNotification
        #endif
    }

    /// The app comes back to the front: from the background on iOS, from another app on the Mac.
    static var platformAppWillEnterForeground: Notification.Name {
        #if canImport(UIKit)
        UIApplication.willEnterForegroundNotification
        #else
        NSApplication.willBecomeActiveNotification
        #endif
    }

    /// The app leaves the screen, where iOS may suspend it: hidden, on the Mac.
    static var platformAppDidEnterBackground: Notification.Name {
        #if canImport(UIKit)
        UIApplication.didEnterBackgroundNotification
        #else
        NSApplication.didHideNotification
        #endif
    }

    static var platformProtectedDataDidBecomeAvailable: Notification.Name {
        #if canImport(UIKit)
        UIApplication.protectedDataDidBecomeAvailableNotification
        #else
        // Never posted: a Mac's files do not lock with it.
        Notification.Name("PlatformProtectedDataDidBecomeAvailable")
        #endif
    }
}

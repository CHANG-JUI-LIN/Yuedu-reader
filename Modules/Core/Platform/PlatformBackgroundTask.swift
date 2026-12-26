//
//  PlatformBackgroundTask.swift
//  yuedu app
//
//  Work the system should let finish: `beginBackgroundTask` on iOS, which suspends an app that
//  leaves the screen. A Mac app keeps running, so there the task only keeps the system from ending
//  the app without asking (sudden and automatic termination) and from slowing it down while it is
//  hidden (App Nap); its expiration handler is never called.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
enum PlatformBackgroundTask {
    #if canImport(UIKit)
    typealias ID = UIBackgroundTaskIdentifier

    static func begin(withName name: String, expirationHandler: (@MainActor @Sendable () -> Void)? = nil) -> ID {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    static func end(_ id: ID) {
        UIApplication.shared.endBackgroundTask(id)
    }
    #else
    struct ID: Hashable, Sendable {
        let rawValue: Int
        nonisolated static let invalid = ID(rawValue: 0)
    }

    private static var lastID = 0
    private static var activities: [ID: any NSObjectProtocol] = [:]

    static func begin(withName name: String, expirationHandler: (@MainActor @Sendable () -> Void)? = nil) -> ID {
        lastID += 1
        let id = ID(rawValue: lastID)
        activities[id] = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: name)
        return id
    }

    static func end(_ id: ID) {
        guard let activity = activities.removeValue(forKey: id) else { return }
        ProcessInfo.processInfo.endActivity(activity)
    }
    #endif
}

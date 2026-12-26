import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import IOKit.ps
#endif

/// The device's battery as the reader's bars show it. A desktop Mac has none: its level is -1, as
/// `UIDevice` reports one it cannot read.
@MainActor
enum PlatformBattery {
    struct Reading: Equatable {
        var level: Double
        var isCharging: Bool
    }

    static var reading: Reading {
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let state = UIDevice.current.batteryState
        return Reading(level: Double(UIDevice.current.batteryLevel), isCharging: state == .charging || state == .full)
        #elseif canImport(AppKit)
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let entry = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  entry[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = entry[kIOPSCurrentCapacityKey] as? Int,
                  let full = entry[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            // On the power adapter is what iOS calls charging or full.
            return Reading(level: Double(current) / Double(full),
                           isCharging: entry[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return Reading(level: -1, isCharging: false)
        #endif
    }

    /// Fires on the main thread when the level or the charging changes.
    static var changes: AnyPublisher<Void, Never> {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        return center.publisher(for: UIDevice.batteryLevelDidChangeNotification)
            .merge(with: center.publisher(for: UIDevice.batteryStateDidChangeNotification))
            .map { _ in }
            .eraseToAnyPublisher()
        #elseif canImport(AppKit)
        startWatching
        return NotificationCenter.default.publisher(for: didChange).map { _ in }.eraseToAnyPublisher()
        #endif
    }

    #if !canImport(UIKit)
    private static let didChange = Notification.Name("PlatformBattery.didChange")

    /// Once per run: IOKit's one run-loop source, on the main run loop.
    private static let startWatching: Void = {
        guard let source = IOPSNotificationCreateRunLoopSource({ _ in
            NotificationCenter.default.post(name: Notification.Name("PlatformBattery.didChange"), object: nil)
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }()
    #endif
}

import Foundation
import Observation
import Security
import StoreKit

/// Whether the reader has 閱讀Pro on this Mac.
///
/// Pro is bought on an iPhone or iPad. An app distributed outside the App Store has neither in-app
/// purchase nor Sign in with Apple
/// (https://developer.apple.com/help/account/reference/supported-capabilities-macos/), so the Mac
/// goes by the record the iOS app keeps in the reader's own iCloud (`SubscriptionICloudMirror`),
/// and never writes it; and, signed in to a 閱讀 account, by the Pro bound to that account, as the
/// iOS app does (`SubscriptionStore`, which the shared screens ask).
///
/// Only a build signed with the iCloud entitlement can read it
/// (`Targets/YueduMac/YueduMac-DeveloperID.entitlements`). In any other build nobody has Pro.
@MainActor
@Observable
final class MacProStatus {
    /// Why Pro is missing, for `MacProSheet` to say.
    enum Finding: Equatable {
        case iCloud(SubscriptionICloudReading)
        /// This build is not signed for iCloud.
        case buildCannotRead
    }

    private(set) var isChecking = false
    /// What the last check found; nil before the first one ends.
    private(set) var finding: Finding?
    private var entitlement: CachedSubscriptionEntitlement? { didSet { didChange?() } }
    /// The signed-in 閱讀 account has Pro (`SubscriptionStore`).
    var accountIsProActive = false { didSet { didChange?() } }
    /// Tells `SubscriptionStore`, which publishes it for the shared screens.
    @ObservationIgnored var didChange: (() -> Void)?
    /// iCloud changed while a check was running.
    @ObservationIgnored private var checksAgain = false

    #if DEBUG
    /// Stands in for iCloud, which a Debug build is not signed for (`MacReaderChecks`).
    var debugIsProActive = UserDefaults.standard.bool(forKey: "mac-check-pro") { didSet { didChange?() } }
    #endif

    /// The keychain account of the last entitlement read, beside the iOS app's per-user ones.
    private static let cacheAccount = "icloud-mirror"

    init() {
        guard Self.readsICloud else { return }
        // Outside the App Store there is no `AppTransaction` to ask. The Pro read here was bought
        // in the App Store.
        SubscriptionRuntimeEnvironment.remember(.production)
        entitlement = SubscriptionEntitlementCache.load(uid: Self.cacheAccount)
    }

    var isProActive: Bool {
        #if DEBUG
        if debugIsProActive { return true }
        #endif
        return accountIsProActive || entitlement?.isActive() == true
    }

    /// Reads iCloud: at launch, when the app comes to the front, when the Mac's iCloud account
    /// changes, and when the reader asks. Offline, the last entitlement read stands until it expires.
    func check() async {
        guard Self.readsICloud else {
            finding = .buildCannotRead
            return
        }
        guard !isChecking else {
            checksAgain = true
            return
        }
        isChecking = true
        repeat {
            checksAgain = false
            let reading = await SubscriptionICloudMirror.shared.read()
            keep(SubscriptionICloudMirrorPolicy.entitlement(kept: entitlement, after: reading))
            finding = .iCloud(reading)
        } while checksAgain
        isChecking = false
    }

    private func keep(_ newEntitlement: CachedSubscriptionEntitlement?) {
        guard newEntitlement != entitlement else { return }
        entitlement = newEntitlement
        let isKept = newEntitlement.map { SubscriptionEntitlementCache.save($0, uid: Self.cacheAccount) }
            ?? SubscriptionEntitlementCache.delete(uid: Self.cacheAccount)
        if !isKept { AppLogger.error("Pro entitlement could not be kept in the keychain") }
    }

    /// Whether this build is signed for CloudKit. `CKContainer` stops an app that is not.
    private static let readsICloud: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return (services as? [String])?.contains("CloudKit") == true
    }()
}

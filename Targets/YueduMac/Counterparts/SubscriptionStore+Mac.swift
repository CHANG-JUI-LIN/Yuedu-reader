import Combine
import Foundation

/// 閱讀Pro on the Mac, for the screens and services both platforms share. Nothing is sold here
/// (an app outside the App Store has no in-app purchase): Pro is what `MacProStatus` finds in the
/// reader's iCloud, or what is bound to the 閱讀 account they sign in to. The iOS store is
/// `Modules/Services/Subscription/SubscriptionStore.swift`.
@MainActor
final class SubscriptionStore: ObservableObject {
    static let shared = SubscriptionStore()

    /// The plans sold on iPhone and iPad.
    enum ProProduct: String, CaseIterable {
        case lifetime = "com.zhangruilin.yuedureader.pro.lifetime"
        case monthly = "com.zhangruilin.yuedureader.pro.monthly"
    }

    /// What the Mac knows of Pro, and why it may not know (`MacProSheet`).
    let status = MacProStatus()

    @Published private(set) var isProActive = false
    @Published private(set) var accountIsProActive = false
    /// Products the backend counted towards the account's Pro; nil until it has named them.
    @Published private(set) var accountProductIDs: [String]?
    /// `true` once iCloud and the account have each been asked.
    @Published private(set) var hasResolvedEntitlements = false
    @Published var lastErrorMessage: String?

    private let accountService = SubscriptionAccountService.shared

    private init() {
        isProActive = status.isProActive
        status.didChange = { [weak self] in self?.publish() }
    }

    func hasAccess(_ feature: PremiumFeature) -> Bool { isProActive }

    /// The plan the account was found to own. The iCloud record names no plan.
    var ownedPlan: ProProduct? {
        PaywallPresentationPolicy.ownedPlanID(
            purchasedProductIDs: Set(accountProductIDs ?? []),
            lifetimeProductID: ProProduct.lifetime.rawValue,
            monthlyProductID: ProProduct.monthly.rawValue
        ).flatMap(ProProduct.init(rawValue:))
    }

    var testFlightEligibility: TestFlightEligibility {
        TestFlightAccessPolicy.eligibility(
            isProActive: accountIsProActive,
            productIDs: accountProductIDs,
            lifetimeProductID: ProProduct.lifetime.rawValue
        )
    }

    /// Asks iCloud and the account: at launch, when the app comes to the front, and when the
    /// reader asks. An answer the network kept back leaves what was known.
    func refreshAllEntitlements() async {
        await status.check()
        if accountService.isAuthenticated, let isActive = await accountService.refreshEntitlement() {
            setAccount(isProActive: isActive)
        }
        hasResolvedEntitlements = true
    }

    func authenticationDidChange(isAuthenticated: Bool) async {
        guard isAuthenticated else {
            setAccount(isProActive: false)
            return
        }
        let expectedUID = FirebaseAuthManager.shared.uid
        // What was verified before stands while the network answers.
        if accountService.cachedEntitlement() == true { setAccount(isProActive: true) }
        let isActive = await accountService.refreshEntitlement()
        // A stale sign-in callback must not speak for another account.
        guard FirebaseAuthManager.shared.uid == expectedUID, let isActive else { return }
        setAccount(isProActive: isActive)
    }

    func deleteCurrentAccountSubscriptionData() async throws {
        try await accountService.deleteAccountData()
        setAccount(isProActive: false)
    }

    private func setAccount(isProActive: Bool) {
        accountProductIDs = isProActive ? accountService.cachedEntitlementProductIDs() : nil
        accountIsProActive = isProActive
        status.accountIsProActive = isProActive
    }

    private func publish() {
        if isProActive != status.isProActive { isProActive = status.isProActive }
    }
}

import SwiftUI

/// The one Pro page on the Mac, which every locked feature opens: what Pro adds, and where it is
/// bought (`MacProSheet`). The iOS page sells it (`PaywallView.swift`).
struct PaywallView: View {
    var highlightedFeature: PremiumFeature?

    var body: some View {
        MacProSheet(pro: SubscriptionStore.shared.status, highlightedFeature: highlightedFeature)
    }
}

#Preview {
    PaywallView(highlightedFeature: .aiReading)
}

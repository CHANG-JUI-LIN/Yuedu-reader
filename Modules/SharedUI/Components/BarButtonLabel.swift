import SwiftUI

/// The label of a bar's 關閉, 完成 and the like: on iOS its symbol, named for VoiceOver by the
/// button; on the Mac the name itself, as a Mac's sheets have them.
struct BarButtonLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        #if os(macOS)
        Text(title)
        #else
        Image(systemName: systemImage)
        #endif
    }
}

#Preview {
    NavigationStack {
        Text("Page").toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {} label: { BarButtonLabel(localized("關閉"), systemImage: "xmark") }.accessibilityLabel(localized("關閉"))
            }
        }
    }
}

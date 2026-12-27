import SwiftUI

extension View {
    /// For a button whose label draws the whole of it, its shape and fill included. A Mac puts a
    /// grey bezel of its own around such a label; iOS adds nothing.
    @ViewBuilder
    func labelDrawsButton() -> some View {
        #if os(macOS)
        buttonStyle(.plain)
        #else
        self
        #endif
    }
}

#Preview {
    Button {} label: {
        Text(localized("登入"))
            .foregroundStyle(DSColor.textOnAccent)
            .padding()
            .background(DSColor.accent, in: RoundedRectangle(cornerRadius: DSRadius.lg))
    }
    .labelDrawsButton()
    .padding()
}

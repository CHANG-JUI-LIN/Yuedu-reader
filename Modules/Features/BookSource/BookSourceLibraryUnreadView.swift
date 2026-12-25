import SwiftUI

/// In place of the source library while its file cannot be read (`BookSourceStore.isUnread`),
/// where the screen would otherwise say there are no sources.
struct BookSourceLibraryUnreadView: View {
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            UnavailableLabel(localized("無法讀取來源配置資料"), systemImage: "exclamationmark.triangle")
        } actions: {
            UnavailableActions {
                Button(localized("重試"), action: retry)
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Says why an action was refused, over the screen it was asked for on.
    func operationFailureAlert(_ message: Binding<String?>) -> some View {
        alert(
            localized("操作失敗"),
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            ),
            presenting: message.wrappedValue
        ) { _ in
            Button(localized("確定"), role: .cancel) {}
        } message: {
            Text($0)
        }
    }
}

#Preview {
    BookSourceLibraryUnreadView {}
}

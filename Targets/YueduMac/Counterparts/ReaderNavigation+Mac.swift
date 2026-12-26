import SwiftUI

// The iPhone's reader is pushed or covers the page it was opened from; on the Mac a book has its
// own window (`MacWindows`). These stand where the shared pages name the iOS navigation.

/// The bookshelf's card transition on iOS, which no Mac page has.
@MainActor
final class ReaderNavigationCoordinator {}

extension EnvironmentValues {
    @Entry var readerNavigator: ReaderNavigationCoordinator?
}

extension View {
    /// The edge swipe back, a touch gesture.
    func reservingNavigationBackSwipe() -> some View { self }

    func onChanged<V: Equatable>(of value: V, _ action: @escaping (V) -> Void) -> some View {
        onChange(of: value) { _, newValue in action(newValue) }
    }
}

/// A shared page that shows a reader hands the book to its window and goes away.
struct BookReaderView: View {
    let bookId: UUID
    var openingTOCTarget: ReaderTOCTarget?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear.onAppear {
            MacWindows.shared.openBook(bookId, at: openingTOCTarget)
            dismiss()
        }
    }
}

/// 開始閱讀 on a 青空文庫 work that is not on the shelf yet: the work is downloaded and converted
/// here, then opens in its window. Leaving the page meanwhile cancels the import.
struct AozoraReaderEntry: View {
    let work: AozoraWork
    @EnvironmentObject private var store: BookStore
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label(localized("無法開啟書籍"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(localized("重試")) { attempt += 1 }
                }
            } else {
                ProgressView(localized("載入中…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: attempt) { await openWork() }
    }

    private func openWork() async {
        error = nil
        do {
            let copy = try await dependencies.aozoraLibrary.readingCopy(work: work, store: store)
            MacWindows.shared.openBook(copy.id)
            dismiss()
        } catch is CancellationError {
            // The page was left; nothing to show.
        } catch {
            // The service has logged it (`AppLogger.network`).
            self.error = error.localizedDescription
        }
    }
}

#Preview {
    AozoraReaderEntry(work: AozoraCatalogIndex.preview.newWorks[0])
        .environmentObject(BookStore())
}

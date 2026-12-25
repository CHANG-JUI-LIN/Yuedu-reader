import SwiftUI

// MARK: - BookSourceImportReviewSheet

/// The book-source import confirmation list, assembled once. Every route that reviews an
/// import presents this: 書源管理's own importers, the `yuedu://import/…` deep link, and a
/// pack shared in from another app.
struct BookSourceImportReviewSheet: View {
    @ObservedObject var coordinator: BookSourceImportCoordinator
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        if let pending = coordinator.pending {
            SourceImportConfirmList(
                title: localized("匯入來源配置"),
                plan: pending.plan,
                existingClock: { coordinator.existingClock(for: $0) },
                showsComments: $coordinator.showsComments,
                confirmTitle: localized("匯入"),
                extraOptions: {
                    BookSourceImportOptionsSection(
                        options: $coordinator.options,
                        groupCandidates: BookSourceStore.shared.groupCounts().map {
                            BookSourceGroupCandidate(name: $0.name, count: $0.count)
                        }
                    )
                },
                onConfirm: onConfirm,
                onCancel: onCancel
            )
        }
    }
}

// MARK: - BookSourceImportReviewHost

/// A self-contained review sheet for callers that have no coordinator of their own — a pack
/// shared in from another app, or the in-page WebView importer, which presents from UIKit.
///
/// Owns the coordinator so the sheet's lifetime owns the pending plan; the routes above are
/// one-shot, unlike 書源管理, which keeps its coordinator across several importers.
struct BookSourceImportReviewHost: View {
    let sources: [BookSource]
    /// Which handoff this sheet reviews; it names the write the confirmation makes.
    let route: BookSourceImportRoute
    /// Called with the number of sources written once the user confirms.
    let onFinish: (Int) -> Void
    let onCancel: () -> Void

    @StateObject private var coordinator: BookSourceImportCoordinator
    @State private var failureMessage: String?
    /// The library could not be read, so the list cannot be built yet; the pack waits here.
    @State private var libraryIsUnread = false

    init(
        sources: [BookSource],
        route: BookSourceImportRoute,
        onFinish: @escaping (Int) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.sources = sources
        self.route = route
        self.onFinish = onFinish
        self.onCancel = onCancel
        _coordinator = StateObject(wrappedValue: BookSourceImportCoordinator(route: route))
    }

    var body: some View {
        Group {
            if libraryIsUnread {
                NavigationStack {
                    BookSourceLibraryUnreadView(retry: buildList)
                        .navigationTitle(localized("匯入來源配置"))
                        .toolbarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(action: onCancel) { Image(systemName: "xmark") }
                                    .accessibilityLabel(localized("取消"))
                            }
                        }
                }
            } else {
                BookSourceImportReviewSheet(
                    coordinator: coordinator,
                    onConfirm: commit,
                    onCancel: onCancel
                )
            }
        }
        // Here rather than in an initialiser: `@StateObject` is only valid once the view is
        // installed.
        .onAppear {
            if coordinator.pending == nil { buildList() }
        }
        .operationFailureAlert($failureMessage)
    }

    private func buildList() {
        BookSourceStore.shared.whenRead { _ in
            do {
                try coordinator.present(sources: sources)
                libraryIsUnread = false
            } catch {
                libraryIsUnread = true
            }
        }
    }

    private func commit() {
        do {
            onFinish(try coordinator.confirmImport())
        } catch {
            failureMessage = error.localizedDescription
        }
    }
}

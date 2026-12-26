import SwiftUI

/// What a file or link handed to the app asks and says at the app's root (`SharedImportQueueDrainer`):
/// the review list of a shared 來源配置 or 語音源 pack, 匯入中 while a file is read, and the
/// outcome. One at a time: the outcome's alert comes before a pack's review.
struct SharedImportReviews: ViewModifier {
    @ObservedObject private var importDrainer = SharedImportQueueDrainer.shared

    func body(content: Content) -> some View {
        content
            .sheet(
                item: Binding(
                    get: {
                        // An outcome alert takes precedence, same ordering as the customization
                        // handoff above.
                        importDrainer.lastOutcome == nil ? importDrainer.bookSourceReviewRequest : nil
                    },
                    set: { request in
                        guard request == nil,
                              let id = importDrainer.bookSourceReviewRequest?.id else { return }
                        importDrainer.didPresentBookSourceReview(requestID: id)
                    }
                )
            ) { request in
                BookSourceImportReviewHost(
                    sources: request.sources,
                    route: .shared,
                    onFinish: { count in
                        importDrainer.didPresentBookSourceReview(requestID: request.id)
                        // Report through the drainer's own alert rather than a second mechanism.
                        importDrainer.lastOutcome = SharedImportQueueDrainer.Outcome(
                            importedCount: count,
                            failureCount: 0,
                            importedBookSourceCount: count
                        )
                    },
                    onCancel: {
                        importDrainer.didPresentBookSourceReview(requestID: request.id)
                    }
                )
            }
            // A shared 語音源 pack (FB-325): after the outcome alert and any 來源配置 pack from the
            // same drain, through the list 語音源設定's own import opens.
            .ttsSourceImportReview(
                Binding(
                    get: {
                        importDrainer.lastOutcome == nil && importDrainer.bookSourceReviewRequest == nil
                            ? importDrainer.ttsSourceReviewRequest : nil
                    },
                    set: { request in
                        guard request == nil,
                              let id = importDrainer.ttsSourceReviewRequest?.id else { return }
                        importDrainer.didPresentTTSSourceReview(requestID: id)
                    }
                )
            ) { count in
                importDrainer.lastOutcome = SharedImportQueueDrainer.Outcome(
                    importedCount: count,
                    failureCount: 0
                )
            }
            .overlay(alignment: .bottom) {
                if importDrainer.activeImportCount > 0 {
                    ProgressView(localized("匯入中，請稍候…"))
                        .padding(DSSpacing.md)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md))
                        .padding(DSSpacing.md)
                }
            }
            .alert(
                localized("匯入"),
                isPresented: Binding(
                    get: { importDrainer.lastOutcome != nil },
                    set: { isPresented in
                        if !isPresented { importDrainer.lastOutcome = nil }
                    }
                ),
                presenting: importDrainer.lastOutcome
            ) { _ in
                Button(localized("確定"), role: .cancel) {
                    importDrainer.lastOutcome = nil
                }
            } message: { outcome in
                Text(Self.message(for: outcome))
            }
    }

    static func message(for outcome: SharedImportQueueDrainer.Outcome) -> String {
        let imported = outcome.importedCount
        let failed = outcome.failureCount
        let summary: String
        if imported > 0 && failed == 0 {
            summary = String(format: localized("成功匯入 %d 個項目"), imported)
        } else if imported > 0 {
            summary = String(
                format: localized("成功匯入 %1$d 個項目，%2$d 個失敗"), imported, failed)
        } else {
            summary = String(format: localized("%d 個項目匯入失敗"), failed)
        }
        // Why, as the Files importer says it; the count above already gives the total, so
        // a long batch of failures keeps the alert short.
        let reasons = outcome.failures.prefix(Self.reasonLimit)
        return reasons.isEmpty ? summary : summary + "\n\n" + reasons.joined(separator: "\n")
    }

    static let reasonLimit = 3
}

import SwiftUI

// MARK: - TTSSourceImportReviewHost

/// The import confirmation list for online narration engines — Legado's
/// `ImportHttpTtsDialog`, which is the book-source dialog minus the options that only make
/// sense for a book source: `HttpTTS` has no group, no comment field, and upstream overwrites
/// the whole record rather than keeping parts of the local copy.
///
/// The list itself, the 新增/更新/已有 states and the per-row JSON editor are the shared
/// `SourceImportConfirmList`.
struct TTSSourceImportReviewHost: View {
    /// What the pack parsed to.
    let sources: [ImportedTTSSource]
    /// The library as it stands, for the state badges and the merge.
    let existing: [ImportedTTSSource]
    /// Hands back the merged library and how many rows were taken.
    let onFinish: (_ merged: [ImportedTTSSource], _ importedCount: Int) -> Void
    let onCancel: () -> Void

    @StateObject private var plan: SourceImportPlan<ImportedTTSSource>
    private let clocks: [String: Int64]
    /// `HttpTTS` carries no comment, so the switch has nothing to show and stays off.
    @State private var showsComments = false

    init(
        sources: [ImportedTTSSource],
        existing: [ImportedTTSSource],
        onFinish: @escaping (_ merged: [ImportedTTSSource], _ importedCount: Int) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.sources = sources
        self.existing = existing
        self.onFinish = onFinish
        self.onCancel = onCancel
        let clocks = TTSSourceImportMerge.existingUpdateClocks(in: existing)
        self.clocks = clocks
        _plan = StateObject(
            wrappedValue: SourceImportPlan(incoming: sources) { clocks[$0] }
        )
    }

    var body: some View {
        SourceImportConfirmList(
            title: localized("匯入語音源"),
            plan: plan,
            existingClock: { clocks[$0] },
            showsComments: $showsComments,
            confirmTitle: localized("匯入"),
            extraOptions: { EmptyView() },
            onConfirm: {
                let selected = plan.selectedSources
                onFinish(
                    TTSSourceImportMerge.merged(existing: existing, importing: selected),
                    selected.count
                )
            },
            onCancel: onCancel
        )
    }
}

// MARK: - Presentation

extension View {
    /// The 語音源 import confirmation list and its write, for every route that imports a
    /// 語音源 pack: 語音源設定's own import, a shared or opened file, and 來源配置's import
    /// when the JSON turns out to hold 語音源 (FB-325). One place writes the merged library.
    func ttsSourceImportReview(
        _ review: Binding<PendingTTSSourceReview?>,
        onImported: @escaping (_ count: Int) -> Void
    ) -> some View {
        modifier(TTSSourceImportReviewPresentation(review: review, onImported: onImported))
    }
}

private struct TTSSourceImportReviewPresentation: ViewModifier {
    @Binding var review: PendingTTSSourceReview?
    let onImported: (Int) -> Void
    @Bindable private var gs = GlobalSettings.shared

    func body(content: Content) -> some View {
        content.sheet(item: $review) { pending in
            TTSSourceImportReviewHost(
                sources: pending.sources,
                existing: gs.importedTTSSources,
                onFinish: { merged, count in
                    gs.importedTTSSources = merged
                    review = nil
                    onImported(count)
                },
                onCancel: { review = nil }
            )
        }
    }
}

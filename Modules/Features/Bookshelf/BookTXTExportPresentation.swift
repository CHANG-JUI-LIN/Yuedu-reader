import SwiftUI

extension View {
    /// Runs 匯出 TXT for the book `request` names, then opens the share sheet. A book with chapters
    /// not downloaded says how many are left out before the file is handed on.
    func bookTXTExport(_ request: Binding<BookTXTExport.Request?>) -> some View {
        modifier(BookTXTExportModifier(request: request))
    }
}

private struct BookTXTExportModifier: ViewModifier {
    @Binding var request: BookTXTExport.Request?
    @EnvironmentObject private var store: BookStore
    @State private var incomplete: BookTXTExport.Result?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                if request != nil {
                    ProgressView(localized("正在匯出…"))
                        .padding(DSSpacing.lg)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md))
                }
            }
            .task(id: request?.id) { await export() }
            .alert(
                String(format: localized("有 %d 章沒有下載"), incomplete?.missingCount ?? 0),
                isPresented: Binding(get: { incomplete != nil }, set: { if !$0 { incomplete = nil } }),
                presenting: incomplete
            ) { result in
                Button(localized("匯出")) { SystemShareSheet.present(fileURL: result.fileURL) }
                Button(localized("取消"), role: .cancel) {}
            } message: { result in
                Text(String(format: localized("只會匯出已下載的 %d 章。"), result.chapterCount))
            }
            .alert(
                localized("匯出失敗"),
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button(localized("好"), role: .cancel) {}
            } message: { Text($0) }
    }

    private func export() async {
        guard let running = request, let book = store.readingBook(id: running.bookID) else {
            request = nil
            return
        }
        defer { if request == running { request = nil } }
        do {
            let result = try await BookTXTExport.write(book)
            guard !Task.isCancelled else { return }
            if result.missingCount > 0 {
                incomplete = result
            } else {
                SystemShareSheet.present(fileURL: result.fileURL)
            }
        } catch is CancellationError {
            return
        } catch {
            AppLogger.error("⟐ TXT export failed", error: error, context: ["book": running.bookID.uuidString])
            failure = error.localizedDescription
        }
    }
}

#Preview("匯出 TXT") {
    @Previewable @State var request: BookTXTExport.Request? = nil
    return Button(localized("匯出 TXT")) { request = .init(bookID: UUID()) }
        .bookTXTExport($request)
        .environmentObject(BookStore())
}

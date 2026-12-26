import SwiftUI
import UniformTypeIdentifiers

/// 匯入書籍…: from the shelf's ＋, the menu bar's ⌘O in any window, and files dropped on the main
/// window. Books go through the same importer as on iOS (`LocalBookImportService`); any other file
/// the app reads, a 來源配置 pack or a theme, goes where one opened from Finder does
/// (`SharedImportQueueDrainer`).
@MainActor
@Observable
final class MacBookImport {
    /// The file picker is up.
    var picksBooks = false
    /// 網址匯入's sheet is up.
    var importsAddress = false
    /// The file being copied into the library; nil when none is.
    private(set) var current: String?
    /// The files that could not be read, named together once the rest are in.
    var failures: [String] = []

    var isImporting: Bool { current != nil }

    func pickBooks() {
        guard !isImporting else { return }
        picksBooks = true
    }

    /// Returns the books it shelved.
    @discardableResult
    func importFiles(_ urls: [URL], into library: BookStore) async -> [ReadingBook] {
        guard !isImporting else { return [] }
        // JSON and ZIP hold a book or something else: the drainer reads them to tell.
        let isBook = { (url: URL) in
            let fileExtension = url.pathExtension.lowercased()
            return LocalBookImportService.supportedExtensions.contains(fileExtension) && !["json", "zip"].contains(fileExtension)
        }
        let books = urls.filter(isBook)
        for other in urls where !isBook(other) {
            Task { await SharedImportQueueDrainer.shared.openFile(other) }
        }
        guard let first = books.first else { return [] }
        current = first.lastPathComponent
        defer { current = nil }
        do {
            let result = try await LocalBookImportService.importBooks(at: books, store: library) { _, name in current = name }
            failures = result.failures
            return result.books
        } catch {
            // Only cancellation ends the batch early, and nothing cancels it.
            AppLogger.error("Mac book import stopped", error: error)
            return []
        }
    }
}

struct MacBookImportPresentation: ViewModifier {
    @Bindable var importer: MacBookImport
    /// The books just shelved.
    let onImport: ([ReadingBook]) -> Void
    @EnvironmentObject private var library: BookStore
    @State private var dropTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !importer.isImporting, !files.isEmpty else { return false }
                run(files)
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: DSRadius.md)
                        .strokeBorder(DSColor.accent, lineWidth: 3)
                        .padding(DSSpacing.xs)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if let file = importer.current {
                    ProgressView(file)
                        .controlSize(.small)
                        .padding(DSSpacing.md)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md))
                        .padding(DSSpacing.md)
                }
            }
            .fileImporter(isPresented: $importer.picksBooks,
                          allowedContentTypes: LocalBookImportService.supportedContentTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    run(urls)
                case .failure(let error):
                    AppLogger.error("Mac book picker failed", error: error)
                    importer.failures = [error.localizedDescription]
                }
            }
            .sheet(isPresented: $importer.importsAddress) {
                NavigationStack {
                    URLImportTab { importer.importsAddress = false }
                        .navigationTitle(localized("網址匯入"))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(localized("取消")) { importer.importsAddress = false }
                            }
                        }
                }
                .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
            }
            .alert(
                localized("匯入失敗："),
                isPresented: Binding(get: { !importer.failures.isEmpty }, set: { if !$0 { importer.failures = [] } })
            ) {
                Button(localized("好")) {}
            } message: {
                Text(importer.failures.joined(separator: "\n"))
            }
    }

    private func run(_ urls: [URL]) {
        Task {
            let books = await importer.importFiles(urls, into: library)
            if !books.isEmpty { onImport(books) }
        }
    }
}

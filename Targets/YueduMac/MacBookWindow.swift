//
//  MacBookWindow.swift
//  Yuedu Mac
//
//  A book's own window. The window group is keyed by the book (`MacBookWindowTarget`), and
//  opening a book that already has a window brings that window forward instead of opening a
//  second one: a book is read in one window at a time, so no two readers save places for it.
//  Technotes/MacLayout-2026-12-16.md §4.1.
//

import SwiftUI

/// The scene identifiers of the app's windows.
enum MacWindowID {
    /// The app's main window (`MacMainWindow`).
    static let main = "main"
    /// A book's window (`MacBookWindow`), one per book.
    static let book = "book"
    /// 設定 (`MacSettingsWindow`).
    static let settings = "settings"
    /// The audiobook player (`MacPlayerWindow`).
    static let player = "player"
}

/// What a book window reads: the value its window group is keyed by.
enum MacBookWindowTarget: Codable, Hashable {
    /// A book on the shelf, by its record.
    case shelfBook(UUID)
    #if DEBUG
    /// A file outside the library, for the `-mac-open-book` launch argument: no saved place.
    case file(path: String)
    #endif
}

struct MacBookWindow: View {
    /// Nil only for a window the system restored without its value.
    let target: MacBookWindowTarget?

    var body: some View {
        Group {
            switch target {
            case .shelfBook(let id): MacShelfBookWindow(bookID: id)
            #if DEBUG
            case .file(let path): MacFileWindow(url: URL(fileURLWithPath: path))
            #endif
            case nil: MacMissingBookView()
            }
        }
        .frame(minWidth: 480, minHeight: 480)
    }
}

private struct MacMissingBookView: View {
    var body: some View {
        ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed")
    }
}

#if DEBUG
private struct MacFileWindow: View {
    @Environment(MacReaderAppearance.self) private var appearance
    @Environment(MacProStatus.self) private var pro
    let url: URL
    @State private var reader: MacReaderSession?

    var body: some View {
        Group {
            // Something to appear before the reader exists: an empty group never appears, so the
            // window would never open its book.
            if let reader { MacReaderView(reader: reader) } else { Color.clear }
        }
        .onAppear { if reader == nil { reader = MacReaderSession(fileURL: url, appearance: appearance, pro: pro) } }
        .onDisappear { reader?.close() }
    }
}
#endif

/// A library book's window: the book is readied, then shown in the reader for its kind, as on iOS
/// (`BookReaderView`).
private struct MacShelfBookWindow: View {
    let bookID: UUID

    @EnvironmentObject private var library: BookStore
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(MacReaderAppearance.self) private var appearance
    @Environment(MacProStatus.self) private var pro

    private enum Stage {
        case readying
        /// What kept the book from being readied.
        case failed(String)
        case ready
    }

    @State private var stage = Stage.readying
    @State private var reader: MacReaderSession?
    /// Counts the tries: 重試 readies the book again.
    @State private var tries = 0
    /// This window among the book's readers (`ReadingResourceUsage`).
    @State private var readerID = UUID()
    @State private var holdsRemoteCopy = false
    @State private var remoteFailure = RemoteReaderFailureAlertState()

    private var book: ReadingBook? { library.readingBook(id: bookID) }

    var body: some View {
        Group {
            if let book {
                switch stage {
                case .readying: MacReaderWaitingView(title: book.title)
                case .failed(let message): failed(message)
                case .ready: content(book)
                }
            } else {
                // A window restored at launch for a book deleted since has nothing to read.
                MacMissingBookView()
            }
        }
        .task(id: tries) { await makeReady() }
        .onAppear { ReadingResourceUsage.shared.retain(bookID: bookID, ownerID: readerID) }
        .onDisappear(perform: closed)
        // 換源 put another copy in the book's place: its window is open.
        .onChange(of: reader?.source?.successor) { _, successor in if successor != nil { dismiss() } }
        .onReceive(dependencies.remoteLibrary.failurePublisher) { failure in
            remoteFailure.receive(failure, bookID: bookID, isReady: reader != nil)
        }
        .alert(localized("遠端內容載入失敗"),
               isPresented: Binding(get: { remoteFailure.failure != nil }, set: { if !$0 { remoteFailure.dismiss() } }),
               presenting: remoteFailure.failure) { _ in
            Button(localized("關閉")) { dismiss() }
            Button(localized("取消"), role: .cancel) { remoteFailure.dismiss() }
        } message: { failure in
            Text(failure.message)
        }
    }

    @ViewBuilder
    private func content(_ book: ReadingBook) -> some View {
        switch book.resolvedPipelineKind {
        case .audio:
            // Played in the player's window: this one closes.
            Color.clear.onAppear {
                if !NowPlayingHub.shared.openIfAudiobook(book, store: library) {
                    AppLogger.error("Audiobook could not open in the player", context: ["book": bookID.uuidString])
                }
                dismiss()
            }
        case .video:
            VideoPlayerView(content: .shelf(bookID), onClose: { dismiss() })
        case .manga, .fixedPage:
            MacPictureBookView(bookID: bookID)
        case .epub, .txt, .html:
            if let reader {
                if let publication = reader.fixedPages {
                    MacPictureBookView(bookID: bookID, epub: (publication, reader))
                } else {
                    MacReaderView(reader: reader)
                }
            } else {
                Color.clear.onAppear {
                    reader = MacReaderSession(book: book, library: library, appearance: appearance, pro: pro)
                }
            }
        }
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label(localized("無法開啟書籍"), systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(localized("重試")) { tries += 1 }
        }
        .navigationTitle(book?.title ?? "")
    }

    /// A library's copy is downloaded, and a converted book brought up to this build's converter.
    private func makeReady() async {
        guard let book else {
            AppLogger.error("Book window has no shelf book", context: ["book": bookID.uuidString])
            return
        }
        if case .ready = stage { return }
        stage = .readying
        if tries == 0 {
            library.updateLastOpened(bookId: bookID)
            AppLogger.info("[MacReader] book window opened", context: ["book": bookID.uuidString])
        }
        do {
            if book.remoteSource != nil {
                if !holdsRemoteCopy {
                    RemoteLibraryCache.shared.retain(bookID)
                    holdsRemoteCopy = true
                }
                _ = try await dependencies.remoteLibrary.prepare(bookID: bookID, store: library)
                try Task.checkCancellation()
            }
        } catch is CancellationError {
            return
        } catch {
            stage = .failed(error.localizedDescription)
            return
        }
        if book.isConvertedAtImport {
            do {
                _ = try await ConvertedBookRegenerator.prepare(book: book, store: library, readerID: readerID)
            } catch is CancellationError {
                return
            } catch {
                // Opening never waits on a failure: the existing EPUB still reads.
                AppLogger.error("Regenerating a converted book failed; opening the existing EPUB", error: error,
                                context: ["book": bookID.uuidString])
            }
        }
        stage = .ready
    }

    private func closed() {
        reader?.close()
        let wasLastReader = ReadingResourceUsage.shared.release(bookID: bookID, ownerID: readerID)
        if holdsRemoteCopy {
            RemoteLibraryCache.shared.release(bookID)
            if wasLastReader { dependencies.remoteLibrary.release(bookID: bookID) }
            holdsRemoteCopy = false
        }
        MacWindows.shared.bookWindowClosed(bookID)
    }
}

/// A book on its way: being downloaded, converted or laid out.
struct MacReaderWaitingView: View {
    let title: String
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        let colors = MacReaderSpread.Colors(appearance.style)
        ProgressView(localized("載入中…"))
            .foregroundStyle(Color(nsColor: colors.text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Color(nsColor: colors.background).ignoresSafeArea() }
            .navigationTitle(title)
            .preferredColorScheme(colors.isDark ? .dark : .light)
    }
}

#Preview {
    MacBookWindow(target: nil)
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-book-window-preview.json")))
        .environment(MacReaderAppearance())
        .environment(MacProStatus())
}

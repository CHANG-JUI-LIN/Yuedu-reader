//
//  MacRootView.swift
//  Yuedu Mac
//
//  The main window: an EPUB picked with 開啟書籍… opens in it. The bookshelf replaces this entry
//  (Technotes/MacAppPlan-2026-12-14.md).
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacRootView: View {
    @State private var reader: MacReaderSession?
    @State private var picksBook = false
    /// The picked file, readable while its book is open (App Sandbox).
    @State private var openedFile: URL?

    var body: some View {
        Group {
            if let reader {
                MacReaderView(reader: reader)
            } else {
                VStack(spacing: 20) {
                    let appIcon: PlatformImage = NSApplication.shared.applicationIconImage
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 128, height: 128)
                        .accessibilityHidden(true)
                    Button(localized("Mac.OpenBook")) { picksBook = true }
                        .controlSize(.large)
                        .keyboardShortcut("o")
                }
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .fileImporter(isPresented: $picksBook, allowedContentTypes: [.epub]) { result in
            switch result {
            case .success(let url):
                open(url)
            case .failure(let error):
                AppLogger.error("Mac book picker failed", error: error)
            }
        }
        .onDisappear { closeFile() }
        #if DEBUG
        .task { openBookFromLaunchArguments() }
        #endif
    }

    #if DEBUG
    /// `-mac-open-book <path>`: opens a book inside the app's container without the picker, to
    /// check the reader from the command line (with `-mac-snapshot-page`).
    private func openBookFromLaunchArguments() {
        guard reader == nil, let path = UserDefaults.standard.string(forKey: "mac-open-book") else { return }
        reader = MacReaderSession(fileURL: URL(fileURLWithPath: path), bookID: (path as NSString).lastPathComponent)
    }
    #endif

    private func open(_ url: URL) {
        closeFile()
        guard url.startAccessingSecurityScopedResource() else {
            AppLogger.error("Picked book is not readable", context: ["file": url.lastPathComponent])
            return
        }
        openedFile = url
        reader = MacReaderSession(fileURL: url, bookID: url.lastPathComponent)
    }

    private func closeFile() {
        openedFile?.stopAccessingSecurityScopedResource()
        openedFile = nil
    }
}

#Preview {
    MacRootView()
}

import SwiftUI

/// The audiobook player in a window of its own, as Apple Books has it on the Mac: the iOS app's
/// player page. Closing the window leaves the book playing, with the controls at the main window's
/// sidebar (`MacNowPlayingBar`).
struct MacPlayerWindow: View {
    @ObservedObject private var hub = NowPlayingHub.shared

    var body: some View {
        Group {
            if hub.source == .audiobook, let id = hub.audiobookBookId {
                AudiobookReaderView(bookId: id, detailIsPresenter: hub.playerReturnsToDetailPage, opensOutOfRootBar: true)
                    // A new book is a new page; so is the shelf book a transient one became.
                    .id(id)
            } else {
                ContentUnavailableView(localized("有聲書"), systemImage: "headphones")
            }
        }
        .frame(minWidth: DSLayout.macPlayerWindowSize.width, minHeight: DSLayout.macPlayerWindowSize.height)
        .onDisappear { hub.isPlayerOpen = false }
    }
}

#Preview {
    MacPlayerWindow()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-player-preview.json")))
}

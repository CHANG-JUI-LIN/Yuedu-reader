import SwiftUI

/// Opens the app's windows from code that is no view: a shared page or service that asks for a
/// book. The windows' own views hand it SwiftUI's action as they appear.
@MainActor
final class MacWindows {
    static let shared = MacWindows()

    private var openWindow: OpenWindowAction?
    /// Where a book asked for at a 目錄 entry opens, until its window reads it.
    private var openings: [UUID: ReaderTOCTarget] = [:]
    /// What a page that opened a book does once its window has closed.
    private var closings: [UUID: () -> Void] = [:]

    func use(_ action: OpenWindowAction) { openWindow = action }

    /// Brings the book's window forward, or opens one.
    func openBook(_ id: UUID, at target: ReaderTOCTarget? = nil, onClose: (() -> Void)? = nil) {
        guard let openWindow else {
            AppLogger.error("A book was opened before any window could open it", context: ["book": id.uuidString])
            return
        }
        openings[id] = target
        closings[id] = onClose
        openWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(id))
        if target != nil { NotificationCenter.default.post(name: Self.openingChanged, object: nil, userInfo: ["book": id]) }
    }

    func open(_ windowID: String) { openWindow?(id: windowID) }

    /// The entry the book was asked for at, once.
    func takeOpening(of id: UUID) -> ReaderTOCTarget? { openings.removeValue(forKey: id) }

    func bookWindowClosed(_ id: UUID) { closings.removeValue(forKey: id)?() }

    /// A book that has a window was asked for at a 目錄 entry (`userInfo["book"]`).
    static let openingChanged = Notification.Name("MacWindows.openingChanged")
}

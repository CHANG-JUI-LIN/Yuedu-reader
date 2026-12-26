import Combine
import SwiftUI

/// Opens the app's windows from code that is no view: a shared page or service that asks for a
/// book, and the audiobook player, which `NowPlayingHub` opens and closes. The windows' own views
/// hand it SwiftUI's actions as they appear (`MacAppRoot`).
@MainActor
final class MacWindows {
    static let shared = MacWindows()

    /// For the shared pages' `openBookWindow`.
    let opener = BookWindowOpener { id, target, onClose in
        MacWindows.shared.openBook(id, at: target, onClose: onClose)
    }

    private var openWindow: OpenWindowAction?
    private var dismissWindow: DismissWindowAction?
    /// Where a book asked for at a 目錄 entry opens, until its window reads it.
    private var openings: [UUID: ReaderTOCTarget] = [:]
    /// What a page that opened a book does once its window has closed.
    private var closings: [UUID: () -> Void] = [:]
    private var subscriptions: Set<AnyCancellable> = []

    private init() {
        let hub = NowPlayingHub.shared
        // The hub says the player opened or closed; its window follows. `@Published` sends the new
        // value before it is stored, so the window opens a turn later, when it can be read.
        hub.$isPlayerOpen.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] isOpen in
            if isOpen {
                self?.openWindow?(id: MacWindowID.player)
            } else {
                self?.dismissWindow?(id: MacWindowID.player)
            }
        }.store(in: &subscriptions)
        // The book a closed window goes on narrating, asked for from what plays.
        hub.$appRootDestination.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] destination in
            hub.appRootDestination = nil
            switch destination {
            case .narratedBook(let id): self?.openBook(id)
            case .audiobookPlayer: hub.isPlayerOpen = true
            }
        }.store(in: &subscriptions)
    }

    func use(_ open: OpenWindowAction, _ dismiss: DismissWindowAction) {
        openWindow = open
        dismissWindow = dismiss
    }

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

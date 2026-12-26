import SwiftUI

/// Opens a book in a window of its own, beside the page that asks for it: the Mac's way. Where it
/// is nil (iOS), a page pushes its reader or covers itself with it.
///
/// A class, so SwiftUI finds the environment value unchanged: a closure never compares equal.
@MainActor
final class BookWindowOpener {
    private let open: (UUID, ReaderTOCTarget?, (() -> Void)?) -> Void

    init(open: @escaping (UUID, ReaderTOCTarget?, (() -> Void)?) -> Void) { self.open = open }

    /// - Parameter onClose: run once the window has closed, as a pushed reader's page hears that it
    ///   was left.
    func callAsFunction(_ id: UUID, at target: ReaderTOCTarget? = nil, onClose: (() -> Void)? = nil) {
        open(id, target, onClose)
    }
}

extension EnvironmentValues {
    @Entry var openBookWindow: BookWindowOpener?
}

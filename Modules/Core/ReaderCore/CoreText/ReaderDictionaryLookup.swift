import UIKit

/// 查字典 in the reader's selection menu (FB-307): the selected word or phrase in the system
/// dictionary, the same one iOS's own 查詢 opens. It needs no network and no Pro once a
/// dictionary is downloaded; when no downloaded dictionary has the term, the system sheet
/// itself offers 管理 to download one (設定 › 一般 › 字典), so the reader does not ask first.
///
/// All three selection menus (paged CoreText, scroll mode, the HTML/CSS engine) offer it,
/// translations included: unlike AI 查詞 it cites nothing in the book.
@MainActor
enum ReaderDictionaryLookup {
    /// A word or short phrase, the same limit AI 查詞 uses: a sentence is not a dictionary term.
    static func isCandidate(_ text: String?) -> Bool {
        guard let text else { return false }
        return AIWordLookup.isCandidate(text)
    }

    /// The menu item. `handler` runs on tap; the caller presents once its menu has gone.
    static func menuAction(handler: @escaping @MainActor @Sendable () -> Void) -> UIAction {
        UIAction(title: localized("查字典"), image: UIImage(systemName: "character.book.closed")) { _ in
            handler()
        }
    }

    /// Presents the system dictionary over whatever `view`'s window shows on top.
    static func present(term: String, from view: UIView) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard var presenter = view.window?.rootViewController else {
            AppLogger.error("⟐ dictionary: no window to present from", context: ["length": "\(trimmed.count)"])
            return
        }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        let dictionary = UIReferenceLibraryViewController(term: trimmed)
        // A presenter still mid-transition presents from the transition's own completion.
        if let coordinator = presenter.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [presenter] _ in
                presenter.present(dictionary, animated: true)
            }
        } else {
            presenter.present(dictionary, animated: true)
        }
    }
}

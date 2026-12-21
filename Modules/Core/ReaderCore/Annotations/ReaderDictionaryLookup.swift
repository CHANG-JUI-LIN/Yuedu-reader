import UIKit

/// 查字典 in the reader's selection menu (FB-307), modelled on Legado's 字典: the selected word
/// or short phrase opens the dictionary sheet (`ReaderDictionarySheet`), one tab per enabled
/// 字典規則, with the system dictionary — the one iOS's own 查詢 opens — a button away.
///
/// All three selection menus (paged CoreText, scroll mode, the HTML/CSS engine) offer it,
/// translations included: unlike AI 查詞 it cites nothing in the book. Free, unlike the AI items.
@MainActor
enum ReaderDictionaryLookup {
    /// A word or short phrase, the same limit AI 查詞 uses: a sentence is not a dictionary term.
    static func isCandidate(_ text: String?) -> Bool {
        guard let text else { return false }
        return AIWordLookup.isCandidate(text)
    }

    /// The menu item. `handler` runs on tap; the caller asks for the sheet (`request`) once its
    /// menu has gone, as the AI items do.
    static func menuAction(handler: @escaping @MainActor @Sendable () -> Void) -> UIAction {
        UIAction(title: localized("查字典"), image: UIImage(systemName: "character.book.closed")) { _ in
            handler()
        }
    }

    /// Asks the reader for the dictionary sheet on `term` (`ReaderView`).
    static func request(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NotificationCenter.default.post(name: .coreTextDictionarySelectionRequested, object: nil,
                                        userInfo: ["text": trimmed])
    }

    /// Presents the system dictionary on `term` over whatever is on top — the dictionary sheet.
    /// When no downloaded dictionary has the term, the system sheet itself offers 管理 to
    /// download one (設定 › 一般 › 字典).
    static func presentSystemDictionary(term: String) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var presenter = scene?.keyWindow?.rootViewController else {
            AppLogger.error("⟐ dictionary: no window to present the system dictionary from")
            return
        }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        let dictionary = UIReferenceLibraryViewController(term: term)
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

extension Notification.Name {
    static let coreTextDictionarySelectionRequested = Notification.Name("coreTextDictionarySelectionRequested")
}

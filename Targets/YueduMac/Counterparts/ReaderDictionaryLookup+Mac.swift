import AppKit

/// 系統字典 on the Mac: the Dictionary app, at the word.
@MainActor
enum ReaderDictionaryLookup {
    static func isCandidate(_ text: String?) -> Bool {
        guard let text else { return false }
        return AIWordLookup.isCandidate(text)
    }

    static func presentSystemDictionary(term: String) {
        var address = URLComponents()
        address.scheme = "dict"
        address.host = ""
        address.path = "/" + term
        guard let url = address.url, NSWorkspace.shared.open(url) else {
            AppLogger.error("⟐ dictionary: the Dictionary app could not be opened")
            return
        }
    }
}

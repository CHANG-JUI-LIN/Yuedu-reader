import Foundation

/// Why a source could not answer (design §5's `SourceFailure`), typed so empty and failed can
/// be told apart. The text is the underlying error's own, so nothing on screen changes, and
/// the underlying error is what gets logged.
struct SourceFailure: Error, LocalizedError {
    enum Kind: String, Codable, Hashable, Sendable {
        case authentication, network, timeout, parse, rejected, invalidAddress, connectionRemoved, unavailable, other
    }

    let kind: Kind
    /// The HTTP status of a `rejected` answer.
    let status: Int?
    let underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }

    init(kind: Kind, status: Int? = nil, underlying: any Error) {
        self.kind = kind
        self.status = status
        self.underlying = underlying
    }
}

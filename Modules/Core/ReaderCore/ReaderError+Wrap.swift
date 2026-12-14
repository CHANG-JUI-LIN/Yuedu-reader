import Foundation

// The domain errors of book sources, rule parsing and chapter content, sorted into
// `ReaderError`'s categories.

extension ReaderError {
    // MARK: Auto-categorization factory method

    /// Automatically categorizes based on the underlying error type.
    static func wrap(_ error: Error) -> ReaderError {
        if error is ReaderError {
            return error as! ReaderError
        }
        if let fetchErr = error as? FetchError {
            switch fetchErr {
            case .httpError, .cloudflareChallengeRequired, .invalidURL, .noSearchURL,
                 .encodingError, .emptyContent, .sourceAPIError, .responseTooLarge:
                return .network(underlying: fetchErr)
            case .volumeSeparator:
                return .rendering(underlying: fetchErr)
            }
        }
        if error is ModernRuleEngineError {
            return .parse(underlying: error)
        }
        if error is BookContentProviderError {
            return .rendering(underlying: error)
        }
        if let urlErr = error as? URLError {
            return .network(underlying: urlErr)
        }
        return .unknown(underlying: error)
    }
}

// MARK: - Convenience Extension

extension Error {
    /// Wraps any error as a ReaderError
    var asReaderError: ReaderError { ReaderError.wrap(self) }
}

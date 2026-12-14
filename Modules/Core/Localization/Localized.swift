import Foundation

/// Every user-facing string goes through here (`AGENTS.md`, Conventions); each key exists in all
/// five `.lproj`, as `scripts/check_localizations.rb` checks.
func localized(_ key: String, bundle: Bundle = .main) -> String {
    NSLocalizedString(key, bundle: bundle, comment: "")
}

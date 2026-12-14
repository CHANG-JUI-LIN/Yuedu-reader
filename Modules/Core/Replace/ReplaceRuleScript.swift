import Foundation

/// A replace rule's `@js:` replacement: a script that computes each match's replacement, as
/// legado-E and MD3 run it (`RegexExtensions.kt`, `CharSequence.replace`). Upstream Legado
/// has no such replacement and inserts the text as written.
///
/// For each match the script sees the matched text as `result` and is evaluated in a scope
/// of its own (Legado's fresh `ScriptBindings` per match); its value, as a string, is the
/// replacement. Only regex rules run it: a plain rule is Legado's `String.replace`.
///
/// Differences from the forks:
/// - `chapter` and `book` are the engine's empty bridges, not the chapter and book being
///   read: no caller of `ReplaceRuleEngine` has them.
/// - `java` is the source bridge `JSCoreEngine` installs, a superset of legado-E's
///   `RegexJsExtensions` (`log`, `t2s`, `s2t`, `get`, `put`); MD3 binds no `java`.
/// - A script that runs away stops at `JSCoreEngine`'s own timeout (30 s), not at the rule's
///   3 s: the regex timeout is checked between matches.
struct ReplaceRuleScript {
    private static let prefix = "@js:"

    /// The script, without its `@js:` prefix.
    let source: String
    private(set) var runs = 0

    enum Outcome {
        case output(String)
        /// The script threw (or timed out); the message is the engine's.
        case failed(String)
    }

    /// Nil unless `replacement` starts with `@js:` (ASCII, as Legado's `startsWith`).
    init?(replacement: String) {
        guard replacement.hasPrefix(Self.prefix) else { return nil }
        source = String(replacement.dropFirst(Self.prefix.count))
    }

    /// The script's value for one match. Rhino's `undefined` and `null` come back to Legado
    /// as null, which `.toString()` turns into "null" (`RhinoScriptEngine.unwrapReturnValue`).
    mutating func run(on match: String) -> Outcome {
        runs += 1
        let source = self.source
        return Self.engine.withEngine { engine in
            let value = engine.evaluateIsolated(source, result: JSCoreEngine.ScriptString(match))
            if let error = engine.lastError { return .failed(error) }
            return .output(value ?? "null")
        }
    }

    /// Legado's `quoteReplacementJs`: backslashes doubled, nothing else, so the
    /// `appendReplacement` that follows keeps a backslash but still expands `$n`.
    static func quoted(_ output: String) -> String {
        output.replacingOccurrences(of: "\\", with: "\\\\")
    }

    /// One engine for every replace script, as Legado shares one Rhino engine: building a
    /// `JSCoreEngine` costs about 10 ms, and Markdown applies the rules to every block. Each
    /// script runs in its own scope (`evaluateIsolated`), so sharing leaks nothing between
    /// matches. Every caller of `ReplaceRuleEngine` runs off the main thread, so waiting on
    /// the lock never blocks it.
    private static let engine = SharedEngine()

    private final class SharedEngine: @unchecked Sendable {
        private let lock = NSLock()
        private var engine: JSCoreEngine?

        func withEngine<T>(_ body: (JSCoreEngine) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            let engine = self.engine ?? JSCoreEngine()
            self.engine = engine
            return body(engine)
        }
    }
}

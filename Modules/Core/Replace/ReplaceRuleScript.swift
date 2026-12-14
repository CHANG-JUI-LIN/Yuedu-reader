import Foundation
import JavaScriptCore

/// A replace rule's `@js:` replacement: a script that computes each match's replacement, as
/// legado-E and MD3 run it (`RegexExtensions.kt`, `CharSequence.replace`). Upstream Legado
/// has no such replacement and inserts the text as written.
///
/// For each match the script sees the matched text as `result` and is evaluated in a scope
/// of its own (Legado's fresh `ScriptBindings` per match); its value, as a string, is the
/// replacement. Only regex rules run it: a plain rule is Legado's `String.replace`.
///
/// The script runs in a context of its own, not the book-source engine: a replace rule is
/// imported from anywhere and applied to every book, TXT and Markdown included, so it gets
/// only what replacing text needs. `java` has legado-E's `RegexJsExtensions` (`log`, `t2s`,
/// `s2t`, `get`, `put`) and nothing that reaches the network, cookies, files or the source
/// caches; JavaScriptCore itself has no `fetch` or `XMLHttpRequest`.
///
/// Differences from the forks:
/// - `chapter` and `book` are not bound: no caller of `ReplaceRuleEngine` has them.
/// - `get`/`put` share one store across the matches of one rule over one text, as legado-E's
///   `RuleData` does for one `replace` call; a new text or rule starts empty.
/// - Names a script assigns without declaring become globals of the shared context, which
///   Rhino's fresh `ScriptBindings` would drop.
/// - A script that runs away is abandoned after 30 s, with its context, as `JSCoreEngine`
///   abandons a source script: the regex timeout (3 s) is checked between matches.
struct ReplaceRuleScript {
    private static let prefix = "@js:"

    /// The script, without its `@js:` prefix.
    let source: String
    private(set) var runs = 0
    /// `java.put`'s store for this rule over this text.
    private let data = DataStore()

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
        return Self.sandbox.run(LegadoRhinoNormalizer.normalize(source).source, result: match, data: data)
    }

    /// Legado's `quoteReplacementJs`: backslashes doubled, nothing else, so the
    /// `appendReplacement` that follows keeps a backslash but still expands `$n`.
    static func quoted(_ output: String) -> String {
        output.replacingOccurrences(of: "\\", with: "\\\\")
    }

    final class DataStore: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func put(_ key: String, _ value: String) { lock.lock(); values[key] = value; lock.unlock() }
        func get(_ key: String) -> String { lock.lock(); defer { lock.unlock() }; return values[key] ?? "" }
    }

    /// One context for every replace script, as Legado shares one Rhino engine: Markdown
    /// applies the rules to every block. Each match runs inside a function call of its own,
    /// so what a script declares stays in that call. Every caller of `ReplaceRuleEngine` runs
    /// off the main thread, so waiting on the sandbox never blocks it.
    private static let sandbox = Sandbox()

    /// The JSContext and the serial queue it runs on. A script past the timeout leaves both
    /// behind (JavaScriptCore cannot stop it) and the next run makes new ones.
    final class Sandbox: @unchecked Sendable {
        static let timeout: TimeInterval = 30
        private let lock = NSLock()
        private var current: (context: JSContext, queue: DispatchQueue)?

        func run(_ source: String, result: String, data: DataStore) -> Outcome {
            lock.lock()
            defer { lock.unlock() }
            let (context, queue) = current ?? Self.make()
            current = (context, queue)
            let box = OutcomeBox()
            let done = DispatchSemaphore(value: 0)
            // Only ever touched on its own serial queue.
            nonisolated(unsafe) let jsContext = context
            queue.async {
                box.set(Self.evaluate(source, result: result, data: data, in: jsContext))
                done.signal()
            }
            if done.wait(timeout: .now() + Self.timeout) == .timedOut {
                current = nil
                AppLogger.parse("replace script abandoned after \(Int(Self.timeout)) s")
                return .failed("script timed out after \(Int(Self.timeout)) s")
            }
            return box.get() ?? .failed("script gave no outcome")
        }

        private final class OutcomeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var outcome: Outcome?
            func set(_ value: Outcome) { lock.lock(); outcome = value; lock.unlock() }
            func get() -> Outcome? { lock.lock(); defer { lock.unlock() }; return outcome }
        }

        private static func evaluate(_ source: String, result: String, data: DataStore, in context: JSContext) -> Outcome {
            var thrown: String?
            context.exceptionHandler = { _, exception in
                thrown = exception?.toString() ?? "script error"
            }
            defer { context.exceptionHandler = nil }
            let java = javaObject(data: data, in: context)
            let run = context.objectForKeyedSubscript("__yueduReplaceRun")
            let value = run?.call(withArguments: [source, result, java as Any])
            if let thrown { return .failed(thrown) }
            guard let value, !value.isUndefined, !value.isNull else { return .output("null") }
            return .output(value.toString() ?? "null")
        }

        /// legado-E's `RegexJsExtensions`, and nothing more.
        private static func javaObject(data: DataStore, in context: JSContext) -> JSValue? {
            guard let java = JSValue(newObjectIn: context) else { return nil }
            let log: @convention(block) (JSValue) -> JSValue = { message in
                AppLogger.parse("replace script log: \(message.toString() ?? "")")
                return message
            }
            let t2s: @convention(block) (String) -> String = {
                $0.applyingTransform(.init("Traditional-Simplified"), reverse: false) ?? $0
            }
            let s2t: @convention(block) (String) -> String = {
                $0.applyingTransform(.init("Traditional-Simplified"), reverse: true) ?? $0
            }
            let put: @convention(block) (String, JSValue) -> JSValue = { key, value in
                data.put(key, value.toString() ?? "")
                return value
            }
            let get: @convention(block) (String) -> String = { data.get($0) }
            java.setObject(log, forKeyedSubscript: "log" as NSString)
            java.setObject(t2s, forKeyedSubscript: "t2s" as NSString)
            java.setObject(s2t, forKeyedSubscript: "s2t" as NSString)
            java.setObject(put, forKeyedSubscript: "put" as NSString)
            java.setObject(get, forKeyedSubscript: "get" as NSString)
            return java
        }

        private static func make() -> (JSContext, DispatchQueue) {
            let context = JSContext()!
            // A direct eval in the script is Rhino source too (`LegadoRhinoNormalizer`).
            let rhinoSource: @convention(block) (JSValue) -> JSValue = { value in
                guard value.isString, let source = value.toString() else { return value }
                return JSValue(object: LegadoRhinoNormalizer.normalize(source).source, in: value.context)
            }
            context.setObject(rhinoSource, forKeyedSubscript: "__yueduRhinoSource" as NSString)
            // Direct eval inside a function: the script's value is its completion value, and
            // its declarations belong to this call.
            context.evaluateScript("""
                var __yueduReplaceRun = function (__yueduReplaceSource, result, java) {
                    return eval(__yueduReplaceSource);
                };
                """)
            return (context, DispatchQueue(label: "yuedu.replace-script"))
        }
    }
}

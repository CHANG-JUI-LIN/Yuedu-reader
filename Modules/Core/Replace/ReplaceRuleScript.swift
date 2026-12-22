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
/// - Each rule over each text gets a context of its own, so a name a script assigns without
///   declaring lives on across that rule's matches (Rhino's fresh `ScriptBindings` would drop
///   it) but never reaches another rule or another book's text.
/// - A script that runs away is stopped after 30 s by `JSScriptWatchdog`, as `JSCoreEngine`
///   stops a source script: the regex timeout (3 s) is checked between matches.
struct ReplaceRuleScript {
    private static let prefix = "@js:"

    /// The script, without its `@js:` prefix.
    let source: String
    private(set) var runs = 0
    /// This rule's context and `java.put`'s store, over this text.
    private let state = RunState()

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
        return Self.sandbox.run(LegadoRhinoNormalizer.normalize(source).source, result: match, state: state)
    }

    /// Legado's `quoteReplacementJs`: backslashes doubled, nothing else, so the
    /// `appendReplacement` that follows keeps a backslash but still expands `$n`.
    static func quoted(_ output: String) -> String {
        output.replacingOccurrences(of: "\\", with: "\\\\")
    }

    /// One rule over one text: its context, made on first use in the sandbox's VM, and its
    /// `get`/`put` values. Touched only on the sandbox's queue, under its lock.
    final class RunState: @unchecked Sendable {
        fileprivate var context: JSContext?
        fileprivate var generation = -1
        fileprivate var values: [String: String] = [:]
    }

    /// Replace scripts' one virtual machine, the serial queue every script runs on, and the
    /// watchdog that stops a script past the timeout. Contexts are per rule over a text
    /// (`RunState`), in one VM until a timeout gives up on it.
    private static let sandbox = Sandbox()

    final class Sandbox: @unchecked Sendable {
        static let timeout: TimeInterval = 30
        private let lock = NSLock()
        private var machine: Machine?

        /// A VM, its queue, and the watchdog armed on its context group when it was made.
        private struct Machine {
            let vm: JSVirtualMachine
            let queue: DispatchQueue
            let watchdog: JSScriptWatchdog.Handle?

            init() {
                vm = JSVirtualMachine()
                queue = DispatchQueue(label: "yuedu.replace-script")
                // Every context of a VM shares its group, where the watchdog lives. Made
                // before anything runs in the VM, so this thread touches it alone.
                watchdog = JSContext(virtualMachine: vm).flatMap { JSScriptWatchdog.arm($0) }
            }
        }
        /// Bumped when a timeout gives up on the VM: a `RunState` holding a context of an
        /// older one makes a new context.
        private var generation = 0

        func run(_ source: String, result: String, state: RunState) -> Outcome {
            lock.lock()
            defer { lock.unlock() }
            let current = machine ?? Machine()
            machine = current
            let generation = self.generation
            nonisolated(unsafe) let vm = current.vm
            let box = OutcomeBox()
            let done = DispatchSemaphore(value: 0)
            current.queue.async {
                if state.context == nil || state.generation != generation {
                    state.context = Self.makeContext(in: vm)
                    state.generation = generation
                }
                box.set(Self.evaluate(source, result: result, state: state, watchdog: current.watchdog))
                done.signal()
            }
            if done.wait(timeout: .now() + Self.timeout) == .timedOut {
                // The watchdog stops the script at its next tick. What runs next runs in a new
                // VM on a new queue, so a script the watchdog cannot stop holds up nothing.
                current.watchdog?.abandon()
                machine = nil
                self.generation += 1
                AppLogger.parse("replace script stopped after \(Int(Self.timeout)) s")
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

        private static func evaluate(
            _ source: String, result: String, state: RunState, watchdog: JSScriptWatchdog.Handle?
        ) -> Outcome {
            guard let context = state.context else { return .failed("no script context") }
            var thrown: String?
            context.exceptionHandler = { _, exception in
                thrown = exception?.toString() ?? "script error"
            }
            defer { context.exceptionHandler = nil }
            let java = javaObject(state: state, in: context)
            let run = context.objectForKeyedSubscript("__yueduReplaceRun")
            let call = { run?.call(withArguments: [source, result, java as Any]) }
            let value = watchdog.map { $0.running(call) } ?? call()
            if let thrown { return .failed(thrown) }
            guard let value, !value.isUndefined, !value.isNull else { return .output("null") }
            return .output(value.toString() ?? "null")
        }

        /// legado-E's `RegexJsExtensions`, and nothing more.
        private static func javaObject(state: RunState, in context: JSContext) -> JSValue? {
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
            // Called from the script, on the sandbox's queue.
            let put: @convention(block) (String, JSValue) -> JSValue = { key, value in
                state.values[key] = value.toString() ?? ""
                return value
            }
            let get: @convention(block) (String) -> String = { state.values[$0] ?? "" }
            java.setObject(log, forKeyedSubscript: "log" as NSString)
            java.setObject(t2s, forKeyedSubscript: "t2s" as NSString)
            java.setObject(s2t, forKeyedSubscript: "s2t" as NSString)
            java.setObject(put, forKeyedSubscript: "put" as NSString)
            java.setObject(get, forKeyedSubscript: "get" as NSString)
            return java
        }

        private static func makeContext(in vm: JSVirtualMachine) -> JSContext {
            let context = JSContext(virtualMachine: vm)!
            // A direct eval in the script is Rhino source too (`LegadoRhinoNormalizer`).
            let rhinoSource: @convention(block) (JSValue) -> JSValue = { value in
                guard value.isString, let source = value.toString() else { return value }
                return JSValue(object: LegadoRhinoNormalizer.normalize(source).source, in: value.context)
            }
            context.setObject(rhinoSource, forKeyedSubscript: "__yueduRhinoSource" as NSString)
            JSCoreEngine.installRhinoCompatibility(in: context)
            // Direct eval inside a function: the script's value is its completion value, and
            // its declarations belong to this call.
            context.evaluateScript("""
                var __yueduReplaceRun = function (__yueduReplaceSource, result, java) {
                    return eval(__yueduReplaceSource);
                };
                """)
            return context
        }
    }
}

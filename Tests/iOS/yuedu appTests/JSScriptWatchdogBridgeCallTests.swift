import Foundation
import JavaScriptCore
import Testing
@testable import yuedu_app

/// Stopping the script a timeout gave up on must not land inside a bridge call. Crashlytics
/// 5e9ce82c (3.0.3, 13 crashes): JavaScriptCore turns the array `java.getElements` returned into
/// a JS array after the method has returned, the watchdog terminated the script in the middle of
/// that, and `objectToValue` read address 0. A failure here is mostly the test host crashing.
///
/// The scripts loop forever and the tests wait for them to end: only the watchdog ends them. It
/// counts a script's CPU time, so how long that takes depends on how busy the machine is.
@Suite("JSScriptWatchdog and bridge calls", .serialized)
struct JSScriptWatchdogBridgeCallTests {
    private static let patience: DispatchTimeInterval = .seconds(45)

    /// A context as the engine makes one, with the bridges alone.
    private final class Runtime: @unchecked Sendable {
        let context = JSContext()!
        let java = LegadoJSBridge()
        let source = LegadoSourceBridge(
            bookSourceUrl: "", bookSourceName: "", bookSourceGroup: "",
            bookSourceComment: "", loginUrl: "", header: "", loginCheckJs: ""
        )
        let watchdog: JSScriptWatchdog.Handle

        init() throws {
            watchdog = try #require(JSScriptWatchdog.arm(context))
            context.setObject(java, forKeyedSubscript: "java" as NSString)
            context.setObject(source, forKeyedSubscript: "source" as NSString)
        }

        func run(_ script: String) {
            _ = watchdog.running { context.evaluateScript(script) }
        }

        /// Runs `script` on a thread of its own; signals once it has ended.
        func start(_ script: String) -> DispatchSemaphore {
            let ended = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                self.run(script)
                ended.signal()
            }
            return ended
        }
    }

    /// CPU, not sleep: the watchdog counts the script's running time.
    private static func burn(_ seconds: TimeInterval) {
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {}
    }

    /// Bridge objects, as real elements are.
    private static func nodes() -> [LegadoStrResponse] {
        [LegadoStrResponse(url: "a", body: ""), LegadoStrResponse(url: "b", body: "")]
    }

    @Test("a script that spends its time in getElements is stopped between the calls, not in one", .timeLimit(.minutes(4)))
    func stopsAroundListReturningCalls() throws {
        for _ in 0..<5 {
            let runtime = try Runtime()
            let called = DispatchSemaphore(value: 0)
            runtime.java.getElementsHandler = { _ in
                called.signal()
                Self.burn(0.12)
                return (0..<50).map { "item \($0)" }
            }
            let ended = runtime.start("while (true) { java.getElements('li'); }")
            #expect(called.wait(timeout: .now() + Self.patience) == .success)
            runtime.watchdog.abandon()
            #expect(ended.wait(timeout: .now() + Self.patience) == .success, "the abandoned script runs on")
        }
    }

    /// Every bridge call that answers a list or a map after running a rule's or a header's
    /// script, with that script the one running when the timeout gives up.
    @Test("a script stopped inside a bridge call that answers a list or a map takes the outer one with it", .timeLimit(.minutes(4)), arguments: [
        "java.getElements('li')", "java.getElementValue('li')", "java.getStringList('li')",
        "java.ajaxAll(['https://a.example/x'])", "source.getHeaderMap()",
        // Answers a string: the nested script has to stop here as well.
        "java.getString('li')",
    ])
    func stopsNestedScript(call: String) throws {
        let runtime = try Runtime()
        let called = DispatchSemaphore(value: 0)
        // Unowned: the bridges hold these closures, and the runtime holds the bridges.
        let runaway = { [unowned runtime] in
            called.signal()
            runtime.run("while (true) {}")
        }
        runtime.java.getElementsHandler = { _ in runaway(); return Self.nodes() }
        runtime.java.getElementHandler = { _ in runaway(); return Self.nodes() }
        runtime.java.getStringListHandler = { _ in runaway(); return ["a", "b"] }
        runtime.java.getStringHandler = { _ in runaway(); return "a" }
        runtime.java.sourceHeadersProvider = { runaway(); return ["a": "b"] }
        runtime.java.networkHandler = { request, _ in .bodyOnly(request: request, body: "answered") }
        runtime.source.getHeaderMapHandler = { runaway(); return ["a": "b"] }

        let ended = runtime.start("while (true) { \(call); }")
        #expect(called.wait(timeout: .now() + Self.patience) == .success)
        runtime.watchdog.abandon()
        #expect(ended.wait(timeout: .now() + Self.patience) == .success, "\(call): the abandoned script runs on")
    }

    /// A rule's script that calls `java` again inside `java.getElements`: the two calls have the
    /// same `this`, and the inner one's list must not be taken for the script itself.
    @Test("a nested script is not stopped in the calls it makes on the same bridge", .timeLimit(.minutes(4)))
    func stopsNestedScriptAroundItsOwnCalls() throws {
        for _ in 0..<3 {
            let runtime = try Runtime()
            let called = DispatchSemaphore(value: 0)
            runtime.java.getElementsHandler = { [unowned runtime] _ in
                runtime.run("while (true) { java.getElementValue('a'); }")
                return Self.nodes()
            }
            runtime.java.getElementHandler = { _ in
                called.signal()
                Self.burn(0.12)
                return Self.nodes()
            }
            let ended = runtime.start("while (true) { java.getElements('li'); }")
            #expect(called.wait(timeout: .now() + Self.patience) == .success)
            runtime.watchdog.abandon()
            #expect(ended.wait(timeout: .now() + Self.patience) == .success, "the abandoned script runs on")
        }
    }

    @Test("an evaluation the timeout abandons before its script starts does not run it in the new context", .timeLimit(.minutes(2)))
    func abandonedEvaluationStaysInItsContext() {
        let engine = JSCoreEngine()
        engine.scriptTimeout = 1
        // Reading `result` in outlasts the timeout: it waits for the engine to be reset.
        let engineReset = DispatchSemaphore(value: 0)
        let readIn = DispatchSemaphore(value: 0)
        engine.sourceBridge.loginHandler = { engineReset.wait(); return "" }
        engine.sourceBridge.evalJSHandler = { _ in readIn.signal(); return "" }
        engine.evaluate("""
        var has = Object.prototype.hasOwnProperty, slow = true;
        Object.prototype.hasOwnProperty = function (k) {
            if (slow) { slow = false; source.login(); }
            return has.call(this, k);
        };
        """)
        let late = engine.evaluate("leaked = 1; source.evalJS('')", result: "{\"a\":1}")
        #expect(late == nil, "reading the result in should have outlasted the timeout")
        engineReset.signal()
        #expect(readIn.wait(timeout: .now() + Self.patience) == .success, "the script did not run")
        #expect(engine.evaluate("typeof leaked") == "undefined")
    }
}

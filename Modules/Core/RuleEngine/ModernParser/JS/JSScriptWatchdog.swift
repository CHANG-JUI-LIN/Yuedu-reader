import Darwin
import Foundation
import JavaScriptCore
import os

/// Stops a script a `JSCoreEngine` timeout gave up on.
///
/// The timeout resets the engine onto a new queue and context, and the old context's script
/// kept running for as long as it liked: Crashlytics 9c4b0a95 (3.0.1 build 150, background
/// check of 1424 sources) — MetricKit's CPU exception, 90 s of CPU in 93 s, 27 of 28 samples
/// in one JavaScriptCore Yarr regex under `String.prototype.replace`, on a queue the timeout
/// had already abandoned.
///
/// JavaScriptCore has no public way to stop a running script. Its watchdog,
/// `JSContextGroupSetExecutionTimeLimit` (`JSContextRefPrivate.h`, not in the iOS SDK headers),
/// is the only one, so it is looked up by name. Measured on macOS 27.3 JavaScriptCore,
/// 2026-11-23: it cuts a script inside a single native `replace` (one that ran 8.25 s
/// unwatched stopped 1.5 s after a 1 s limit) and inside a single Yarr match, and the context
/// runs the next script normally afterwards; with it armed, a JS benchmark ran 149–169 ms
/// against 151–161 ms without.
///
/// The watchdog asks `shouldTerminate` once per `tick` of a script's running time. The answer
/// is "no" until the engine abandons the context, so a script is never cut by the watchdog on
/// its own: the engine's timeout (`onJSQueueWithTimeout`, which discounts network and
/// user waits) stays the one place that decides a script ran too long. A "no" does not re-arm
/// the watchdog, so the callback arms it again for the next tick.
///
/// It stops a script only while the script's own JavaScript runs, never while a bridge method
/// is running or its result is being converted. JavaScriptCore builds the JS array for an
/// `NSArray` (or object for an `NSDictionary`) with calls that answer NULL once the script is
/// terminated, and uses the NULL: Crashlytics 5e9ce82c (3.0.3), `objectToValue` reading address
/// 0 under `java.getElements`, reproduced on macOS 27.4 and an iOS 27.2 simulator (2026-12-22).
/// So the engine marks what it runs (`Handle.running`), and an ask that lands anywhere else is
/// put off until the script is back in JavaScript.
///
/// App Review risk: this resolves a symbol JavaScriptCore exports but does not declare in
/// its public headers (maintainer accepted the risk, 2026-11-23). If App Review objects, this
/// file is the whole of it: `arm` returning nil leaves the engine as it was before, abandoned
/// scripts running to their end.
enum JSScriptWatchdog {
    /// How long a script runs between two asks. An abandoned script stops within about this
    /// long once it is back in JavaScript, plus whatever native call (a regex) it is inside.
    static let tick: TimeInterval = 0.5

    /// One VM's "abandoned" mark, and the scripts running in it.
    ///
    /// Retained for the life of the process, never released: the watchdog can ask through it
    /// whenever the context's VM runs JavaScript, and an abandoned context outlives the engine
    /// that made it (its script holds it). One small object per context the engine creates.
    final class Handle: @unchecked Sendable {
        private struct State {
            var isAbandoned = false
            var hasStopped = false
            /// The scripts running now, innermost last: for each, the bridge call it runs
            /// inside (nil for one Swift started outside any).
            var scripts: [ObjectIdentifier?] = []
        }
        /// The VM's group. Used only while the VM runs a script, which keeps it alive.
        private let group: JSContextGroupRef

        fileprivate init(group: JSContextGroupRef) { self.group = group }

        private let state = OSAllocatedUnfairLock(initialState: State())

        fileprivate var isAbandoned: Bool { state.withLock { $0.isAbandoned } }

        /// The context's script stops at the watchdog's next ask in its JavaScript.
        func abandon() { state.withLock { $0.isAbandoned = true } }

        /// Runs `script` as JavaScript the watchdog may stop. Only the evaluation itself belongs
        /// in it: a value converted to JS in here could be cut halfway (see the type's comment).
        func running<T>(_ script: () -> T) -> T {
            let call = Handle.currentCall
            state.withLock { $0.scripts.append(call) }
            defer {
                let outerRunsOn = state.withLock {
                    $0.scripts.removeLast()
                    return $0.hasStopped && !$0.scripts.isEmpty
                }
                // A stopped script's termination can end with it, at the JavaScriptCore calls
                // the bridge method makes next. The script around it is abandoned as well: ask
                // again.
                if outerRunsOn { ask(after: 0) }
            }
            return script()
        }

        /// Arms the watchdog to ask `shouldTerminate` once the VM's script has run for `interval`.
        fileprivate func ask(after interval: TimeInterval) {
            JSScriptWatchdog.setExecutionTimeLimit?(
                group, interval, JSScriptWatchdog.shouldTerminate, Unmanaged.passUnretained(self).toOpaque()
            )
        }

        /// On an ask: whether the script can be stopped here, recorded as stopped if so. It can
        /// when the innermost bridge call in progress is the one the innermost script runs in;
        /// a deeper one means that a bridge method, or the conversion of its result, is on top.
        fileprivate func stopIfInScript() -> Bool {
            let call = Handle.currentCall
            return state.withLock {
                guard let script = $0.scripts.last, script == call else { return false }
                $0.hasStopped = true
                return true
            }
        }

        /// The bridge call this thread is in, or nil. JavaScriptCore keeps it current until the
        /// call's result has been converted.
        ///
        /// Told apart by the call's `currentArguments`: one array per call, made on first use and
        /// kept until the call ends. Asked for through Objective-C, because Swift's
        /// `JSContext.currentArguments()` hands out a copy. `currentThis` does not tell calls
        /// apart: it is the same object for every call on one bridge, and a rule's script that
        /// calls `java` inside `java.getElements` was stopped in its own call.
        private static var currentCall: ObjectIdentifier? {
            guard JSContext.current() != nil else { return nil }
            let arguments = (JSContext.self as AnyObject).perform(#selector(JSContext.currentArguments))
            return arguments.map { ObjectIdentifier($0.takeUnretainedValue()) }
        }
    }

    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetExecutionTimeLimit = @convention(c) (
        JSContextGroupRef, Double, ShouldTerminate?, UnsafeMutableRawPointer?
    ) -> Void

    private static let setExecutionTimeLimit: SetExecutionTimeLimit? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else {
            AppLogger.parse("JavaScriptCore watchdog unavailable; a timed-out source script keeps running", level: .anomaly)
            return nil
        }
        return unsafeBitCast(symbol, to: SetExecutionTimeLimit.self)
    }()

    /// Arms the watchdog on `context`'s VM (each `JSContext()` has its own). Nil when the
    /// symbol is missing.
    static func arm(_ context: JSContext) -> Handle? {
        guard setExecutionTimeLimit != nil,
              let group = JSContextGetGroup(context.jsGlobalContextRef) else { return nil }
        let handle = Unmanaged.passRetained(Handle(group: group)).takeUnretainedValue()
        handle.ask(after: tick)
        return handle
    }

    /// Runs on the script's own thread, with its VM locked.
    private static let shouldTerminate: ShouldTerminate = { _, info in
        guard let info else { return false }
        let handle = Unmanaged<Handle>.fromOpaque(info).takeUnretainedValue()
        let isAbandoned = handle.isAbandoned
        if isAbandoned, handle.stopIfInScript() { return true }
        // Put off, it asks again at once: a script that spends nearly all its time in bridge
        // calls is in its own JavaScript too briefly for a longer interval to find it there.
        handle.ask(after: isAbandoned ? 0 : tick)
        return false
    }
}

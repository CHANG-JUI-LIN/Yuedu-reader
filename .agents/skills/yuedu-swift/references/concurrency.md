# Concurrency in Yuedu

## Build settings (verified 2026-12-03, Xcode 27.2, Swift 6.4.2)

```bash
export DEVELOPER_DIR="$(bash scripts/sim.sh xcode)"
xcodebuild -project Yuedu-Reader.xcodeproj -target "<target>" -configuration <Debug|Release> -showBuildSettings 2>/dev/null \
  | grep -E '^\s*(SWIFT_VERSION|SWIFT_STRICT_CONCURRENCY|SWIFT_APPROACHABLE_CONCURRENCY|SWIFT_DEFAULT_ACTOR_ISOLATION|SWIFT_UPCOMING_FEATURE_[A-Z_]+|OTHER_SWIFT_FLAGS) ='
```

| Target (Debug = Release) | `SWIFT_VERSION` | Approachable concurrency | Default isolation | Also set |
|---|---|---|---|---|
| `yuedu app` | 6.0 | no | unset (nonisolated) | `SWIFT_STRICT_CONCURRENCY = complete`, nine `SWIFT_UPCOMING_FEATURE_*` |
| `yuedu appTests` | 6.0 | YES | unset | `MEMBER_IMPORT_VISIBILITY`, Swift Testing plugin path |
| `yuedu appUITests` | 6.0 | YES | unset | as above + `-module-alias Testing=_Testing_Unavailable` |
| Widget, ShareExtension | 6.0 | no | unset | — |

- Xcode's `Swift.xcspec` applies `SWIFT_STRICT_CONCURRENCY` and the Swift 6 upcoming
  features only when the language version is 4–5. In Swift 6 mode checking is always
  complete and errors, and of the app target's nine feature lines only `MemberImportVisibility`
  passes a flag. Probe: `-swift-version 6 -strict-concurrency=minimal` still errors.
- `SWIFT_APPROACHABLE_CONCURRENCY = YES` in Swift 6 mode adds `NonisolatedNonsendingByDefault`
  and `InferIsolatedConformances` (the rest of its list is already in Swift 6). The UI-test
  compile line in the build log shows exactly those two; the unit-test target has the same
  settings. For the app target their absence is read from the settings (no compile line seen).
- Settings live in `project.pbxproj` (ten `SWIFT_VERSION = 6.0` entries).
  `xcconfig/Yuedu-reader_common.xcconfig` is not referenced; only `Yuedu-reader_version.xcconfig` is.
- History: `Technotes/Swift6MigrationPlan-2026-10-17.md` (plan) and the `build(swift6)` /
  `refactor(swift6)` commits.

## Where does this code run? (app target)

| Code | Runs on |
|---|---|
| Method of a `@MainActor` type (sync or `async`) | main |
| Body of `await MainActor.run { … }` | main |
| `.task { }` / `Task { }` started from a view or `@MainActor` code — the parts between awaits | main |
| `nonisolated` / unannotated `async` func, or `@concurrent` | global executor (off main) |
| `nonisolated(nonsending)` `async` func | the caller's actor |
| Synchronous func | the caller's thread — a heavy sync call inside a main-actor `async` method is main-thread work |
| `Task.detached { }` | global executor |
| `actor` method | that actor's executor (off main); `SourceScriptHost` uses its source's GCD serial queue |
| `persistQueue.async`, `SourceScriptThread.run` | their GCD queue |
| `queue.sync` from main | **main blocks** until the queue drains everything ahead of it |

Probes (macOS, toolchain from `scripts/sim.sh xcode`):

```swift
func onMainThread() -> Bool { Thread.isMainThread }   // isMainThread is an error in an async body
final class Worker { func work() async -> Bool { onMainThread() } }
@MainActor func check() async { print("onMain=\(await Worker().work())") }
// -swift-version 6                                           → onMain=false  (app target)
// + -enable-upcoming-feature NonisolatedNonsendingByDefault  → onMain=true   (test targets)
```

- Placement is fixed where the function is compiled. `Worker` built without the feature and
  called from a module with it still printed `onMain=false`; a helper declared in the
  feature module printed `onMain=true`. So app code called from a test behaves as in the app;
  only async helpers declared in test files run on their caller's actor.
- Data races: a non-`Sendable` class captured by `Task.detached`, and a global `var`, compile
  silently in Swift 5 minimal, warn with `complete`, and are errors in Swift 6. Region
  isolation is diagnosed after type checking, so `swiftc -typecheck` misses it; build instead.
- Runtime isolation. Two cases were probed: an `@objc` method of a `@MainActor` class called
  off main (via `perform`), and a main-actor closure passed to a Swift 5 module's callback API
  (`@preconcurrency import`) and run off main. Both ran in Swift 5 and trapped in Swift 6
  (exit 133, `EXC_BREAKPOINT`). Both crash stacks begin `_dispatch_assert_queue_fail` ←
  `dispatch_assert_queue` ← `_swift_task_checkIsolatedSwift` ←
  `swift_task_isCurrentExecutorWithFlagsImpl`, followed by the closure itself, or by
  `_checkExpectedExecutor` ← the `@objc` method. A crash with that stack means a callback
  reached main-actor code off main. Fix where it is delivered, or hop explicitly. Objective-C
  framework callbacks were not probed: reproduce the case before relying on it.

## Rules

- **Heavy work: compute off main, publish once.**

  ```swift
  // Store method (main)
  func reload() {
      Task { [url] in
          let loaded = await Self.decodeLibrary(at: url)   // @concurrent, off main
          self.apply(loaded)                               // one assignment on main
      }
  }
  @concurrent
  nonisolated static func decodeLibrary(at url: URL) async -> [BookSource] {
      SourcePerfTrace.span("sources.load", "main=\(Thread.isMainThread)") { … }
  }
  ```

  Mark heavy async functions `@concurrent`, as `ReplaceRuleEngine`, `ReaderBookSearchMatcher`
  and the browser engine's resource adapters (`TXTBrowserLayoutResourceAdapter`) do. In the app target this changes nothing at runtime. It states
  the intent and keeps them off main if `NonisolatedNonsendingByDefault` is ever turned on.
  `Task.detached` around them is redundant.

- **Stores are `@MainActor`.** `BookStore`, `BookSourceStore`, `ReplaceRuleStore`,
  `GlobalSettings`, `RSSStore`, `ICloudSyncManager`, `WebDAVManager`, `TTSCoordinator`,
  `NowPlayingHub` and `ReadingStatsStore` are all main-actor isolated, so a synchronous read
  from background code does not compile. Background readers use the stores' nonisolated,
  lock-guarded snapshots: `BookSourceStore.source(id:)` (it waits for the launch read),
  `ReplaceRuleStore.rules(for:)` and `GlobalSettingsSnapshot.current`. Otherwise pass a Sendable
  value taken on main. Never reach store state through `nonisolated(unsafe)`,
  `@unchecked Sendable` or `assumeIsolated`.

- **Blocking primitives live only on GCD queues.** Semaphores, `group.wait`, `NSCondition`,
  `queue.sync` are fine on `SourceScriptThread`, `SourceScriptHost` queues and other dedicated
  queues, never on main and never on the Swift concurrency cooperative pool. The pool has one
  thread per core, so blocking it starves every `async` func. GCD adds threads when its own
  block, which is why a script waiting on the user runs there.

- **JS.** A book source's own scripts run on its `SourceScriptHost` (an actor on that source's
  serial queue) through `BookSourceSession.session(for:)`: `parse`/`withTurn` queue for the
  source's turn by task priority, and `fetch` takes no turn. `withBridge` is the blocking form
  for a caller on its own thread, never for Swift concurrency or main. Source JS outside a
  session (login menus, TTS scripts, RSS rules, the aggregate search pool) uses
  `SourceScriptThread.run`. `BookSource.parsedHeaders` never waits on the host. It returns
  the last resolved snapshot and starts a resolution, so a view may read it.

- **`MainActor.assumeIsolated`** asserts; it does not hop, and in Swift 6 it traps off main.
  Use it only in callbacks guaranteed to be on main. A lazy `static let` initializer runs on
  whichever thread first touches it, so it must not assume main. This is why
  `ChapterFetchManager` is an actor whose `shared` is built without the main actor.

- **Unchecked escape hatches.** `@unchecked Sendable` and `nonisolated(unsafe)` turn the
  compiler off for that declaration. A new one needs real synchronization and a comment saying
  what synchronizes it and when it can be removed. Locks are `OSAllocatedUnfairLock`
  (`Mutex`/`Atomic` need iOS 18).

- **Delegate witnesses.** A "nearly matches optional requirement" warning on a delegate method
  means the method is never called. Match the SDK signature (its handlers are
  `@MainActor @Sendable`) rather than ignoring the warning. The migration found nine such
  WebKit delegate methods.

- **One instance per service.** Inject from `AppDependencies`. A `.shared` twin of an injected
  service duplicates in-flight dedup and cancellation state.

- **Tasks**: prefer `.task(id:)` in views. Keep a handle for any `Task` that outlives a call
  and cancel it. Don't capture `self` in `Task.detached`. Check `Task.isCancelled` in loops
  over books/chapters.

- **No settling delays.** Await the real signal (callback, `onDismiss`, notification,
  async value). Allowed timers: debounce, timeout, external polling — commented.

## Open isolation settings for the app target (user decision; never bundle with other changes)

| Setting | What changes |
|---|---|
| `NonisolatedNonsendingByDefault` (part of approachable concurrency) | nonisolated `async` funcs without `@concurrent` run on the caller's actor, so work awaited from main moves onto main |
| `InferIsolatedConformances` (part of approachable concurrency) | conformances of global-actor types become isolated to that actor unless marked `nonisolated` |
| Default MainActor isolation | unannotated declarations become `@MainActor`: everything unannotated runs on main |

If ever considered: first make sure every CPU- or I/O-heavy nonisolated async func is
`@concurrent`. Xcode offers a `MIGRATE` value for
`SWIFT_UPCOMING_FEATURE_NONISOLATED_NONSENDING_BY_DEFAULT`, so read what it reports before
switching. Default MainActor isolation fits only a UI module, after Core is split into packages
(like `YueduCoreText`). Parsers, JS bridges, CoreText and the paginator must stay nonisolated.
After any change, re-run the probe and a `sample`/Time Profiler of launch to confirm nothing
moved onto main.

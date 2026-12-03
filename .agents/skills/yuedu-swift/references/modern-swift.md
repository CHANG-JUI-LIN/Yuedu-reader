# Modern Swift in Yuedu

Language guidance beyond SKILL.md's rules: fixing Swift 6 errors, actors and structured
concurrency, data modeling, errors, generics, and tests. It is filtered from a generic
modern-Swift guide down to what this codebase uses. SwiftUI practice is Apple's
`swiftui-specialist` skill. Where the generic advice disagreed with the repo, the repo's rule
is what is written here. Floor: Swift 6 language mode, iOS 17. Check `@available` in the
SDK's `.swiftinterface` before using a newer API: `Mutex`/`Atomic` need iOS 18, and
`InlineArray`, `Observations` and `NotificationCenter` message types need iOS 26.

## Fixing a Swift 6 data-race error

Work down the list and stop at the first that fits.

1. **Don't share it.** Give each concurrent job its own instance or a local copy.
2. **Make it a `Sendable` value** (struct/enum of Sendable fields), so sharing is copying.
3. **Isolate it** to the main actor (stores, UI state) or to an actor.
4. **Lock it** with an `OSAllocatedUnfairLock` held in a `let` (`Mutex` needs iOS 18). Only
   then mark the wrapper `@unchecked Sendable`.

- `@unchecked Sendable` and `nonisolated(unsafe)` are promises the compiler can't check, not
  warning silencers. Each new one gets a comment naming what synchronizes it and when it can go.
- Globals and statics, in order of preference: `let`, then `@MainActor`, then a lock, then
  `nonisolated(unsafe)`. Globals and `static let` initialize lazily and atomically, on
  whichever thread touches them first.
- A non-`Sendable` value can still be *sent* (`sending`) if the sender stops using it. Finish
  every mutation before the hand-off; touching it afterwards is the error.
- Mark a function type `@Sendable` only if it really crosses isolation domains.
- Before adding `@preconcurrency import`, check whether the SDK has been updated. The warnings
  it hides come back, correctly, once the module migrates.
- Delegate protocols you own are `@MainActor`; for SDK delegates see SKILL rule 23.

## Async functions and actors

- **In the app target `async` does not keep you on the caller's actor.** Generic Swift 6.2
  guidance ("async runs where it was called from") assumes `NonisolatedNonsendingByDefault`,
  which only the test targets enable. Here a nonisolated `async` func runs on the global
  executor. Write `@concurrent` on heavy ones to say so. `nonisolated(nonsending)` is the
  explicit way to stay on the caller's actor.
- Don't spawn a task or make a function `async` for trivial work: both cost more than they
  save. Work that scales with user data still leaves main by SKILL rule 1, without waiting
  for a hang report.
- Put work that must happen in order in one task. Independent operations get separate tasks.
- **`await` breaks atomicity.** State can change while suspended, and you may resume on another
  thread. Re-check assumptions after every `await`. Never hold a lock across one, and never
  rely on thread-local state across one.
- **Actor reentrancy.** Mutate actor state in synchronous methods, which run uninterrupted.
  Keep async methods thin and consistent at every `await`. The check → `await` → write
  sequence races: dedupe in-flight work and re-check after the `await`. See the `tasks` map in
  `ChapterFetchManager.fetchChapter`, which checks `tasks[taskKey] == existing` before removing.
- **Actors are not FIFO**; higher priority runs first. If order matters, queue explicitly.
  `BookSourceSession`'s turn gate orders parses; `SourceScriptHost` only runs what reaches it.
- **Main-actor hops cost a context switch.** Push the loop into the main-actor method (pass an
  array) instead of calling `await MainActor.run` per item.

## Structured concurrency

- `async let` for a fixed number of children. `withTaskGroup` / `withThrowingTaskGroup` for a
  dynamic number, and `withDiscardingTaskGroup` when children return nothing.
- **Bound the fan-out.** Never start one child per source, book or chapter over an unbounded
  list. Start N, then add one as each finishes.
- Use `Task {}` only when the lifetime doesn't fit a scope: a tap or a delegate callback
  (in views, prefer `.task`). It inherits isolation and priority, and you own its cancellation.
  `Task.detached` inherits nothing (isolation, priority, task-locals); use it almost never.
- **Cancellation is cooperative.** Call `try Task.checkCancellation()` before each expensive
  step and inside synchronous loops. For suspended work, use `withTaskCancellationHandler`.
  Its handler runs immediately and concurrently with the body, so whatever it touches needs a lock.
- `@TaskLocal` carries context such as a trace id down the task tree. Give it an optional default.
- **Continuations resume exactly once on every path.** Never resuming hangs the caller
  forever; resuming twice crashes. For delegate-style callbacks, store the continuation and
  nil it when you resume.
- `AsyncStream`: build the source inside the closure, `yield` from the handler, and clean up
  in `onTermination`.

## Concurrency in SwiftUI

- SwiftUI may run some of your code off main. That code is a `@Sendable` closure parameter
  (`visualEffect`, `onGeometryChange`'s `of:` transform) or a requirement of a `Sendable`
  protocol (`Shape.path(in:)` is `nonisolated`; `Layout`). Copy the value you need into the
  capture list (`{ [pulse] effect, proxy in … }`) rather than capturing `self`.
- Action callbacks are synchronous on purpose. Make the state change and `withAnimation` in
  the callback, and start a `Task` only for the slow work that follows.

## Modeling data

- Use `struct`/`enum` by default. Use `class` for identity, shared mutable state, or a
  resource's lifetime (stores, sessions, engines). Use `let` unless you mutate.
- A struct with a mutable class property is neither a value nor a reference: copies share its
  mutations. Keep the class immutable, or make it private behind copy-on-write
  (`isKnownUniquelyReferenced`).
- Replace flags and optionals that must change together with one `enum State`. Invalid
  combinations become unrepresentable, and the change becomes one assignment.

## Errors

- Throw recoverable errors; stop programmer errors with `precondition`/`fatalError` and a
  message. Force-unwrap only where the invariant is stated.
- Error enums carry context in associated values. Use `guard` for the failure path.
- Use typed throws (`throws(E)`) for internal functions whose callers switch over a closed set,
  and untyped `throws` where the set may grow.

## Protocols and generics

- Start with concrete types; extract a protocol when the same code repeats across types. If
  every conformer would implement it identically, write a constrained extension instead.
- A method that exists only in a protocol extension is statically dispatched. A conformer's
  version shadows it, and code holding `any P` calls the extension's. Make it a requirement
  if types must customize it.
- Use `some P` by default and `any P` for heterogeneous storage. A method that takes an
  associated type can't be called on `any P`; pass the value to a `some P` function to open it.
- `[Model]` beats `[any Model]` in hot paths. Prefer composition over inheritance; a forced
  downcast usually means a lost type relationship.

## Performance (after a measurement)

- Fix the algorithm first. `remove(at:)` in a loop is O(n²); `removeAll(where:)` is O(n).
  Chained `map`/`filter` allocate an array per stage, so in per-element hot loops size the
  output once.
- Mark classes not meant for subclassing `final`. A big struct with several reference fields
  pays one retain per field on every copy.
- Time Profiler signatures:
  - `platform_memmove`: accidental copies.
  - Many transient allocations: intermediate arrays.
  - `swift_beginAccess`: exclusivity checks.
  - `swift_retain`/`swift_release`: ARC traffic.

## ARC

- An object's lifetime ends at its last use, not at the closing brace. Don't depend on
  `deinit` timing; keep its side effects local and use `defer` at the call site.
- Use `weak`/`unowned` only to break cycles. Better still, restructure so there is no cycle.

## Tests

- New tests use Swift Testing (`@Test`, `#expect`, `try #require`). Use XCTest only for UI
  automation, `XCTMetric`, or Objective-C exceptions.
- Suites are structs with `init` setup. Use `@Test(arguments:)` instead of loops (`zip` for
  pairs). Use `.disabled("reason")`, `.enabled(if:)`, `.bug` and `.tags`; use `withKnownIssue`
  for an external failure, and never comment a test out. Use `confirmation` for callbacks that
  fire N times.
- Repo wins: suites share state and run serially (`-parallel-testing-enabled NO`, `.serialized`
  throughout). Keep `.serialized` where a suite touches shared stores, and don't refactor for
  parallelism as a side effect.

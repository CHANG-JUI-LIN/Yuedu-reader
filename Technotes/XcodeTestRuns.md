# Running Xcode tests on this machine

Why the test rules in `AGENTS.md` (Build and test) are what they are: the symptoms, the evidence and the fixes.
`scripts/xctest.sh` and `scripts/sim.sh` implement most of this; read this note when a run behaves strangely
or before changing either script.

## xcodebuild test, the simulator and DerivedData

- **`xcodebuild test` hangs after the tests have already passed. Use `scripts/xctest.sh`.**
  It regularly prints its verdict and then sits at 0% CPU, with no `swift-frontend` alive and
  no further output, for five to fifteen minutes without exiting. Measured 2026-09-13: tests
  finished at 02:44:31, the log's last write was 02:45:11, the process was still alive and
  idle at 02:53. It reads exactly like a stuck compile and it is not one.
  `scripts/xctest.sh` runs the tests, watches the log, and kills `xcodebuild` the moment a
  verdict appears — the same run that cost 8+ minutes finishes in 1m26s. **The verdict is the
  result; the wrap-up is not.** Before concluding that a run hung, always
  grep the log for xcodebuild's verdict (`** TEST SUCCEEDED **` / `** TEST FAILED **` / `** BUILD FAILED **`)
  first. Not `Test Suite 'All tests' passed`: XCTest prints it while Swift Testing is still running
  (see the comment above `VERDICT` in `scripts/xctest.sh`).
- **`xctest.sh` erases the simulator it tested on** once the run ends (maintainer, 2026-11-09:
  test caches had grown one device to 41 GB), unless another `xcodebuild` is still using that
  device. Every run starts from a clean install; anything a manual check needs inside the app
  (a theme pack, Pro) is set up again after the run.
- **Two runs at once need two simulators, and still share the build database.** A session that
  finds the default simulator in use creates its own (`xcrun simctl create`, same runtime,
  another name) and passes `YUEDU_DEST=id=<UDID>`. The database under
  `Build/Intermediates.noindex/XCBuildData/build.db` is locked only while a run is building:
  a second run in the same checkout that starts then stops with `unable to attach DB …
  database is locked` (seen 2026-10-29). Start it once the first run's log shows
  `Test Suite … started`. A worktree session building through its own workspace has its own
  DerivedData and does not hold this lock (2026-11-03).
- **Always pass `-parallel-testing-enabled NO`** (`xctest.sh` does). This is a *separate*
  problem from the hang above, and it does not fix it — verified: a hung run with the flag set
  had left zero clones behind. What the flag prevents is Xcode cloning the destination
  simulator into `~/Library/Developer/XCTestDevices` for every run. The flag is also simply
  correct here: these tests share state and must not run in parallel.
  Killed or interrupted runs leave their clones behind and nothing ever reclaims them;
  `xcrun simctl --set ~/Library/Developer/XCTestDevices delete all` clears them. Note that
  `du` and disk-analyzer tools wildly overstate their size (28 clones reported as 903 GB on a
  460 GB disk) — they are APFS copy-on-write clones sharing blocks with the original, so
  deleting them frees almost nothing. Clean them up for CoreSimulator's health, not for space.
- **Tests can compile against an old copy of the app.** `@testable import yuedu_app` reads
  `BUILT_PRODUCTS_DIR/yuedu_app.swiftmodule`, a copy of the module the app emits under
  Intermediates, and Xcode can skip refreshing that copy — seen with Xcode open on the project,
  sharing this DerivedData: the tests reported "no member" for code written an hour after the
  copy. `xctest.sh` removes the copy whenever its bytes differ from the emitted module. When an
  `xcodebuild test` run you started by hand says a type or member you just wrote does not
  exist, check that copy's timestamp before touching the code.

All of these were learned the hard way. The first three recur every time the simulator lineup or the installed Xcodes change — `sim.sh doctor` checks for all three at once.

- **`xcode-select` and the runtimes drift apart, and only the command line notices.** With a release Xcode and an Xcode-beta both installed, development happens in the beta (its GUI uses its own toolchain) while `xcode-select` still points at the release. `xcodebuild` then has an older SDK than every installed runtime and reports **no eligible simulator destination at all** — listing only ineligible *physical device* entries, with an error naming an OS version that is not the real problem. Nothing is missing and nothing needs downloading; the toolchain is just wrong. `sim.sh` picks the right one and announces it; `export DEVELOPER_DIR="$(bash scripts/sim.sh xcode)"` fixes it per-command without a password, and `sudo xcode-select -s …` fixes it permanently.
- **Never match a destination by name.** `-destination 'platform=iOS Simulator,name=…'` picks silently among matches, and there is no way to make it prefer the one you meant — renaming the device does *not* change the choice. Deleting a runtime leaves its devices behind as "unavailable" **under the same name as the live one**, so a stale iPhone 17 Pro Max can shadow the current iPhone 17 Pro Max indefinitely. Always resolve to `-destination "id=<UDID>"` via `sim.sh dest`.
- **A runtime newer than the active SDK boots but cannot be built to.** `simctl` reports it `isAvailable`, it launches fine, and only `xcodebuild` disagrees. `sim.sh` filters these out; `sim.sh doctor` lists them under "Bootable but NOT buildable". Reach for `xcodebuild -downloadPlatform iOS` only after confirming no installed Xcode already covers them.
- **Clear orphans after deleting a runtime.** `sim.sh doctor` reports devices stranded by a removed runtime and duplicate names across runtimes. `xcrun simctl delete unavailable` removes them (destructive — it also erases those devices' app data, so read the list first).
- **`RequestDenied` is CoreSimulator state, not configuration.** `xcodebuild test` can die in a retry loop on `FBSOpenApplicationServiceErrorDomain Code=1 RequestDenied` while launching the UI-test runner, before a single unit test executes — and then pass afterwards with no config change at all. `xcrun simctl shutdown all` (plus deleting stale `Clone N of …` devices) clears it. While diagnosing, ignore `IDELaunchParametersSnapshot: no debugger version`; it appears in passing runs too. `RequestDenied` is the only meaningful signal.

Do **not** pass `-derivedDataPath` to work around any of this — it abandons the incremental cache and rebuilds from scratch every run. `xcodebuild -showBuildSettings … | grep BUILT_PRODUCTS_DIR` resolves where the app actually landed.

@AGENTS.md

## Claude only

- Skills: UI work loads `yuedu-ios-design`; Swift code loads `yuedu-swift`; building, running, screenshots, tests and verifying a change in the running app use `run-yuedu-reader`; Legado source-pack work uses `legado-compat`; feedback and crashes use `triage`; App Store, paywall, onboarding and release-note copy uses `yuedu-growth`.
- Simulator work runs one session at a time: tests share state and `scripts/xctest.sh` erases the simulator after each run. Codex workers never run simulator tests; Claude runs them after reading the worker's diff.

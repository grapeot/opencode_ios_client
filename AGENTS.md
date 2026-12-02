# opencode_ios_client local notes

## Folder structure

- `OpenCodeClient/` — the only shipped app tree (Xcode project lives here).
- `docs/` — main living docs (PRD / RFC / WORKING / tests / design / API / lessons) plus `docs/features/` (per-feature docs) and `docs/archive/` (one-off work records, frozen). Not runtime code. Index: `docs/README.md`.
- `skills/` — agent-facing operational skills (client capabilities, simulator operation, Tier 4 UI test tasks and prompts).
- `scripts/` — small Python helpers; use `.venv/` locally (gitignored).
- `opencode-official/` — optional upstream OpenCode server checkout for integration work (gitignored, not required to build the app).

Do not add sibling app targets or duplicate client trees at repo root. Server-side patches belong in `opencode-official/` or upstream, not in this repo.

## Build/test

- **Default unit test path: `./scripts/test_unit.sh`** (practices adapted from `voiceflow_ios/docs/test.md`: simulator pinning, preflight probe, dedicated derived data). UI tests: **`./scripts/test_ui.sh`** (same machinery; launch/perf tests skipped by default, `OPENCODE_UI_TEST_INCLUDE_LAUNCH=1` to include, `OPENCODE_UI_TEST_ONLY` to narrow; steady state ~5.5 min full suite). Shared pinning/preflight lives in `scripts/lib_simulator.sh`. It pins one simulator for this repo (UDID persisted in `.occlient/simulator-udid`), runs a 15s bounded `simctl io screenshot` preflight so a wedged simulator fails fast instead of hanging xcodebuild for 10 minutes, uses a dedicated `-derivedDataPath` (`.occlient/DerivedData`) so other agents' xcodebuild on the default DerivedData cannot take the `build.db` lock, and does an incremental `build-for-testing` (seconds when warm) + `test-without-building`. Overrides: `OPENCODE_TEST_DESTINATION` (skip pinning; give each concurrent repo its own simulator), `OPENCODE_TEST_REBUILD=1`, `OPENCODE_TEST_ONLY='OpenCodeClientTests/MySuite'`, `OPENCODE_TEST_DERIVED_DATA`.
- Test hang triage (do NOT debug it as an app bug): symptom = `Restarting after unexpected exit...` followed by no output for ~10 minutes ending in `Failure collecting diagnostics from simulator: Timed out after 600.0 seconds`. Root cause = concurrent Xcode work driving the same simulator, or machine load above core count. Fixes in order: stop the concurrent xcodebuild; `xcrun simctl shutdown <UDID>` and rerun; point concurrent repos at different simulators; when the 600s diagnostic timeout appears, kill the run immediately.
- `xcodebuild build` and `xcodebuild test` must run **sequentially**, not in parallel, because this repo shares the same DerivedData/build database and concurrent runs commonly fail with `build.db: database is locked`.
- If you need both validations, run build first, wait for it to finish, then run tests.
- Tests that build `AppState` must pass an isolated `userDefaults:` suite (`UserDefaults(suiteName: "...\(UUID().uuidString)")!`). `MessageStore` (stepTimings) and `SessionStatsStore` persist to UserDefaults, so the default `.standard` leaks state across suites and between runs.
- If `xcodebuild` reports "Unable to find a device matching the provided destination specifier" for a name-based destination (e.g. `name:iPhone 16`), the name match is flaky (missing runtime, simulator mid-boot). Resolve the simulator UUID from the error's own "Available destinations" list or `xcrun simctl list devices`, and rerun with `-destination 'platform=iOS Simulator,id=<UUID>'`.
- Boot the simulator **before** `xcodebuild test`: check `xcrun simctl list devices booted` first; if nothing suitable is running, `xcrun simctl boot <UUID>` and let it finish booting before launching the test run. A cold-booted destination inside a test run costs minutes and is the most common cause of the flaky name-matching above.
- Keep chat input UI tests anchored on stable accessibility identifiers rather than `TextField`-specific queries, because the composer implementation may use UIKit bridges.
- In `opencode-official`, the working upstream for "latest code" is `origin/v1` (the OpenCode 1.x maintenance line), not `master`. Since 2026-11 upstream `dev` is OpenCode 2 with a V2-only HTTP API; moving to it is a protocol migration, not a sync. The sync procedure lives in `opencode-official/docs/private-dev-workflow.md`.
- In this workspace, when the user says "用最新的 code 编译", the default meaning is: fetch `origin/v1`, rebase the current local integration branch on top of it while preserving local commits, then build/test/deploy from that rebased state.
- Here, "local commits" means commits that already exist on the current branch but are not yet integrated onto the latest `origin/v1`; it does not include uncommitted working tree changes.
- Only skip the rebase step if the user explicitly says to build pure upstream code without local commits.
- If the rebase fails or hits conflicts, stop there and ask before continuing to build/test/deploy.
- Success criterion for this workflow: after the rebuild, launching OpenCode from `knowledge_working` must use the freshly built binary from this rebased state, not an older binary left on disk.
- When the user is actively using an existing OpenCode server, do not kill or restart the live process, especially anything bound to port `4096`.
- In that situation, skip destructive runtime validation against the live server; if runtime verification is still needed, use a separate temporary port/process and never touch the user's active `4096` process.

## App Store Connect

- For iOS release archives and App Store Connect uploads, follow [the iOS release runbook](skills/release_ios.md). Routine store archives exclude the experimental Watch companion.

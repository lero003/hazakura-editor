# Source Release Checklist

Status: Operational release-prep checklist
Scope: Source-only release readiness
Authority: High
Last reviewed: 2026-06-12 (launchable local smoke build)

Hazakura Editor 5の配布版はSwift製です。[GitHub直接配布の手順と機能範囲](next-native-direct-release.md)を参照してください。以下のチェックリストは第一世代の配布用です。

This checklist is for a source-only developer preview release of `Hazakura Editor` / `hazakura-note`.

Source-only means publishing the repository state, tag, source archive, release notes, and build instructions. It does not mean distributing a signed or notarized macOS app.

## v0.13+ macOS Build Lane Split

Since `v0.13.0` (2026-06-06), the local macOS build commands map to three distinct lanes. This checklist must keep the lanes separate; do not let a source / local-app tag slip evidence from the warning-expected DMG preview lane into its gate list, and vice versa.

- **Local smoke / App Store preview shape**: `npm run build` (alias for `npm run build:app-store-preview`) produces a launchable, helper-enabled `Hazakura Editor.app` with bundle identifier `dev.hazakura.editor`. It deliberately skips App Store sandbox entitlements so development smoke can launch locally.
- **Developer / GitHub lane**: `npm run build:developer-preview` (or `npm run build:macos-lanes` for both bundles) produces `Hazakura Editor Dev.app` with bundle identifier `lab.hazakura.note.dev` and a small `DEV` badge. Agent Workbench stays enabled in this lane.
- **Warning-expected DMG preview lane**: `npm run build:dmg-preview` packages the Developer / GitHub lane bundle as `hazakura-editor-dev_...-warning-expected.dmg`. See `docs/dmg-preview-checklist.md`. The release DMG script requires Developer ID Application signing, but the artifact is still not notarized.
- **App Store submit lane**: `npm run build:app-store-submit` uses the helper-enabled App Store config with sandbox entitlements and the local provisioning profile for TestFlight / App Store Connect packaging.

For a v0.12+ source / local-app tag, the local gate evidence is taken from the **launchable local smoke bundle** (`npm run build`) by default. Add the **Developer / GitHub lane** to the same run with `npm run build:macos-lanes` when the tag also needs to prove the Developer bundle path (see the v0.13.0 source / local-app release notes for an example). Do not add `npm run build:dmg-preview` to a source / local-app tag gate unless the lane is explicitly being published.

The latest published downloadable DMG preview is `v0.20.0`. v0.12.0, v0.13.0, and v0.14.0 are source / local-app tags and intentionally do not attach a DMG asset.

## Release Boundary

In scope:

- Source tag readiness
- README build-from-source clarity
- Version alignment across `package.json`, `src-tauri/tauri.conf.json`, and `src-tauri/Cargo.toml`
- Local quality gates
- Manual smoke evidence for core editor safety
- Known limits and preview wording
- Release notes for a developer-preview source release

Out of scope:

- Apple Developer ID signing
- Notarization
- Installer packaging
- Auto-update
- Git integration inside the app
- LSP, terminal, plugin, or AI features
- Binary asset publication. v0.12+ source / local-app tags do not publish a binary asset; the warning-expected DMG preview lane is a separate release (`docs/dmg-preview-checklist.md`) and stays out of this checklist until a later release goal explicitly approves binary publication again.

If a DMG preview becomes the release goal, switch to `docs/dmg-preview-checklist.md` and treat it as a separate release lane instead of stretching this source-only checklist.

## Required Local Gates

Run from the repository root:

```bash
npm ci
npm run build:vite
cargo fmt --manifest-path src-tauri/Cargo.toml -- --check
cargo test --manifest-path src-tauri/Cargo.toml
npm run build
git diff --check
```

`npm run build` here means the **launchable helper-enabled local smoke lane** (`npm run build:app-store-preview`, producing `Hazakura Editor.app` with bundle identifier `dev.hazakura.editor`). Add `npm run smoke:macos-sandbox-preview` or the signed `npm run build:app-store-submit` lane when the release goal needs App Store sandbox entitlement evidence. Add `npm run build:macos-lanes` (or `npm run build:developer-preview`) when the source / local-app tag also needs to prove the Developer / GitHub lane (`Hazakura Editor Dev.app`, `lab.hazakura.note.dev`). Do not add `npm run build:dmg-preview`; that lane is governed by `docs/dmg-preview-checklist.md`.

**Hazakura Local Assist helper verification**:

```bash
npm run build:apple-assist-helper:live
```

This builds the Swift helper in live mode and runs the JSON-over-stdio smoke test (availability probe + candidate generation). Verify:
- Helper binaries are produced under `binaries/hazakura-local-assist-helper-<target-triple>`, including the `universal-apple-darwin` sidecar used by the App Store submit target.
- Smoke test returns `availability: { kind: "available" }` (or `unavailable`/`unsupported` with reason on unsupported hardware)
- Helper is bundled into the App Store and Developer / GitHub app bundles via `bundle.externalBin` (verify with `codesign -dv --verbose=2 <app>` and check `Contents/MacOS/hazakura-local-assist-helper` exists). Ordinary Developer / GitHub lane builds remain local-preview builds. The GitHub Release DMG script opts into Developer ID Application signing; App Store submission still uses the separate Apple Distribution identity and provisioning lane.
- The App Store submit app is post-signed by `scripts/sign-app-store-submit-app.mjs` so the helper carries `com.apple.security.inherit` and the app bundle is sealed again before packaging.
- Fixture mode smoke also passes: `npm run build:apple-assist-helper:fixture`

The Vite chunk-size warning is acceptable for the source preview if it is still listed in known limits.

## Required Dependency Checks

Run before tagging:

```bash
npm audit
cargo audit --file src-tauri/Cargo.lock
```

`npm audit` and `cargo audit` must have no untriaged critical or high-severity issues in release-sensitive dependencies. `cargo audit` warnings such as unmaintained or unsound transitive dependencies require an explicit release-note or status triage before tag approval.

If `cargo audit` is unavailable, stop the release gate instead of treating the check as passed. Install `cargo-audit` as an explicit local tool-prep step, then rerun the audit before tag approval.

Also run these as review-only freshness checks:

```bash
npm outdated
cargo update --manifest-path src-tauri/Cargo.toml --dry-run
```

Outdated dependencies do not automatically block the source preview. They require a release note or follow-up issue only when the update affects safety, build reproducibility, or the Markdown preview boundary.

Priority dependency surfaces:

- `@tauri-apps/api`
- `@tauri-apps/cli`
- `tauri`
- `tauri-build`
- `tauri-plugin-dialog`
- `dompurify`
- `marked`
- `vite`
- `codemirror`

Treat `dompurify` and `marked` as preview-boundary dependencies because Markdown rendering and sanitization depend on them.

## Required Manual Smoke Evidence

Use the latest built app from the current release HEAD and record concise evidence in `docs/current-status.md` before tagging:

- Launch with `open -n "src-tauri/target/release/bundle/macos/Hazakura Editor.app"`.
- Confirm native File menu and View menu are present.
- Confirm Save and Save As are disabled in the no-file state.
- Confirm dirty-tab close Cancel / Save / Discard behavior.
- Confirm dirty-tab close Save failure or conflict stops close and returns to the affected tab.
- Confirm app/window close Save All failure or conflict stops close and returns to the affected tab.
- Confirm Discard All, then restart, does not show a recoverable draft for intentionally discarded edits.
- Confirm Cmd+F opens the Find overlay and close / Escape clear highlights.
- Confirm Japanese IME composition Enter / Escape does not trigger search, close, save, open, or tab-close commands.
- Confirm Tab, Shift+Tab, and Shift+Arrow behave correctly in the built app editor.
- Confirm workspace image preview works in the built app.
- Confirm Markdown preview blocks external and local images while allowing embedded `data:image` references.
- Confirm New File creates a file and refuses to overwrite an existing file.
- Confirm Open -> Edit -> Save writes expected text.
- Confirm CRLF and final-newline preservation survive save.
- Confirm external-change conflict stops overwrite.
- Confirm non-conflict save failure keeps local edits and offers recovery.
- Confirm lazy workspace tree opens a large throwaway workspace, loads expanded directories on demand, hides excluded directories, and shows partial listing when a folder exceeds the cap.
- Confirm theme switching keeps editor cursor/selection and undo/redo session state.

2026-05-27 built-app evidence:

- Confirmed with `/tmp/hazakura-note-release-smoke-20260527202313`: New File create, existing-file non-overwrite, Open -> Edit -> Save, CRLF preservation, final-newline preservation, external-change conflict, non-conflict save failure recovery, dirty-tab close cancellation, app/window close cancellation, active-file search, lazy workspace tree, theme switching, restart theme persistence, and Markdown preview sanitize.
- Japanese IME composition was confirmed by human manual smoke in the built app; editor and Find-field composition confirmation did not trigger editor shortcuts while composing.
- Follow-up Text Editor Usability Pack smoke used `/tmp/hazakura-note-usability-smoke.VHMxWZ` and confirmed metadata display, preview toggle, safe image preview policy, LF conversion save, and Save As to `.log`.

## Version And Release Notes

Before tagging:

- Confirm `package.json`, `src-tauri/tauri.conf.json`, and `src-tauri/Cargo.toml` carry the intended version for the release candidate. Do not rely on an older checklist snapshot for the version value.
- For v0.7 release prep, keep package/version bumps out of ordinary quality slices until the release lane is explicitly approved.
- Add or update the version-specific file under `docs/releases/` for the intended source preview.
- State clearly that users build from source with `npm ci` and `npm run build`. `npm run build` resolves to the launchable helper-enabled local smoke lane (`Hazakura Editor.app`); App Store sandbox entitlements belong to `npm run smoke:macos-sandbox-preview` or the signed submit lane. Users who need the Developer / GitHub lane should run `npm run build:macos-lanes` or `npm run build:developer-preview` instead. This is present in `README.md`.
- State clearly that the default built local app is ad-hoc signed only and is not Developer ID signed or notarized. GitHub Release DMG previews may be Developer ID signed, but remain not notarized until the notarization lane is completed. This is present in `README.md` Known Limits.
- Keep known limits visible in `README.md` and `docs/current-status.md`.

## P1 Release Hardening Follow-ups

These are useful before or soon after the source preview, but they are not required to tag if the P0 gates above pass and the user explicitly approves release publication:

- Add minimal GitHub Actions for `npm ci`, `npm run build:vite`, `cargo fmt --manifest-path src-tauri/Cargo.toml -- --check`, and `cargo test --manifest-path src-tauri/Cargo.toml`.
- Decide separately whether CI should run full `npm run build` on macOS.
- Add Dependabot for npm, cargo, and GitHub Actions without auto-merge.
- Review Tauri, DOMPurify, marked, Vite, and CodeMirror dependency updates manually before merging.

## P2 Future Stabilization Follow-ups

These are useful after the source preview boundary is no longer moving:

- Add a small UI/E2E test set for dirty close cancellation, save conflict overwrite protection, Find highlight cleanup, stale draft suppression, and external-change focus recheck.

## Stop Conditions

Do not tag a source release if:

- Any required local gate fails.
- The app cannot build locally.
- `npm audit` or `cargo audit` reports an untriaged high or critical issue in a release-sensitive dependency.
- Current docs imply signed/notarized app distribution.
- Source build instructions are missing or misleading.
- Latest-HEAD built-app smoke evidence for the required release paths is absent.
- The working tree contains unrelated uncommitted changes.

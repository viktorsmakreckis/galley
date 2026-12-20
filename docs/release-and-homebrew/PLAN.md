# Release Please v1.0.0 and Homebrew distribution plan

This plan turns [SPEC.md](SPEC.md) into five small, verifiable pull requests plus two explicit operator gates for `viktorsmakreckis/galley` (branch `main`) and `viktorsmakreckis/homebrew-tap` (branch `main`). Each pull request delivers one change with explicit dependencies, allowed file paths, an observable result, and three verification gates (unit, live, and performance).

Do not execute code pull requests from this plan until the operator approves execution.

## What changes

- `viktorsmakreckis/galley` gains deterministic release packaging scripts, a bundled `galley` CLI wrapper inside `Galley.app`, public repository documents (`LICENSE` and `README.md`), Release Please configuration targeting `v1.0.0` from the completed [v1 specification](../v1/SPEC.md), and a chained GitHub Actions release workflow that signs, notarizes, staples, zips, uploads, and updates the Homebrew tap only when a release is created.
- `viktorsmakreckis/homebrew-tap` launches as a public tap repository hosting `Casks/galley.rb` and a Cask lint workflow, with no broken placeholder Cask before `v1.0.0`.
- End-to-end verification proves real `brew install --cask viktorsmakreckis/tap/galley`, `spctl --assess`, `xcrun stapler validate`, **About Galley** version `1.0.0`, and `galley` CLI behavior on Apple Silicon.

## Measured trunk baselines

All baselines below were measured on commit `cf5057e` on macOS 27.2.1 (Apple M5, Swift 6.4, Homebrew 7.0.21).

- `./scripts/build-app.sh release` wall time: `28.64 s` (`26.66 s` Swift release compilation).
- `codesign --force --options runtime --sign -` on a throwaway copy of `Galley.app`: passed `codesign --verify --strict` with `flags=0x10002(adhoc,runtime)`.
- Hardened Runtime cold smoke launch (`GalleyApp --smoke-exit --print-launch-ms`): `182.582 ms`.
- `ditto -c -k --sequesterRsrc --keepParent` zip size of `Galley.app`: `2,635,857 bytes` (`2.5 MiB`).
- `plutil -lint -` on [Resources/Info.plist](../../Resources/Info.plist) with an inline `<!-- x-release-please-version -->` comment on `CFBundleShortVersionString`: `OK`.
- `gh api repos/viktorsmakreckis/galley/actions/permissions/workflow`: `default_workflow_permissions` is `read` and `can_approve_pull_request_reviews` is `false`.
- [scripts/build-app.sh](../../scripts/build-app.sh) currently writes `swift build` progress to stdout ahead of `$APP_BUNDLE`, breaking stdout capture.
- [ci.yml](../../.github/workflows/ci.yml) on `macos-15` has not run on `main` since commit `cb0d3fe` disabled automatic triggers after PR #11.

## Landing order and scope summary

| Unit | Repository | Title | Depends on | Branch base | Review gate | Allowed paths |
| --- | --- | --- | --- | --- | --- | --- |
| `PR-1` | `galley` | Packaging scripts, `galley` CLI wrapper, and `build-app.sh` cleanup | None | `main` | Yes | `Resources/galley`, `scripts/build-app.sh`, `scripts/package-release.sh`, `scripts/render-cask.sh`, `scripts/test-packaging.sh` |
| `PR-2` | `galley` | Public repository readiness (`LICENSE` and `README.md`) | None | `main` | Yes | `LICENSE`, `README.md` |
| `Gate H1` | GitHub | Flip `galley` public, enable Actions PR creation, verify `macos-15` CI, create `homebrew-tap` | `PR-2` | Operator action | Operator | GitHub repository settings |
| `Gate H2` | GitHub | Configure Apple Developer ID, App Store Connect notary, and tap secrets | `Gate H1` | Operator action | Operator | GitHub Actions secrets on `galley` |
| `PR-3` | `homebrew-tap` | Tap bootstrap (`README.md`, `Casks/.gitkeep`, and `lint.yml`) | `PR-1`, `Gate H1` | `main` | No | `README.md`, `Casks/.gitkeep`, `.github/workflows/lint.yml` |
| `PR-4` | `galley` | Release Please config, `Info.plist` version marker, and chained release workflow | `PR-1`, `PR-2`, `PR-3`, `Gate H1`, `Gate H2` | `main` | Yes | `Resources/Info.plist`, `release-please-config.json`, `.release-please-manifest.json`, `.github/workflows/release-please.yml` |
| `PR-5` | `galley` | Bot-opened `chore(main): release 1.0.0` | `PR-4` | Release Please branch | Yes | `.release-please-manifest.json`, `Resources/Info.plist`, `CHANGELOG.md` |

`PR-1` and `PR-2` touch disjoint files and can develop and merge in parallel from `main`.

## Dependency graph

```mermaid
flowchart TD
	Main["main"] --> PR1["PR-1: packaging scripts and galley CLI"]
	Main --> PR2["PR-2: LICENSE and README"]
	PR2 --> H1["Gate H1: public repo, PR perms, macos-15 CI, create tap"]
	H1 --> H2["Gate H2: Apple signing, notary, and tap secrets"]
	PR1 --> PR3["PR-3 (homebrew-tap): README and Cask lint workflow"]
	H1 --> PR3
	PR1 --> PR4["PR-4: Release Please config and chained release workflow"]
	PR3 --> PR4
	H2 --> PR4
	PR4 --> PR5["PR-5 (bot): chore(main): release 1.0.0"]
	PR5 --> Verify["Post-merge live brew install and Gatekeeper oracle"]
```

---

## PR-1: packaging scripts, `galley` CLI wrapper, and `build-app.sh` cleanup

Review-gated because this PR adds the user-facing `galley` command line interface.

### Dependencies

- [ ] Branches directly from `main` with no prerequisite PRs.

### Files edited or created

- [ ] Create `Resources/galley`.
- [ ] Edit [scripts/build-app.sh](../../scripts/build-app.sh).
- [ ] Create `scripts/package-release.sh`.
- [ ] Create `scripts/render-cask.sh`.
- [ ] Create `scripts/test-packaging.sh`.

### Change built

- [ ] Implement `Resources/galley` as an executable POSIX shell wrapper that resolves its own symlink from `Contents/SharedSupport/galley` to the owning `Galley.app` bundle. Support `--version` and `-v` (reading `CFBundleShortVersionString` from `Contents/Info.plist` via `/usr/libexec/PlistBuddy`), `--help` and `-h`, zero arguments (`exec open -a "$APP_BUNDLE"`), and a single file or directory path (resolve to an absolute path, exit `1` on stderr if missing, otherwise run `exec open -a "$APP_BUNDLE" "$ABS_PATH"` to route into `application(_:open:)` in [AppMain.swift](../../Sources/GalleyApp/AppMain.swift)).
- [ ] Update [scripts/build-app.sh](../../scripts/build-app.sh) to redirect `swift build` output to stderr so stdout emits only the bundle path, bundle `Resources/galley` into `Galley.app/Contents/SharedSupport/galley` with mode `0755`, accept optional `--sign-identity <id>` and `--hardened-runtime` flags, sign `Contents/MacOS/GalleyApp` and `Contents/SharedSupport/galley` before signing `Galley.app`, and preserve default ad-hoc signing for `./scripts/build-app.sh release`.
- [ ] Implement `scripts/package-release.sh` accepting `--version <semver>`, `--build-number <int>`, `--output-dir <dir>`, optional `--sign-identity <id>`, and optional `--notarize`. Stamp `CFBundleShortVersionString` and numeric `CFBundleVersion` via `/usr/libexec/PlistBuddy`, run `plutil -lint`, apply Hardened Runtime codesigning (with `--timestamp` for Developer ID or ad-hoc `--sign -` locally), verify with `codesign --verify --deep --strict --verbose=2`, run the `ditto` submission zip plus `xcrun notarytool submit --wait` plus `xcrun stapler staple Galley.app` plus `xcrun stapler validate Galley.app` plus `spctl --assess --type exec --verbose=4 Galley.app` sequence when `--notarize` is set, and write the final stapled `<output-dir>/Galley-<version>-arm64.zip` and `<output-dir>/Galley-<version>-arm64.zip.sha256`.
- [ ] Implement `scripts/render-cask.sh` accepting `--version <semver>` and `--sha256 <hex>` to render `Casks/galley.rb` deterministically with 2-space Ruby indentation matching [SPEC.md](SPEC.md) section 2.3.
- [ ] Implement `scripts/test-packaging.sh` verifying `galley` CLI flags, error exit codes, symlink discovery, `render-cask.sh` idempotency, and `ruby -c` syntax.

### Expected result

Running `./scripts/package-release.sh --version 0.1.0 --build-number 1 --output-dir .build/dist` produces a Hardened Runtime `Galley.app` containing `Contents/SharedSupport/galley`, writes `.build/dist/Galley-0.1.0-arm64.zip` and `.sha256`, and `scripts/render-cask.sh` renders a lint-clean `Casks/galley.rb`.

### Verification

- [ ] **Unit.** Run `swift test`, `./scripts/test-packaging.sh`, and `brew style --cask` on a temp Cask rendered by `scripts/render-cask.sh`. Pass predicate: exit code `0`, zero style offenses, and identical SHA-256 across two consecutive `scripts/render-cask.sh` outputs.
- [ ] **Live.** Run `./scripts/package-release.sh --version 0.1.0 --build-number 1 --output-dir /tmp/galley-pr1-verify`, extract `Galley-0.1.0-arm64.zip` into a clean temp directory, verify `codesign --verify --deep --strict`, symlink `/tmp/galley-pr1-bin/galley` to the extracted `Contents/SharedSupport/galley`, verify `--version` prints `Galley 0.1.0`, verify a missing path exits `1`, verify opening `docs/v1/SPEC.md` and `.` both exit `0` and open Galley cleanly, and confirm `./scripts/build-app.sh release` prints only the `.app` path on stdout.
- [ ] **Perf.** Measure three metrics against trunk baselines:
	- Packaging wall time (`./scripts/package-release.sh --version 0.1.0 --build-number 1`). Baseline: `28.64 s` for `./scripts/build-app.sh release`. Fails above `45 s` on a clean local build or above `5 s` overhead beyond `build-app.sh`.
	- Zip size (`stat -f '%z'`). Baseline: `2,635,857 bytes` (`2.5 MiB`). Fails above `5,242,880 bytes` (`5 MiB`).
	- Hardened Runtime cold launch (`GalleyApp --smoke-exit --print-launch-ms`). Baseline: `182.582 ms`. Fails above `350 ms`.
- [ ] **Operator review.** Approve `galley` CLI behavior and flags before merge.

---

## PR-2: public repository readiness (`LICENSE` and `README.md`)

Review-gated because `LICENSE` and `README.md` are public user-facing documents.

### Dependencies

- [ ] Branches directly from `main`. Independent of `PR-1`.

### Files edited or created

- [ ] Create `LICENSE` (MIT by default unless the operator specifies another license before execution).
- [ ] Create `README.md`.

### Change built

- [ ] Add root `LICENSE` matching vendored MIT Tree-sitter licenses.
- [ ] Add root `README.md` stating what Galley does, macOS 14 Sonoma Apple Silicon requirements, Homebrew installation (`brew install --cask viktorsmakreckis/tap/galley`), `galley` CLI usage, core shortcuts from [docs/v1/SPEC.md](../v1/SPEC.md), local build command (`./scripts/build-app.sh release`), and links to [docs/v1/SPEC.md](../v1/SPEC.md) and `LICENSE`.
- [ ] Leave [ci.yml](../../.github/workflows/ci.yml) on `workflow_dispatch` while the repository remains private.

### Expected result

The repository has a root license, a concise README, and zero leaked machine paths or secrets before becoming public.

### Verification

- [ ] **Unit.** Confirm `git ls-files` contains zero `.DS_Store` or `.build/` entries, confirm `git grep "/Users/"` returns no matches outside synthetic test fixtures, and verify every relative Markdown link in `README.md` resolves to an existing tracked path.
- [ ] **Live.** Open `README.md` in a built `Galley.app` bundle (`./.build/release/Galley.app/Contents/MacOS/GalleyApp README.md`) and verify headings, code blocks, and links render cleanly.
- [ ] **Perf.** Measure added tracked size (`wc -c LICENSE README.md`). Baseline: `0 bytes`. Fails above `51,200 bytes` (`50 KB`).
- [ ] **Operator review.** Confirm license choice and `README.md` text before merge.

---

## Operator Gate H1: repository visibility, workflow permissions, and tap creation

Irreversible external GitHub actions performed by the operator after `PR-2` merges.

- [ ] Change `viktorsmakreckis/galley` visibility from Private to Public.
- [ ] Enable **Allow GitHub Actions to create and approve pull requests** in `viktorsmakreckis/galley` (`Settings` then `Actions` then `General` then `Workflow permissions`). Verify `gh api repos/viktorsmakreckis/galley/actions/permissions/workflow` reports `can_approve_pull_request_reviews: true`.
- [ ] Re-enable [ci.yml](../../.github/workflows/ci.yml) on GitHub and trigger one manual `workflow_dispatch` run on `main` to verify `macos-15` compiles and passes `build-and-test` on current `HEAD` before cutting `v1.0.0`.
- [ ] Create public repository `viktorsmakreckis/homebrew-tap` with default branch `main`.

## Operator Gate H2: Apple signing credentials and GitHub secrets

Configure these seven Actions repository secrets on `viktorsmakreckis/galley`:

- [ ] `APPLE_DEVELOPER_ID_CERT_P12_BASE64`
- [ ] `APPLE_DEVELOPER_ID_CERT_PASSWORD`
- [ ] `APPLE_SIGNING_IDENTITY`
- [ ] `APPLE_NOTARY_KEY_P8_BASE64`
- [ ] `APPLE_NOTARY_KEY_ID`
- [ ] `APPLE_NOTARY_ISSUER_ID`
- [ ] `HOMEBREW_TAP_TOKEN` (fine-grained PAT scoped strictly to `viktorsmakreckis/homebrew-tap` with `Contents: Read and write` permission only)

---

## PR-3 (`viktorsmakreckis/homebrew-tap`): tap bootstrap and Cask lint gate

### Dependencies

- [ ] `Gate H1` complete (`viktorsmakreckis/homebrew-tap` exists).
- [ ] `PR-1` merged (final Cask format from `scripts/render-cask.sh` locked).

### Files created in `viktorsmakreckis/homebrew-tap`

- [ ] Create `README.md`.
- [ ] Create `Casks/.gitkeep` so no broken placeholder Cask exists before `v1.0.0`.
- [ ] Create `.github/workflows/lint.yml` running `brew style --cask` and `brew audit --cask --strict` on `macos-15` when `Casks/*.rb` changes.

### Expected result

`brew tap viktorsmakreckis/tap` succeeds and the tap repository validates every future `Casks/galley.rb` commit automatically.

### Verification

- [ ] **Unit.** Render a temporary `Casks/galley.rb` inside a local checkout of `homebrew-tap` using `scripts/render-cask.sh --version 1.0.0 --sha256 <64-hex-chars>`, verify `ruby -c Casks/galley.rb` and `brew style --cask Casks/galley.rb` exit `0` with zero offenses, then discard the temp file before pushing.
- [ ] **Live.** Run `brew tap viktorsmakreckis/tap` and `brew untap viktorsmakreckis/tap` against the live GitHub repository and verify `.github/workflows/lint.yml` loads cleanly on GitHub Actions.
- [ ] **Perf.** Measure `.github/workflows/lint.yml` runtime on `macos-15` (measured on the first `Casks/galley.rb` push in `PR-5`). Baseline: none (new repository). Fails above `120 s`.

---

## PR-4 (`galley`): Release Please config and chained release workflow

Review-gated because this PR wires secret handling in GitHub Actions and merges with `Release-As: 1.0.0` to open the first release PR.

### Dependencies

- [ ] `PR-1`, `PR-2`, and `PR-3` merged.
- [ ] `Gate H1` complete (public repo, `can_approve_pull_request_reviews: true`, and `macos-15` `ci.yml` check passed on `main`).
- [ ] `Gate H2` complete (all seven secrets configured).

### Files edited or created

- [ ] Edit [Resources/Info.plist](../../Resources/Info.plist) to add `<!-- x-release-please-version -->` on the `CFBundleShortVersionString` `<string>0.1.0</string>` line.
- [ ] Create `release-please-config.json`.
- [ ] Create `.release-please-manifest.json` seeded with `{ ".": "0.1.0" }`.
- [ ] Create `.github/workflows/release-please.yml`.

### Change built

- [ ] Configure `release-please-config.json` with `"release-type": "simple"`, `"include-v-in-tag": true`, `"include-component-in-tag": false`, and `"extra-files": [{ "type": "generic", "path": "Resources/Info.plist" }]`.
- [ ] Seed `.release-please-manifest.json` at `0.1.0`.
- [ ] Implement `.github/workflows/release-please.yml` matching [SPEC.md](SPEC.md) section 2.2: `release-please` on `ubuntu-latest` chained to `build-and-publish` on `macos-15` gated on `needs.release-please.outputs.release_created == 'true'`, with ephemeral Keychain and `.p8` cleanup in `if: always()`, `gh release upload --clobber`, deterministic `scripts/render-cask.sh`, `ruby -c` plus `brew style --cask`, and diff-gated push to `viktorsmakreckis/homebrew-tap`.
- [ ] Merge `PR-4` with commit footer `Release-As: 1.0.0`.

### Expected result

Merging `PR-4` runs `release-please` on `ubuntu-latest`, skips `build-and-publish`, and opens `PR-5` titled `chore(main): release 1.0.0`.

### Verification

- [ ] **Unit.** Validate `release-please-config.json` and `.release-please-manifest.json` with `python3 -m json.tool`, run `plutil -lint Resources/Info.plist`, validate `.github/workflows/release-please.yml` YAML syntax, and confirm `swift test` and `./scripts/build-app.sh release` pass locally.
- [ ] **Live.** After merging `PR-4` with `Release-As: 1.0.0`, inspect the GitHub Actions run: confirm `release-please` succeeds on `ubuntu-latest`, `build-and-publish` is `skipped`, and Release Please opens `PR-5` targeting `1.0.0`.
- [ ] **Perf.** Measure `release-please` job wall time on the `PR-4` merge push to `main`. Baseline: `0 s`. Fails above `60 s` on `ubuntu-latest` or if `macos-15` executes on a non-release push.
- [ ] **Operator review.** Review `.github/workflows/release-please.yml` secret handling and confirm the `Release-As: 1.0.0` merge commit footer before merge.

---

## PR-5 (`galley`, bot-opened): `chore(main): release 1.0.0`

Review-gated because merging tags `v1.0.0`, publishes the public GitHub Release, notarizes the binary, and updates `viktorsmakreckis/homebrew-tap`.

### Dependencies

- [ ] `PR-4` merged with `Release-As: 1.0.0` and Release Please opened `PR-5`.

### Files edited by Release Please

- [ ] `.release-please-manifest.json` (`0.1.0` to `1.0.0`).
- [ ] [Resources/Info.plist](../../Resources/Info.plist) (`CFBundleShortVersionString` updated from `0.1.0` to `1.0.0`).
- [ ] `CHANGELOG.md` (created with `1.0.0` release notes).

### Expected result

Merging `PR-5` creates tag `v1.0.0` and GitHub Release `v1.0.0`, attaches signed and notarized `Galley-1.0.0-arm64.zip` and `Galley-1.0.0-arm64.zip.sha256`, and pushes `Casks/galley.rb` at `1.0.0` to `viktorsmakreckis/homebrew-tap`.

### Verification

- [ ] **Unit (pre-merge).** Inspect `PR-5` diff: run `plutil -lint Resources/Info.plist`, confirm `CFBundleShortVersionString` is `1.0.0`, confirm `.release-please-manifest.json` is `1.0.0`, and verify `CHANGELOG.md` covers v1 accurately.
- [ ] **Live (post-merge end-to-end oracle).** Run every check after `build-and-publish` succeeds:
	- Confirm GitHub Release `v1.0.0` contains `Galley-1.0.0-arm64.zip` and `Galley-1.0.0-arm64.zip.sha256`, and `viktorsmakreckis/homebrew-tap` `lint.yml` passed on the `1.0.0` commit.
	- Run `brew install --cask viktorsmakreckis/tap/galley` on an Apple Silicon Mac.
	- Run `spctl --assess --type exec --verbose=4 /Applications/Galley.app` (`accepted`, `Notarized Developer ID`) and `xcrun stapler validate /Applications/Galley.app` (`The validate action worked!`).
	- Confirm `com.apple.quarantine` is present on `/Applications/Galley.app`, launch `/Applications/Galley.app` with zero Gatekeeper rejection dialog, and verify **About Galley** displays `Version 1.0.0`.
	- Run `galley --version` (prints `Galley 1.0.0`), `galley docs/v1/SPEC.md` (opens in Monospace Writer mode), and `galley .` (opens in Technical IDE mode).
	- Run `brew audit --cask --strict viktorsmakreckis/tap/galley` (exits `0`).
	- Run `brew uninstall --cask viktorsmakreckis/tap/galley` and confirm `/Applications/Galley.app` and `$(brew --prefix)/bin/galley` are removed cleanly (verify `zap` target paths in the Cask without deleting your real `~/.config/galley`).
- [ ] **Perf.** Measure three numbers from `v1.0.0`:
	- `build-and-publish` duration on `macos-15`. Baseline: `28.64 s` local build plus `60-180 s` Apple notarization queue (inferred). Fails above `900 s` (`15 min`).
	- Installed `/Applications/Galley.app/Contents/MacOS/GalleyApp --smoke-exit --print-launch-ms`. Baseline: `182.582 ms`. Fails above `350 ms`.
	- Uploaded `Galley-1.0.0-arm64.zip` size. Baseline: `2,635,857 bytes` (`2.5 MiB`). Fails above `5,242,880 bytes` (`5 MiB`).
- [ ] **Operator review.** Approve `PR-5` diff and `CHANGELOG.md` before clicking merge.

---

## What stays unproven until execution

- Real `Developer ID Application` signing, `xcrun notarytool submit`, `xcrun stapler staple`, and `spctl --assess` wait on `Gate H2` Apple credentials.
- GitHub Actions `macos-15` Swift compilation of commits #12 through #19 waits on the manual `ci.yml` run in `Gate H1`.
- End-to-end `release-please-action@v4` PR generation with `Release-As: 1.0.0` and `HOMEBREW_TAP_TOKEN` push to `viktorsmakreckis/homebrew-tap` wait on `Gate H1` and `Gate H2`.
- Live quarantined `brew install --cask viktorsmakreckis/tap/galley` passing Gatekeeper on first launch waits on `PR-5`.

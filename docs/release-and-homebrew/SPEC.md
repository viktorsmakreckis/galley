# Galley release and Homebrew distribution specification

Locked specification for automating semantic releases of Galley with Release Please, publishing `v1.0.0` from the completed [v1 specification](../v1/SPEC.md), and distributing signed, notarized Apple Silicon builds through a public Homebrew tap.

Baseline timings, Hardened Runtime behavior, `Info.plist` validation, GitHub Actions workflow permissions, and Homebrew 7.0.21 quarantine rules below were measured directly on commit `cf5057e` on macOS 27.2.1 (Build 26B131, Apple M5, Swift 6.4, Homebrew 7.0.21).

---

## 1. Locked release and distribution decisions

### 1.1 Versioning and Release Please policy

- **v1.0.0 release target.** The current implementation on `main` satisfies all six acceptance oracles in [docs/v1/SPEC.md](../v1/SPEC.md) and ships as `v1.0.0`.
- **Commit convention.** The repository already follows Conventional Commits (`feat`, `fix`, `chore`, `docs`). Release Please parses those commits to generate `CHANGELOG.md` and compute subsequent semantic version bumps automatically.
- **Release type and single version source.** Use `release-type: "simple"` with `.release-please-manifest.json` and one `extra-files` generic entry targeting [Resources/Info.plist](../../Resources/Info.plist) via an inline `<!-- x-release-please-version -->` comment on the `CFBundleShortVersionString` value line. Omit a separate `version.txt` file.
- **Bootstrap sequence for `v1.0.0`.** Because `.release-please-manifest.json` records the last released version, seed it at `0.1.0` to match [Resources/Info.plist](../../Resources/Info.plist), and merge the setup pull request with commit footer `Release-As: 1.0.0`. Release Please opens `chore(main): release 1.0.0`, generates `CHANGELOG.md` across all v1 commits, and updates `.release-please-manifest.json` and `CFBundleShortVersionString` to `1.0.0`.
- **Bundle build number.** Keep `CFBundleShortVersionString` owned by Release Please (for **About Galley** via `orderFrontStandardAboutPanel(_:)` in [MainMenuBuilder.swift](../../Sources/GalleyApp/Input/MainMenuBuilder.swift)) and stamp numeric `CFBundleVersion` during release packaging (`GITHUB_RUN_NUMBER` in CI, `1` by default locally) so prerelease SemVer strings never violate Apple's numeric `CFBundleVersion` rule.
- **Tag format.** Publish annotated Git tags as `v<major>.<minor>.<patch>` (`include-v-in-tag: true`, `include-component-in-tag: false`), starting at `v1.0.0`.

### 1.2 Public repository and Homebrew tap hosting

- **Public source repository.** Add a root `LICENSE` (MIT by default, matching vendored Tree-sitter licenses under `Sources/CTreeSitter/LICENSE`) and a root `README.md` before changing `viktorsmakreckis/galley` from Private to Public.
- **Separate public tap repository.** Host the Homebrew Cask in a dedicated public repository `viktorsmakreckis/homebrew-tap` so users install Galley with `brew install --cask viktorsmakreckis/tap/galley`. Never host `Casks/galley.rb` inside `viktorsmakreckis/galley`, and never commit a broken placeholder Cask before `v1.0.0` exists.
- **Cask over Formula.** Distribute Galley as a Homebrew Cask, not a Formula. A Cask installs `Galley.app` into `/Applications/Galley.app` so Spotlight, Finder, and Markdown document associations in [Resources/Info.plist](../../Resources/Info.plist) work without requiring Xcode or Swift on the installing machine.

### 1.3 Code signing, notarization, and Gatekeeper policy

Homebrew 7.0.21 removed `--no-quarantine` and propagates `com.apple.quarantine` onto every extracted Cask. Ad-hoc signed apps fail Gatekeeper on launch when quarantined.

- **Signed and notarized release binaries.** Sign every release `Galley.app` bundle and its inner executables with a paid Apple `Developer ID Application` certificate using Hardened Runtime (`--options runtime`) and a secure timestamp (`--timestamp`).
- **Notarize then staple then re-zip.** Submit a temporary `ditto` zip to Apple's Notary service via `xcrun notarytool submit --wait`, staple the ticket directly onto `Galley.app` with `xcrun stapler staple Galley.app`, verify with `xcrun stapler validate` and `spctl --assess`, and build the final release archive from the stapled `Galley.app` bundle. Never ship an unstapled zip.
- **Zero Gatekeeper bypasses.** Do not use a Cask `postflight` `xattr` strip or manual quarantine-removal instructions. Release artifacts must pass macOS Gatekeeper untouched.

### 1.4 Target platform, archive format, and `galley` CLI contract

- **Target platform.** Apple Silicon (`arm64`) on macOS 14 Sonoma or newer (`LSMinimumSystemVersion: 14.0`, `depends_on arch: :arm64`, `depends_on macos: ">= :sonoma"`).
- **Archive format.** Package `Galley.app` into `Galley-<version>-arm64.zip` with `ditto -c -k --sequesterRsrc --keepParent`, accompanied by `Galley-<version>-arm64.zip.sha256`.
- **`galley` CLI wrapper.** Bundle a POSIX shell launcher at `Galley.app/Contents/SharedSupport/galley` (source at `Resources/galley`) and expose it on `PATH` through the Homebrew Cask `binary` stanza (`binary "#{appdir}/Galley.app/Contents/SharedSupport/galley"`).

| Invocation | Behavior | Exit code |
| --- | --- | --- |
| `galley --version` or `galley -v` | Read `CFBundleShortVersionString` from `Contents/Info.plist` via `/usr/libexec/PlistBuddy` and print `Galley <version>`. | `0` |
| `galley --help` or `galley -h` | Print concise usage text to stdout. | `0` |
| `galley` (no arguments) | Resolve symlink to owning `Galley.app` bundle and run `exec open -a "$APP_BUNDLE"`. | `0` |
| `galley <existing file or dir>` | Resolve relative path to absolute path and run `exec open -a "$APP_BUNDLE" "$ABS_PATH"`, routing into `application(_:open:)` in [AppMain.swift](../../Sources/GalleyApp/AppMain.swift). Directories open in Technical IDE mode and standalone files open in Monospace Writer mode. | `0` |
| `galley <missing path>` or unknown flag | Print a clear diagnostic message to stderr without launching a modal alert in the app. | `1` |

Because `Resources/galley` resolves its own symlink back to `Contents/SharedSupport/galley`, it locates the owning `Galley.app` regardless of whether Homebrew installs into `/Applications` or a custom `--appdir`.

---

## 2. Locked release architecture

### 2.1 Deterministic packaging scripts

All release operations run through committed scripts that local runs and GitHub Actions invoke identically.

- **`scripts/build-app.sh`.** Redirect `swift build` output to stderr so stdout prints only the built `.app` path. Copy `Resources/galley` into `Galley.app/Contents/SharedSupport/galley` with mode `0755`. Support optional `--sign-identity <identity>` and `--hardened-runtime` flags while preserving backwards-compatible default ad-hoc signing when called as `./scripts/build-app.sh release`. Sign inner binaries (`Contents/MacOS/GalleyApp` and `Contents/SharedSupport/galley`) before signing `Galley.app`.
- **`scripts/package-release.sh`.** Accept `--version <semver>`, `--build-number <int>`, `--output-dir <dir>`, optional `--sign-identity <identity>`, and optional `--notarize`. Stamp `CFBundleShortVersionString` and numeric `CFBundleVersion` via `/usr/libexec/PlistBuddy`, run `plutil -lint`, sign with Hardened Runtime, verify with `codesign --verify --deep --strict --verbose=2`, execute the notarize-staple-validate sequence when `--notarize` is passed, package the stapled `Galley.app` into `<output-dir>/Galley-<version>-arm64.zip`, and write `<output-dir>/Galley-<version>-arm64.zip.sha256`.
- **`scripts/render-cask.sh`.** Accept `--version <semver>` and `--sha256 <hex>` and write the full deterministic `Casks/galley.rb` file to stdout or `--output <path>`. Replacing the entire file from parameters keeps updates idempotent and avoids fragile regex patching.
- **`scripts/test-packaging.sh`.** Exercise the `galley` wrapper (`--version`, `--help`, missing path, symlink resolution), verify `render-cask.sh` produces byte-identical output across repeat runs, and check Ruby syntax with `ruby -c`.

### 2.2 Chained GitHub Actions release workflow

`.github/workflows/release-please.yml` runs on `push` to `main` and `workflow_dispatch`.

1. **Job `release-please` (`runs-on: ubuntu-latest`).** Runs `googleapis/release-please-action@v4` with `release-please-config.json` and `.release-please-manifest.json`, exporting `release_created`, `tag_name`, and `version`. Normal commits spend Linux runner time only and zero macOS runner time.
2. **Job `build-and-publish` (`needs: release-please`, `if: ${{ needs.release-please.outputs.release_created == 'true' }}`, `runs-on: macos-15`).** Chaining inside one workflow bypasses GitHub's suppression of `on: release` triggers for `GITHUB_TOKEN` releases without needing an extra PAT on `galley`. The job executes these steps in order:
	1. Check out `${{ needs.release-please.outputs.tag_name }}`.
	2. Decode `APPLE_DEVELOPER_ID_CERT_P12_BASE64` into an ephemeral temporary Keychain (`security create-keychain` and `security set-key-partition-list`) and decode `APPLE_NOTARY_KEY_P8_BASE64` into a temporary `.p8` file. Delete both in an `if: always()` cleanup step.
	3. Run `./scripts/package-release.sh --version "$VERSION" --build-number "$GITHUB_RUN_NUMBER" --output-dir dist --sign-identity "$APPLE_SIGNING_IDENTITY" --notarize`.
	4. Upload `dist/Galley-${VERSION}-arm64.zip` and `dist/Galley-${VERSION}-arm64.zip.sha256` to the GitHub Release using `gh release upload "$TAG" ... --clobber` for idempotent retries.
	5. Check out `viktorsmakreckis/homebrew-tap` using `HOMEBREW_TAP_TOKEN`, render `Casks/galley.rb` via `./scripts/render-cask.sh`, validate with `ruby -c` and `brew style --cask`, and commit plus push only when `Casks/galley.rb` differs from `HEAD`.

### 2.3 Homebrew Cask contract

`scripts/render-cask.sh` generates this structure for `viktorsmakreckis/homebrew-tap/Casks/galley.rb`:

```ruby
cask "galley" do
	version "<VERSION>"
	sha256 "<SHA256>"

	url "https://github.com/viktorsmakreckis/galley/releases/download/v#{version}/Galley-#{version}-arm64.zip"
	name "Galley"
	desc "Native macOS live-preview plain-text Markdown editor"
	homepage "https://github.com/viktorsmakreckis/galley"

	livecheck do
		url :url
		strategy :github_latest
	end

	depends_on arch: :arm64
	depends_on macos: ">= :sonoma"

	app "Galley.app"
	binary "#{appdir}/Galley.app/Contents/SharedSupport/galley"

	zap trash: [
		"~/.config/galley",
		"~/Library/Application Support/Galley",
		"~/Library/Preferences/com.galley.app.plist",
	]
end
```

Note on formatting. Homebrew RuboCop (`brew style --cask`) enforces 2-space indentation in Ruby Cask files, so `scripts/render-cask.sh` emits 2-space indentation to pass `brew style --cask` with zero offenses.

The tap repository includes `.github/workflows/lint.yml` running `brew style --cask` and `brew audit --cask --strict` on `macos-15` whenever `Casks/*.rb` changes.

### 2.4 Operator prerequisites and secrets contract

Two operator-only gates must complete before the first release workflow run.

- **Repository settings (`Gate H1`).** Flip `viktorsmakreckis/galley` to Public, enable **Allow GitHub Actions to create and approve pull requests** (`can_approve_pull_request_reviews: true`), run one manual `workflow_dispatch` of [ci.yml](../../.github/workflows/ci.yml) on `macos-15` to confirm `main` compiles cleanly on GitHub's Swift toolchain, and create public `viktorsmakreckis/homebrew-tap`.
- **GitHub Actions secrets on `viktorsmakreckis/galley` (`Gate H2`).**
	- `APPLE_DEVELOPER_ID_CERT_P12_BASE64`: base64-encoded `.p12` containing the `Developer ID Application` certificate and private key.
	- `APPLE_DEVELOPER_ID_CERT_PASSWORD`: password for the `.p12` export.
	- `APPLE_SIGNING_IDENTITY`: exact codesign identity string (`Developer ID Application: ...`).
	- `APPLE_NOTARY_KEY_P8_BASE64`: base64-encoded App Store Connect API `.p8` key (`Developer` or `App Manager` role).
	- `APPLE_NOTARY_KEY_ID`: 10-character App Store Connect Key ID.
	- `APPLE_NOTARY_ISSUER_ID`: App Store Connect Issuer UUID.
	- `HOMEBREW_TAP_TOKEN`: fine-grained GitHub PAT scoped strictly to `viktorsmakreckis/homebrew-tap` with `Contents: Read and write` permission only.

### 2.5 Measured trunk baselines

Measured on commit `cf5057e` (Apple M5, macOS 27.2.1, Swift 6.4, Homebrew 7.0.21):

- `./scripts/build-app.sh release` wall time: `28.64 s` (`26.66 s` Swift release compilation).
- Hardened Runtime ad-hoc prototype (`codesign --force --options runtime --sign -`): `codesign --verify --strict` passed (`flags=0x10002(adhoc,runtime)`), and `GalleyApp --smoke-exit --print-launch-ms` measured `182.582 ms`.
- `ditto -c -k --sequesterRsrc --keepParent` zip size: `2,635,857 bytes` (`2.5 MiB`).
- `plutil -lint -` on [Resources/Info.plist](../../Resources/Info.plist) with `<!-- x-release-please-version -->`: `OK`.
- `gh api repos/viktorsmakreckis/galley/actions/permissions/workflow`: `can_approve_pull_request_reviews: false` prior to `Gate H1`.

---

## 3. Non-negotiable acceptance oracles

Implementation is complete only when every oracle below passes against the real `v1.0.0` release and Homebrew tap.

1. **Release Please and version integrity oracle.** Merging the setup PR with `Release-As: 1.0.0` runs `release-please` on `ubuntu-latest`, skips `build-and-publish`, and opens `chore(main): release 1.0.0`. Merging that release PR creates tag `v1.0.0`, generates `CHANGELOG.md`, updates `.release-please-manifest.json` and `CFBundleShortVersionString` in [Resources/Info.plist](../../Resources/Info.plist) to `1.0.0`, and passes `plutil -lint Resources/Info.plist`.
2. **Code signing, notarization, and Gatekeeper oracle.** The downloaded `Galley.app` from `Galley-1.0.0-arm64.zip` passes `codesign --verify --deep --strict`, `xcrun stapler validate /Applications/Galley.app`, and `spctl --assess --type exec --verbose=4 /Applications/Galley.app` (`accepted`, `Notarized Developer ID`). Launching the quarantined `/Applications/Galley.app` succeeds with zero Gatekeeper prompt and displays `Version 1.0.0` in **About Galley**.
3. **Packaging determinism and performance oracle.** `scripts/render-cask.sh` produces byte-identical output across repeated runs and passes `brew style --cask`. Released `Galley-1.0.0-arm64.zip` stays under `5 MiB` (baseline `2.5 MiB`), installed cold launch stays under `350 ms` (baseline `182.582 ms`), and `build-and-publish` finishes within `15 min` on `macos-15`.
4. **`galley` CLI contract oracle.** After `brew install --cask`, `galley --version` prints `Galley 1.0.0`, `galley --help` prints usage and exits `0`, `galley /nonexistent.md` exits `1` with stderr output, `galley docs/v1/SPEC.md` opens in Monospace Writer mode, and `galley .` opens in Technical IDE mode.
5. **Homebrew tap and install lifecycle oracle.** `brew install --cask viktorsmakreckis/tap/galley` installs cleanly on a fresh tap with no custom flags or quarantine workarounds, `brew audit --cask --strict viktorsmakreckis/tap/galley` exits `0`, `viktorsmakreckis/homebrew-tap` `lint.yml` passes, and `brew uninstall --cask viktorsmakreckis/tap/galley` removes `/Applications/Galley.app` and `$(brew --prefix)/bin/galley`.

---

## 4. Out of scope

- Intel (`x86_64`) or Universal macOS binaries in v1.0.0.
- `.dmg` disk image installers or Sparkle in-app auto-update feeds.
- Upstream submission to `homebrew/homebrew-cask` (blocked until post-launch notability of 75+ GitHub stars).
- Mac App Store sandboxing and provisioning profiles.
- Re-enabling automatic `push` and `pull_request` triggers in [ci.yml](../../.github/workflows/ci.yml) (only one manual `macos-15` verification run is in scope for `Gate H1`).

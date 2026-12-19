# Galley implementation plan

This plan turns [docs/SPEC.md](SPEC.md) into 16 small, verifiable pull requests for `/Users/viktorsm/projects/galley` on branch `main`. Each pull request delivers one cohesive change with explicit dependencies, allowed file paths, an observable result, and three verification gates (unit, live, and performance).

Do not write code from this plan until the operator approves execution.

## What changes

Galley starts from an empty Git repository and ships as a native macOS live-preview plain-text Markdown editor split across two Swift targets.

- `GalleyCore` holds pure Swift domain logic with zero AppKit imports. It owns the lossless file codec, the incremental dual-grammar Tree-sitter engine, the concealment span model, the clipboard formatters, the `.gitignore` Worktree engine, the two-stage fuzzy and frecency ranker, the unified `CommandRegistry`, and the cross-launch session store.
- `GalleyApp` holds the thin AppKit and TextKit 2 shell. It owns same-length live concealment, hanging left-margin markers, atomic cursor navigation, Accessibility prose overrides, Worktree `FSEvents` and `NSFileCoordinator` IO, the Variant A dirty-buffer banner, Technical IDE and Monospace Writer chrome modes, the single-window Workspace LRU coordinator, hybrid `NSMenu` and responder-chain input dispatch, Quick Switcher, and Command Palette.
- Verification scripts and an end-to-end test suite prove all six non-negotiable specification oracles against the compiled Release `Galley.app` bundle.

Out-of-scope items from section 4 of the specification stay excluded across every pull request. Galley keeps plain-text Markdown on disk and omits WebKit preview panes, multi-window or split-pane grids, silent auto-save, third-party plugins, and repository Git client UI outside the external-edit conflict diff.

Section 1.6 of the specification sets JSON at `~/.config/galley/keymap.json` parsed with Foundation `JSONDecoder` as a reversible default. Confirm or swap that format before `PR-08` starts.

## Landing order and scope summary

| PR | Title | Depends on | Branch base | Review gate | Allowed paths |
| --- | --- | --- | --- | --- | --- |
| `PR-01` | Package setup, vendored Tree-sitter C targets, core types, and verification scripts | None | `main` (trunk root) | No | `Package.swift`, `.gitignore`, `.github/workflows/ci.yml`, `docs/SPEC.md`, `docs/PLAN.md`, `docs/evidence/**`, `Resources/Info.plist`, `Sources/CTreeSitter/**`, `Sources/CTreeSitterMarkdown/**`, `Sources/CTreeSitterMarkdownInline/**`, `Sources/GalleyCore/Domain/**`, `Sources/GalleyApp/AppMain.swift`, `Tests/Fixtures/commonmark_0.31.2_spec.json`, `Tests/GalleyCoreTests/Domain/**`, `Tests/GalleyCoreTests/Support/BenchRunner.swift`, `Tests/GalleyAppTests/AppLaunchTests.swift`, `scripts/generate-corpus.py`, `scripts/build-app.sh` |
| `PR-02` | Lossless file codec, sync state reducer, line diff, and POSIX atomic writer | `PR-01` | `main` | No | `Sources/GalleyCore/Codec/**`, `Tests/GalleyCoreTests/Codec/**` |
| `PR-03` | UTF-8 gap buffer, UTF-8 to UTF-16 bridge, dual-grammar Tree-sitter engine, and symbols | `PR-01` | `main` | No | `Sources/GalleyCore/Syntax/**`, `Tests/GalleyCoreTests/Syntax/**` |
| `PR-04` | Concealment span classifier, atomic navigation ranges, and stripped prose projection | `PR-03` | `main` after `PR-03` | No | `Sources/GalleyCore/Concealment/**`, `Tests/GalleyCoreTests/Concealment/**` |
| `PR-05` | Clipboard payload formatters (Markdown, HTML and RTF rich text, path and heading reference) | `PR-03` | `main` after `PR-03` | No | `Sources/GalleyCore/Clipboard/**`, `Tests/GalleyCoreTests/Clipboard/**` |
| `PR-06` | `.gitignore` rule matcher and symlink-loop-safe Worktree walker | `PR-01` | `main` | No | `Sources/GalleyCore/Worktree/**`, `Tests/GalleyCoreTests/Worktree/**` |
| `PR-07` | Two-stage fuzzy file matcher and 72-hour frecency ranker | `PR-01` | `main` | No | `Sources/GalleyCore/Search/**`, `Tests/GalleyCoreTests/Search/**` |
| `PR-08` | Unified `CommandRegistry`, JSON keymap override loader, and cross-launch `SessionStore` | `PR-01` | `main` | No | `Sources/GalleyCore/Commands/**`, `Sources/GalleyCore/Session/**`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyCoreTests/Session/**` |
| `PR-09` | TextKit 2 live-concealing editor view, hanging gutter, atomic navigator, and Accessibility overrides | `PR-02`, `PR-03`, `PR-04` | `main` after `PR-02`, `PR-03`, `PR-04` | Yes | `Sources/GalleyApp/Editor/**`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Editor/**`, `scripts/ax-inspect.swift` |
| `PR-10` | Worktree `FSEvents` watcher and background `NSFileCoordinator` load and atomic save | `PR-02`, `PR-06` | `main` after `PR-02`, `PR-06` | No | `Sources/GalleyApp/FileSystem/**`, `Tests/GalleyAppTests/FileSystem/**` |
| `PR-11` | Editor IO wiring, clean auto-reload, and Variant A dirty-buffer banner with diff sheet | `PR-09`, `PR-10` | `main` after `PR-09`, `PR-10` | Yes | `Sources/GalleyApp/Banner/**`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Tests/GalleyAppTests/Banner/**` |
| `PR-12` | Switchable chrome modes (Technical IDE and Monospace Writer), sidebar, outline popover, and status strip | `PR-06`, `PR-11` | `main` after `PR-06`, `PR-11` | Yes | `Sources/GalleyApp/Chrome/**`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Chrome/**` |
| `PR-13` | Single-window Workspace coordinator, warm TextKit 2 LRU pool, teardown hygiene, and session restore | `PR-08`, `PR-12` | `main` after `PR-08`, `PR-12` | Yes | `Sources/GalleyApp/Workspace/**`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Workspace/**` |
| `PR-14` | Hybrid AppKit keymap dispatch, dynamic `NSMenu`, clipboard actions, and international and IME safety | `PR-05`, `PR-08`, `PR-13` | `main` after `PR-05`, `PR-08`, `PR-13` | Yes | `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Input/**` |
| `PR-15` | Quick Switcher (`Cmd+T`) and Command Palette (`Cmd+Shift+P`) with responder-chain parity | `PR-07`, `PR-14` | `main` after `PR-07`, `PR-14` | Yes | `Sources/GalleyApp/Panels/**`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/GalleyAppTests/Panels/**` |
| `PR-16` | End-to-end six-oracle acceptance runner, `xctrace` Instruments audit, and TSan and ASan CI gate | `PR-15` | `main` after `PR-15` | Yes | `scripts/verify-oracles.sh`, `scripts/xctrace-audit.sh`, `Tests/GalleyAppTests/Oracles/**`, `.github/workflows/ci.yml`, `docs/PLAN.md` (delete) |

## Dependency graph

```mermaid
flowchart LR
	PR01["PR-01 Package setup and core types"]
	PR02["PR-02 File codec and atomic writer"]
	PR03["PR-03 Gap buffer and Tree-sitter"]
	PR04["PR-04 Concealment classifier"]
	PR05["PR-05 Clipboard formatters"]
	PR06["PR-06 Gitignore and Worktree walker"]
	PR07["PR-07 Fuzzy and frecency ranker"]
	PR08["PR-08 Commands, keymap, and session"]
	PR09["PR-09 TextKit 2 editor and AX"]
	PR10["PR-10 FSEvents and FileCoordinator"]
	PR11["PR-11 Conflict banner and diff sheet"]
	PR12["PR-12 Technical IDE and Mono Writer"]
	PR13["PR-13 Workspace LRU and teardown"]
	PR14["PR-14 Hybrid NSMenu and IME dispatch"]
	PR15["PR-15 Quick Switcher and Palette"]
	PR16["PR-16 Six-oracle suite and xctrace"]

	PR01 --> PR02
	PR01 --> PR03
	PR01 --> PR06
	PR01 --> PR07
	PR01 --> PR08

	PR03 --> PR04
	PR03 --> PR05

	PR02 --> PR09
	PR03 --> PR09
	PR04 --> PR09

	PR02 --> PR10
	PR06 --> PR10

	PR09 --> PR11
	PR10 --> PR11

	PR06 --> PR12
	PR11 --> PR12

	PR08 --> PR13
	PR12 --> PR13

	PR05 --> PR14
	PR08 --> PR14
	PR13 --> PR14

	PR07 --> PR15
	PR14 --> PR15

	PR15 --> PR16
```

### Parallel lanes and file isolation

- After `PR-01` lands on `main`, five pull requests (`PR-02`, `PR-03`, `PR-06`, `PR-07`, and `PR-08`) branch directly from `main` in parallel with disjoint file trees.
- After `PR-03` lands on `main`, `PR-04` and `PR-05` branch from `main` in parallel with each other and with any open Wave 1 pull requests. Their file trees do not overlap.
- After `PR-02` and `PR-06` land on `main`, `PR-10` branches from `main` in parallel with `PR-04`, `PR-05`, and `PR-09`. Its files stay under `Sources/GalleyApp/FileSystem/` and `Tests/GalleyAppTests/FileSystem/`.
- Starting at `PR-11`, pull requests serialize on the AppKit window shell (`PR-11`, then `PR-12`, then `PR-13`, then `PR-14`, then `PR-15`, then `PR-16`) so no two branches edit `AppMain.swift` or `MainWindowController.swift` at the same time.

## Shared verification rules

Follow these rules on every pull request before checking its verification boxes.

- Treat `docs/PLAN.md` as read-only on `PR-02` through `PR-15`. Post your checked verification boxes and evidence inside each PR description so parallel branches never conflict on `docs/PLAN.md`. `PR-16` deletes `docs/PLAN.md` once all six oracles pass while keeping `docs/SPEC.md` permanently.
- Build every performance probe in Release mode (`swift test -c release` or `swift build -c release`) with optimization enabled.
- Run each timed probe for at least 5 trials after 1 unrecorded warmup run. Alternate trunk and candidate runs whenever `main` already implements the timed path.
- Report median, p95, p99, trial range, error count (must equal `0`), verified work checksum or item count, and the observed limiter in the pull request description or linked artifact.
- Generate local test corpora with `python3 scripts/generate-corpus.py` into `.build/test-corpus/` before running live or performance checks. Keep generated corpora untracked except `Tests/Fixtures/commonmark_0.31.2_spec.json`.
- Stop after verification on any pull request with an **Operator review gate** checkbox and wait for explicit approval before merge.

---

## PR-01. Package setup, vendored Tree-sitter C targets, core types, and verification scripts

### Depends on

- [ ] Empty Git repository `/Users/viktorsm/projects/galley` on branch `main` (or an initial docs commit holding `docs/SPEC.md` and `docs/PLAN.md`).

### Files

- [ ] `Package.swift`
- [ ] `.gitignore`
- [ ] `.github/workflows/ci.yml`
- [ ] `docs/SPEC.md`
- [ ] `docs/PLAN.md`
- [ ] `docs/evidence/**`
- [ ] `Resources/Info.plist`
- [ ] `Sources/CTreeSitter/**`
- [ ] `Sources/CTreeSitterMarkdown/**`
- [ ] `Sources/CTreeSitterMarkdownInline/**`
- [ ] `Sources/GalleyCore/Domain/**`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/Fixtures/commonmark_0.31.2_spec.json`
- [ ] `Tests/GalleyCoreTests/Domain/**`
- [ ] `Tests/GalleyCoreTests/Support/BenchRunner.swift`
- [ ] `Tests/GalleyAppTests/AppLaunchTests.swift`
- [ ] `scripts/generate-corpus.py`
- [ ] `scripts/build-app.sh`

### Change

- [ ] Create `Package.swift` (`swift-tools-version: 6.0`, platform `.macOS(.v14)`) with strict Swift 6 concurrency and targets `CTreeSitter`, `CTreeSitterMarkdown`, `CTreeSitterMarkdownInline`, `GalleyCore` (zero AppKit links), `GalleyApp`, `GalleyCoreTests`, and `GalleyAppTests`.
- [ ] Copy C sources from the pinned upstream commits (`tree-sitter` `a1e0746` and `tree-sitter-markdown` `41ff24a`) into `Sources/CTreeSitter*` with `-O3` C compiler flags and zero external symlinks.
- [ ] Define core domain types in `Sources/GalleyCore/Domain/`: `EditorChromeMode`, `BufferSyncState`, `DocumentMetadata`, `LineEndingProfile`, `TextEncoding`, `FocusContext`, `CommandId`, `GalleySignposts` (the four `OSSignposter` intervals from section 2.8 of the specification), and branded offset types (`UTF8ByteOffset`, `UTF8ByteRange`, `UTF16CodeUnitOffset`, `UTF16Range`, `DocumentLineIndex`).
- [ ] Add minimal launchable `Sources/GalleyApp/AppMain.swift` that opens a single empty `NSWindow` and supports `--smoke-exit` and `--print-launch-ms`. Add `Resources/Info.plist` declaring Markdown document types and `scripts/build-app.sh` to assemble an ad-hoc signed `.build/release/Galley.app` bundle.
- [ ] Add `scripts/generate-corpus.py` (offline generator backed by checked-in `Tests/Fixtures/commonmark_0.31.2_spec.json` that creates hostile Markdown files, `hostile_50k.md`, `git_torture`, `git_ignore_oracle.json`, `paths_35k.txt`, and `queries_labeled.json` under `.build/test-corpus/`), `BenchRunner.swift` (warmup, multi-trial stats, error count, and checksum helper), and `.github/workflows/ci.yml`.

### Result you see

- [ ] `swift build -c release` compiles every C and Swift target with zero warnings, `GalleyCore` contains zero AppKit links, `scripts/build-app.sh` builds a launchable `Galley.app`, and `scripts/generate-corpus.py` generates all six oracle corpora offline.

### Verification

- [ ] **Unit.** Run `swift test`. Confirm `GalleyCoreTests` verifies all domain enums, branded offset conversions, and `BenchRunner` statistics, and `GalleyAppTests` confirms `ts_parser_new`, `tree_sitter_markdown`, and `tree_sitter_markdown_inline` link and return non-null pointers.
- [ ] **Live.** Run `python3 scripts/generate-corpus.py && ./scripts/build-app.sh release && ./.build/release/Galley.app/Contents/MacOS/GalleyApp --smoke-exit`. Pass predicate. The process exits `0`, `codesign --verify .build/release/Galley.app` succeeds, `otool -L` on `GalleyCore` objects lists no `AppKit` link, and `.build/test-corpus/` holds `hostile_50k.md`, `git_ignore_oracle.json`, and `paths_35k.txt` with expected sizes.
- [ ] **Perf.** Measure Release `Galley.app` cold launch-to-window-ready time (ms) and offline corpus generation time (s) with 5 runs of `./.build/release/Galley.app/Contents/MacOS/GalleyApp --smoke-exit --print-launch-ms` and 1 run of `python3 scripts/generate-corpus.py`. Trunk baseline is empty because this pull request initializes `main` and records baseline 0. Fail if median launch exceeds `250 ms`, p99 launch exceeds `400 ms`, or corpus generation exceeds `15 s`.

---

## PR-02. Lossless file codec, sync state reducer, line diff, and POSIX atomic writer

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Codec/**`
- [ ] `Tests/GalleyCoreTests/Codec/**`

### Change

- [ ] Implement `FileCodec` to decode and encode raw bytes losslessly with `DocumentMetadata` (UTF-8, UTF-16 LE, UTF-16 BE, and ISO-Latin-1 fallback; UTF-8 BOM `EF BB BF` strip on decode and exact restore on encode; per-line `LF`, `CRLF`, `CR`, or mixed line endings; trailing newline presence).
- [ ] Implement pure `BufferSyncReducer` for `BufferSyncState` transitions (`clean`, `dirty`, and `conflict`), including `(inode, sha256)` self-save echo suppression, clean external reload, dirty conflict detection, and conflict actions (`reloadFromDisk` and `keepMyEdits`).
- [ ] Implement pure `BufferDiff` to compute line-based unified diff hunks between disk text and in-memory text for the conflict diff sheet.
- [ ] Implement `AtomicFileWriter` to write a hidden temporary file in the target directory, copy POSIX permissions and extended attributes (`listxattr`, `getxattr`, `setxattr`), capture `(st_ino, sha256)` via `fstat`, and replace the target path via `rename()`.

### Result you see

- [ ] Decoding, re-encoding, and atomically saving every hostile Markdown file preserves exact bytes, POSIX permissions, and extended attributes.

### Verification

- [ ] **Unit.** Run `swift test --filter CodecTests`. Confirm lossless round-trips across UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, Latin-1, `LF`, `CRLF`, `CR`, mixed endings, missing trailing newline, all `BufferSyncReducer` transitions, and `BufferDiff` hunks.
- [ ] **Live.** Run `swift test -c release --filter CodecLiveTests` against real `.build/test-corpus/markdown/` files (`hostile_crlf.md`, `hostile_mixed_eol.md`, `hostile_bom_no_trailing_nl.md`, `hostile_unicode.md`, `gfm_edge_cases.md`) inside a temporary APFS Git repository with mode `0640` and extended attribute `com.galley.test`. Pass predicate. `git diff --exit-code` exits `0` after round-trip save, `shasum -a 256` matches every file, `stat -f %Lp` equals `640`, `xattr -p com.galley.test` matches, and a 1-character edit produces a 1-line `git diff`.
- [ ] **Perf.** Measure decode, encode, and atomic write latency on `hostile_50k.md` (3.37 MB, 50,000 lines) with `GALLEY_BENCH=1 swift test -c release --filter CodecPerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure trunk `swift test -c release` on `main` first, then record this first `FileCodec` baseline. Fail if median round-trip exceeds `25 ms`, p99 exceeds `45 ms`, or SHA-256 verification errors exceed `0`.

---

## PR-03. UTF-8 gap buffer, UTF-8 to UTF-16 bridge, dual-grammar Tree-sitter engine, and symbols

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Syntax/**`
- [ ] `Tests/GalleyCoreTests/Syntax/**`

### Change

- [ ] Implement `UTF8GapBuffer` and the 256-line two-level prefix-sum `UTF8UTF16Bridge` matching Tree-sitter `\n`-only row increments (`lexer.c:201`) with an ASCII fast path (`utf8Len == utf16Len`) and branded `UTF8ByteOffset` and `UTF16CodeUnitOffset` signatures.
- [ ] Implement `DualGrammarEngine` with block `tree-sitter-markdown` and per-inline-node 0-based `ChunkedInlineTreeCache` (`ts_tree_root_node_with_offset` for O(1) absolute byte queries and viewport-first lazy materialization on bulk structural flips).
- [ ] Implement all locked section 2.3 upstream workarounds: a linear sibling-scan fallback whenever `ts_tree_cursor_goto_first_child_for_byte` returns `-1`, an off-main-thread zero-edit stabilization pass after cold block parse, and documented `EXTENSION_MINUS_METADATA` YAML frontmatter handling.
- [ ] Implement `DocumentSymbolExtractor` to extract ATX and Setext headings, heading levels, byte and UTF-16 ranges, and GitHub-style slug anchors (with `-1` and `-2` deduplication).

### Result you see

- [ ] Incremental edits in 50,000-line Markdown produce block and inline syntax trees identical to cold parses with zero cross-paragraph delimiter leaks and zero first-keystroke stall.

### Verification

- [ ] **Unit.** Run `swift test --filter SyntaxTests`. Confirm gap-buffer edits, UTF-8 to UTF-16 and `TSPoint` math across ASCII, CJK, combining marks, and ZWJ emoji, the trailing-blank-line cursor fallback, post-open stabilization, and heading anchor slugs.
- [ ] **Live.** Run `swift test -c release --filter SyntaxLiveTests` against `Tests/Fixtures/commonmark_0.31.2_spec.json`, `.build/test-corpus/markdown/gfm_edge_cases.md`, and 10,000 randomized UTF-8, IME, fence, and undo edits. Pass predicate. `651` of `652` CommonMark examples match (only documented Example 96 YAML frontmatter differs), `7` of `7` GFM headings match, and `0` of `10,000` incremental parses differ from cold S-expressions.
- [ ] **Perf.** Measure steady-state mid-document incremental keystroke parse latency (p50 and p99 ms) and first post-stabilization keystroke latency on `hostile_50k.md` with `GALLEY_BENCH=1 swift test -c release --filter SyntaxPerfTests` (1 warmup and 5 trials of 100 edits at line 25,000 via `BenchRunner`). Measure trunk `swift test -c release` on `main` first, then compare this initial engine baseline against Spike 2 (`1.746 ms` p50, `5.308 ms` p99). Fail if steady-state p50 exceeds `2.5 ms`, steady-state p99 exceeds `8.33 ms`, or first post-stabilization keystroke exceeds `15 ms`.

---

## PR-04. Concealment span classifier, atomic navigation ranges, and stripped prose projection

### Depends on

- [ ] `PR-03` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/**`
- [ ] `Tests/GalleyCoreTests/Concealment/**`

### Change

- [ ] Implement `ConcealmentPlan` to classify viewport spans from `DualGrammarEngine` trees, active UTF-16 selection, and `EditorChromeMode`.
- [ ] Classify Option 2 constructs from section 1.1 of the specification: hanging left-margin markers (`#` through `######`, `>`, and fenced code delimiters in `.monospaceWriter`), concealed inline delimiters (`*`, `_`, `**`, `__`, `~~`, backticks, `[`, `](url)`, `[ref]`) that reveal only when the caret or selection intersects that inline node, and styled raw fenced code blocks in `.technicalIDE`.
- [ ] Emit sorted `AtomicSkipRange` intervals for cursor stepping and `StrippedProseProjection` mapping UTF-16 source ranges to clean prose text without raw delimiters for Accessibility overrides.

### Result you see

- [ ] Any viewport slice and selection returns exact delimiter collapse ranges, hanging margin annotations, atomic navigation skips, and clean prose text with zero AppKit dependencies.

### Verification

- [ ] **Unit.** Run `swift test --filter ConcealmentTests`. Confirm active inline reveal on caret entry and selection overlap, collapse on exit, nested emphasis and links, hanging prefixes in both chrome modes, atomic skip ranges around emoji and CJK characters, and stripped prose offsets.
- [ ] **Live.** Run `swift test -c release --filter ConcealmentLiveTests` across `.build/test-corpus/markdown/showcase_sample.md`, `hostile_unicode.md`, and `gfm_edge_cases.md`, sweeping caret offsets through every inline delimiter. Pass predicate. `0` invariant violations occur across all corpus files (every concealed span stays inside one paragraph, zero concealed spans intersect active selection, and stripped prose omits hidden delimiters).
- [ ] **Perf.** Measure viewport concealment calculation latency (p50 and p99 ms) for a 100-line viewport window on `hostile_50k.md` across 200 caret moves with `GALLEY_BENCH=1 swift test -c release --filter ConcealmentPerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure `SyntaxPerfTests` on `main` first to establish the parse floor before adding concealment cost. Fail if concealment p50 exceeds `0.25 ms` or p99 exceeds `1.0 ms`.

---

## PR-05. Clipboard payload formatters (Markdown, HTML and RTF rich text, path and heading reference)

### Depends on

- [ ] `PR-03` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Clipboard/**`
- [ ] `Tests/GalleyCoreTests/Clipboard/**`

### Change

- [ ] Implement `ClipboardFormatter` in `GalleyCore` for all three copy commands in section 1.5 of the specification.
- [ ] Implement `formatMarkdown` to return exact raw Markdown UTF-8 text for the selected range.
- [ ] Implement `formatRenderedRichText` from the parsed syntax trees to emit valid HTML (`public.html`), valid RTF (`public.rtf`), and stripped prose fallback text (`public.utf8-plain-text`) across headings, emphasis, strikethrough, inline code, fenced code blocks, blockquotes, lists, and links.
- [ ] Implement `formatPathAndHeadingReference` to emit `repo/relative/path.md#github-anchor` inside a Worktree below a heading, `repo/relative/path.md` above all headings, and `filename.md#github-anchor` (or `filename.md`) outside a Worktree.

### Result you see

- [ ] All three clipboard commands have pure, deterministic formatters that produce raw Markdown, macOS-valid HTML and RTF plus stripped prose, and exact path-and-heading references.

### Verification

- [ ] **Unit.** Run `swift test --filter ClipboardTests`. Confirm HTML escaping, RTF Unicode escaping (`\uN?`), stripped plain-text output, duplicate heading slug numbering, above-all-headings fallback, and standalone-file fallback.
- [ ] **Live.** Run `swift test -c release --filter ClipboardLiveTests` on selections from `.build/test-corpus/markdown/showcase_sample.md` and `hostile_unicode.md`, then decode the emitted HTML and RTF through Foundation `NSAttributedString(html:)` and `NSAttributedString(rtf:)`. Pass predicate. Both macOS parsers succeed with `0` errors and preserve expected prose text plus bold, italic, and link attributes.
- [ ] **Perf.** Measure `formatRenderedRichText` latency (p50 and p99 ms) on a 1,000-line slice of `hostile_50k.md` with `GALLEY_BENCH=1 swift test -c release --filter ClipboardPerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure `SyntaxPerfTests` on `main` first, then record this first clipboard formatter baseline. Fail if p50 exceeds `5.0 ms` or p99 exceeds `12.0 ms`.

---

## PR-06. `.gitignore` rule matcher and symlink-loop-safe Worktree walker

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Worktree/**`
- [ ] `Tests/GalleyCoreTests/Worktree/**`

### Change

- [ ] Implement `GitIgnoreMatcher` supporting root `.gitignore`, nested `.gitignore` directory precedence, `.git/info/exclude`, `!` negation, `/` anchoring, `**` globs, and trailing `/` directory rules.
- [ ] Implement `WorktreeWalker` tracking visited `(st_dev, st_ino)` pairs to stop on cyclic symlinks, prune ignored directories early, and build an immutable `WorktreeSnapshot` (sorted tree nodes for the sidebar and flat repo-relative paths for fuzzy search).
- [ ] Implement `WorktreeSnapshot.applying(changedPaths:)` for incremental delta updates from `FSEvents` batches.

### Result you see

- [ ] Walking any repository matches `git check-ignore` on nested and negated rules and terminates cleanly on cyclic symlinks.

### Verification

- [ ] **Unit.** Run `swift test --filter WorktreeTests`. Confirm glob patterns, `!` re-inclusion, directory-only rules, nested `.gitignore` precedence, `(st_dev, st_ino)` cycle termination, and incremental snapshot updates.
- [ ] **Live.** Run `swift test -c release --filter WorktreeLiveTests` against real `.build/test-corpus/git_torture` on disk, running `/usr/bin/git check-ignore` on every path in `git_ignore_oracle.json` and walking real symlinks `packages/symlink_loop/parent_loop` and `self_loop`. Pass predicate. `35` of `35` (`100%`) decisions match live `git check-ignore`, `0` symlink loops are followed, and `2` cyclic symlinks are detected and skipped.
- [ ] **Perf.** Measure full Worktree walk duration on `.build/test-corpus/git_torture` (ms) with `GALLEY_BENCH=1 swift test -c release --filter WorktreePerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure trunk `swift test -c release` on `main` first, then compare against Spike 3 (`24.6 ms`). Fail if median walk exceeds `35 ms`, p99 exceeds `55 ms`, or ignore parity drops below `100%`.

---

## PR-07. Two-stage fuzzy file matcher and 72-hour frecency ranker

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Search/**`
- [ ] `Tests/GalleyCoreTests/Search/**`

### Change

- [ ] Implement `FuzzyIndex` storing contiguous flat `rawBytes`, `lowerBytes`, 64-bit ASCII presence bitmasks, and basename byte offsets for indexed Worktree paths.
- [ ] Implement two-stage `FuzzyRanker`: Stage 1 rejects non-matching paths via bitmask and fast subsequence scans, and Stage 2 scores survivors with affine-gap dynamic programming (path-separator, word-separator, camelCase, consecutive, and basename bonuses) plus a session-scoped 72-hour half-life exponential-decay `FrecencyTracker`.
- [ ] Add adaptive concurrency: execute on one core below `2,000` Stage 1 survivors and fan out across 4 performance cores via `DispatchQueue.concurrentPerform` at or above `2,000` survivors.

### Result you see

- [ ] Searching 35,000 repository paths returns ranked file results and match highlight byte offsets well inside the `10 ms` p99 ceiling.

### Verification

- [ ] **Unit.** Run `swift test --filter SearchTests`. Confirm empty-query frecency order, bitmask pre-filter parity against full DP, scoring tie-breaks, highlight index bounds, 72-hour decay math, and single-core versus 4-core output identity.
- [ ] **Live.** Run `swift test -c release --filter SearchLiveTests` against real `.build/test-corpus/nav_benchmark/paths_35k.txt` and `queries_labeled.json` (80 labeled queries). Pass predicate. Top-3 accuracy reaches at least `85.0%` (Spike 5 reference `90.0%`), every highlight index maps to a valid matching query byte, and Stage 1 rejects at least `90%` of non-matching paths.
- [ ] **Perf.** Measure 80-query latency (p50 and p99 ms) and index build time (ms) over 35,000 paths with `GALLEY_BENCH=1 swift test -c release --filter SearchPerfTests` (1 warmup and 5 trials of all 80 queries via `BenchRunner`). Measure trunk `swift test -c release` on `main` first, then compare against Spike 5 (`0.132 ms` p50, `2.530 ms` p99, `5.76 ms` index build). Fail if p50 exceeds `0.5 ms`, p99 exceeds `5.0 ms` (hard oracle ceiling `10.0 ms`), or index build exceeds `15.0 ms`.

---

## PR-08. Unified `CommandRegistry`, JSON keymap override loader, and cross-launch `SessionStore`

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyCore/Session/**`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyCoreTests/Session/**`

### Change

- [ ] Implement `CommandRegistry` as the single source of truth for every command in section 1.6 of the specification (default chord, `@objc` selector name, display title, category, and pure focus-context enablement rule across `.editor`, `.outline`, `.palette`, and `.emptyWorkspace`).
- [ ] Implement `KeymapOverrideLoader` reading `~/.config/galley/keymap.json` (with injectable path for tests) through Foundation `JSONDecoder`, rejecting non-`Cmd` overrides that would steal UK or German Option keys or dead keys, and returning typed diagnostics on malformed JSON without crashing.
- [ ] Implement `SessionStore` atomically reading and writing `session.json` with strictly the three persisted fields from section 1.3 of the specification: open Workspaces with active Workspace identifier, active file path per Workspace, and exact vertical scroll offset (`Double`) per persisted active file.

### Result you see

- [ ] Command definitions, JSON keymap overrides, and cross-launch session files validate strictly at disk boundaries with zero third-party parsers.

### Verification

- [ ] **Unit.** Run `swift test --filter CommandsTests` and `swift test --filter SessionTests`. Confirm all default chords, focus-context enablement rules, Option-only override rejection, invalid JSON fallback, and atomic `SessionStore` serialization (confirming frecency scores and UI overlays are excluded).
- [ ] **Live.** Run `swift test -c release --filter ConfigAndSessionLiveTests` writing real `keymap.json` and `session.json` files to a temporary directory on disk, testing valid overrides, broken JSON fallback, and stale temp-file recovery. Pass predicate. Valid overrides remap target commands, broken JSON falls back cleanly with structured warnings, and `session.json` survives repeated save-and-reload cycles without corruption.
- [ ] **Perf.** Measure cold load and parse latency for a 30-override `keymap.json` plus a 20-Workspace `session.json` with `GALLEY_BENCH=1 swift test -c release --filter ConfigSessionPerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure trunk `swift test -c release` on `main` first, then record this startup config baseline. Fail if combined p99 exceeds `1.0 ms`.

---

## PR-09. TextKit 2 live-concealing editor view, hanging gutter, atomic navigator, and Accessibility overrides

This pull request changes user-facing editing and Accessibility behavior and requires operator review before merge.

### Depends on

- [ ] `PR-02`, `PR-03`, and `PR-04` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Editor/**`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Editor/**`
- [ ] `scripts/ax-inspect.swift`

### Change

- [ ] Implement `GalleyTextView` and `GalleyEditorController` on a strict TextKit 2 stack (`NSTextContentStorage`, `NSTextLayoutManager`, and `NSTextContainer`; never access `textView.layoutManager`). Disable smart quotes, smart dashes, smart insert-delete, automatic text replacement, spelling correction, and quote-period substitution.
- [ ] Observe `NSTextView.willSwitchToNSLayoutManagerNotification` and `NSTextContentStorage.unsupportedAttributeAddedNotification` to assert `0` deliveries, and keep `NSTextLayoutManager` rendering attributes empty at all times.
- [ ] Implement `GalleyContentStorageDelegate.textContentStorage(_:textParagraphWith:)` to keep raw Markdown 1:1 in `NSTextStorage` while styling inactive concealed inline delimiters with `font: 0.01pt` and `foregroundColor: .clear` and applying semantic spans from `ConcealmentPlan`.
- [ ] Implement `GalleyLayoutFragment` and left-margin gutter drawing so `#` through `######`, `>`, and (in `.monospaceWriter`) fenced code delimiters hang in the left margin at low contrast without shifting prose.
- [ ] Implement `GalleyAtomicNavigator` wrapping `NSTextSelectionNavigation` so character arrow keys enter or skip collapsed delimiters cleanly and vertical scroll jump equals `0.00 pt` when line wrap count does not change.
- [ ] Override `accessibilityValue()`, `accessibilityString(for:)`, and `accessibilityAttributedString(for:)` on `GalleyTextView` to return rendered prose from `StrippedProseProjection` without raw Markdown markers, wire `OSSignposter` interval 1 (`edit -> parse -> layout -> frame`), and add `scripts/ax-inspect.swift` to inspect a running `Galley.app` process through `AXUIElement`.

### Result you see

- [ ] Opening a Markdown file in `Galley.app` renders live prose with hanging low-contrast `#` and `>` prefixes, reveals inline delimiters only when the caret or selection enters that inline node, hit-tests ZWJ emoji accurately, and exposes clean prose to Accessibility clients.

### Verification

- [ ] **Unit.** Run `swift test --filter EditorTests`. Confirm zero TextKit 1 switch notifications, empty rendering-attributes map, disabled automatic substitutions, symmetric arrow stepping in `GalleyAtomicNavigator`, `8` of `8` `showcase_sample.md` and `6` of `6` `hostile_unicode.md` hit-tests with `0` trapped clicks, `0.00 pt` scroll jump on same-wrap toggle, and clean prose from `NSAccessibility` overrides.
- [ ] **Live.** Build `.build/release/Galley.app`, open `.build/test-corpus/markdown/showcase_sample.md` and `hostile_unicode.md`, click into and out of bold, link, inline code, and ZWJ emoji spans, capture window PNG screenshots, and run `swift scripts/ax-inspect.swift <pid>` (fall back to in-process `NSAccessibility` inspection only if headless CI lacks TCC Accessibility permission, and note which check ran). Pass predicate. Concealed delimiters measure `<= 0.05 pt` visually, reappear on caret entry, raw `NSTextStorage` remains byte-identical, `0` TextKit 1 fallback notifications fire, and Accessibility prose omits raw `*`, `_`, backtick, and `](url)` tokens.
- [ ] **Perf.** Measure end-to-end keystroke-to-display latency (p50 and p99 ms), conceal toggle latency (p50 ms), active `NSTextLayoutFragment` count, and scroll hitch duration on `hostile_50k.md` with `GALLEY_BENCH=1 swift test -c release --filter EditorPerfTests` (1 warmup and 5 trials of 20 keystrokes and 20 toggles at line 25,000 via `BenchRunner`). Measure `SyntaxPerfTests` plus `ConcealmentPerfTests` on `main` first as the headless floor, then compare total `edit -> parse -> layout -> frame` time. Fail if typing p99 exceeds `16.0 ms` (target `<= 8.33 ms`), conceal toggle p50 exceeds `2.0 ms`, instantiated fragments exceed `3x` visible viewport lines, or any scroll hitch exceeds `16.67 ms`.
- [ ] **Operator review gate.** Operator inspects captured screenshots against `docs/evidence/ui_concealment_modes.png`, `docs/evidence/spike1_conceal_comparison.png`, and `docs/evidence/spike1_unicode_hit_test.png`, and checks interactive concealment, hanging margin, and cursor stepping feel before merge.

---

## PR-10. Worktree `FSEvents` watcher and background `NSFileCoordinator` load and atomic save

### Depends on

- [ ] `PR-02` and `PR-06` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/FileSystem/**`
- [ ] `Tests/GalleyAppTests/FileSystem/**`

### Change

- [ ] Implement `WorktreeFSEventsWatcher` with one `FSEventStreamCreate` per open Workspace (`latency = 0.15s`, `kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents`) and a bounded background queue that coalesces macOS ~30-path IPC burst chunks into deduplicated Worktree diffs and buffer reload checks.
- [ ] Implement `CoordinatedDocumentIO` running file reads and explicit atomic saves inside `NSFileCoordinator` on a background queue, delegating to `FileCodec` and `AtomicFileWriter` (`PR-02`), and pre-recording temporary file `(st_ino, sha256)` via `fstat` before `rename()` to drop self-save echoes.
- [ ] Publish typed reload outcomes (`echoIgnored`, `autoReloaded(DocumentSnapshot)`, and `conflictDetected(diskInode:diskSHA256:diskText:)`) through `BufferSyncReducer` and wire `OSSignposter` interval 2 (`FSEvents -> Worktree diff -> coordinated reload`).

### Result you see

- [ ] External writes, atomic renames, and 400-file `git checkout` bursts update Worktree snapshots and clean buffers off the main thread with O(1) file descriptors and zero self-save reload loops.

### Verification

- [ ] **Unit.** Run `swift test --filter FileSystemTests`. Confirm self-save echo suppression, clean auto-reload on atomic replace, dirty `.conflict` emission without memory overwrite, and storm-coalescer deduplication.
- [ ] **Live.** Run `swift test -c release --filter FileSystemLiveTests`, `swift test --sanitize=thread --filter FileSystemTests`, and `swift test --sanitize=address --filter FileSystemTests` against a real APFS temporary Git repository executing 50 rapid atomic saves, external edits across 200 tracked files, and a real 400-file `git checkout`. Pass predicate. `0` TSan races, `0` ASan errors, `0` spurious reload loops, `0` lost edits, `0` main-thread IO blocks, and `O(1)` open file descriptors via `lsof` (`+0` FDs per open buffer).
- [ ] **Perf.** Measure atomic-save external detection latency (p50 and p99 ms) and 400-file `git checkout` main-thread stall (ms) with `GALLEY_BENCH=1 swift test -c release --filter FileSystemPerfTests` (1 warmup and 5 trials via `BenchRunner`). Measure `CodecPerfTests` and `WorktreePerfTests` on `main` first, then compare against Spike 3 (`13.74 ms` p50, `15.03 ms` p99, `0.9` to `1.4 ms` checkout lag). Fail if atomic-save detection p50 exceeds `25 ms`, p99 exceeds `40 ms`, or main-thread checkout stall exceeds `5.0 ms`.

---

## PR-11. Editor IO wiring, clean auto-reload, and Variant A dirty-buffer banner with diff sheet

This pull request introduces the external-edit banner and diff sheet interaction and requires operator review before merge.

### Depends on

- [ ] `PR-09` and `PR-10` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Banner/**`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Tests/GalleyAppTests/Banner/**`

### Change

- [ ] Wire `CoordinatedDocumentIO` and `WorktreeFSEventsWatcher` into `GalleyEditorController` for explicit `Cmd+S` save and live external disk change handling.
- [ ] Implement silent clean-buffer reload that preserves exact vertical scroll offset and clamps UTF-16 selection safely when the disk file shrinks.
- [ ] Implement Variant A `ConflictBannerView` pinned non-blockingly at the top of the editor showing **File changed on disk** with **Reload from Disk**, **Keep My Edits**, and **View Diff** buttons.
- [ ] Implement `ConflictDiffSheet` rendering line-level unified hunks from `BufferDiff` (`PR-02`) without overwriting dirty memory or stealing editor keyboard focus when the banner appears.

### Result you see

- [ ] Clean buffers reload silently when changed on disk without jumping scroll position, and dirty buffers reveal a non-blocking top banner with working reload, keep, and diff actions while typing continues uninterrupted.

### Verification

- [ ] **Unit.** Run `swift test --filter BannerTests`. Confirm clean auto-reload scroll preservation and selection clamping, banner visibility transitions across `clean`, `dirty`, and `conflict`, and exact state outcomes for **Reload from Disk**, **Keep My Edits**, and **View Diff**.
- [ ] **Live.** Launch `.build/release/Galley.app` against a real Git repository holding all five hostile Markdown files. Open, conceal and reveal, edit and undo, and press `Cmd+S`. Next, atomically replace a clean open file on disk and confirm silent reload with unchanged `scrollY`. Next, edit a file without saving, modify it externally, keep typing without interruption, open **View Diff**, test **Keep My Edits** and **Reload from Disk**, and capture screenshots. Pass predicate. `git diff --exit-code` exits `0` after round-trip save, `0` keystrokes drop when the banner appears, `0` modal alerts block typing, and **View Diff** renders exact hunks.
- [ ] **Perf.** Measure clean auto-reload latency and conflict banner layout time on `hostile_50k.md` plus typing latency regression with `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|BannerPerfTests"` (5 interleaved trials on `main` versus branch for `EditorPerfTests`). Measure `EditorPerfTests` p50 and p99 on `main` right before `PR-11`. Fail if typing p99 regresses by more than `1.0 ms` or exceeds `16.0 ms`, or conflict banner layout exceeds `8.33 ms`.
- [ ] **Operator review gate.** Operator inspects conflict banner visuals against `docs/evidence/ui_dirty_buffer_variants.png` (Variant A), diff sheet clarity, and uninterrupted typing interaction before merge.

---

## PR-12. Switchable chrome modes (Technical IDE and Monospace Writer), sidebar, outline popover, and status strip

This pull request defines the primary visual layouts and live view-mode switching and requires operator review before merge.

### Depends on

- [ ] `PR-06` and `PR-11` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Chrome/**`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Chrome/**`

### Change

- [ ] Implement `MainWindowController` driven by `EditorChromeMode` with automatic startup mode selection (`.technicalIDE` when opening a Workspace folder and `.monospaceWriter` when opening a standalone single Markdown file).
- [ ] Implement **Technical IDE** chrome: SF Pro UI and prose paired with SF Mono code spans and styled fenced code blocks, a persistent compact `NSSplitView` left sidebar (`WorktreeSidebarView` file tree and `DocumentSymbolsView` heading outline), a top `PathBreadcrumbBar`, a narrow line-and-marker gutter, and a bottom `StatusStripView` (encoding, line ending style, syntax mode, cursor line and column, word count, and dirty indicator).
- [ ] Implement **Monospace Writer** chrome: an SF Mono prose column with `#`, `>`, and code fences hanging in the left margin gutter, minimal borderless titlebar chrome, no persistent sidebar, no bottom status strip, and a toggleable floating translucent `NSVisualEffectView` outline popover (`Cmd+Shift+\`).
- [ ] Implement live **Toggle View Mode** (`Cmd+Shift+M`) switching immediately between both modes while preserving exact `scrollY`, UTF-16 selection, dirty flag, and undo stack, and display the dirty indicator in the titlebar in both modes.

### Result you see

- [ ] Opening a folder launches Technical IDE mode, opening a single file launches Monospace Writer mode, and toggling view mode or outline updates chrome immediately without losing scroll position, selection, or undo history.

### Verification

- [ ] **Unit.** Run `swift test --filter ChromeTests`. Confirm startup mode selection for folders versus standalone files, status strip formatting (encoding, `CRLF` versus `LF` versus mixed, cursor coordinates, word count, dirty indicator), sidebar file open and outline heading jump, and exact preservation of `scrollY`, selection, dirty state, and `UndoManager` across 20 mode toggles.
- [ ] **Live.** Launch `.build/release/Galley.app` once on `.build/test-corpus/git_torture` (Technical IDE) and once on `.build/test-corpus/markdown/showcase_sample.md` (Monospace Writer). Navigate via sidebar and outline, toggle `Cmd+Shift+\`, make an unsaved edit at line 200, toggle `Cmd+Shift+M` twice, press `Cmd+Z`, and capture PNG screenshots of Technical IDE, Monospace Writer, and the floating outline popover. Pass predicate. Screenshots match locked typography and chrome layout, `scrollY` delta equals `0.00 pt`, selection stays identical, and `Cmd+Z` undoes the pre-toggle edit.
- [ ] **Perf.** Measure live `Cmd+Shift+M` mode-toggle latency on `hostile_50k.md` (p50 and p99 ms) and `EditorPerfTests` typing regression with `GALLEY_BENCH=1 swift test -c release --filter "ChromePerfTests|EditorPerfTests"` (5 interleaved trials on `main` versus branch for typing). Measure `EditorPerfTests` p50 and p99 on `main` right before `PR-12`. Fail if mode toggle p99 exceeds `16.0 ms` (target `<= 8.33 ms`), typing p99 regresses by more than `1.0 ms` or exceeds `16.0 ms`, or TextKit 1 fallback notifications exceed `0`.
- [ ] **Operator review gate.** Operator reviews Technical IDE, Monospace Writer, and floating outline popover screenshots against `docs/evidence/ui_chrome_ide.png` and `docs/evidence/ui_chrome_mono.png`, plus live mode-toggle feel before merge.

---

## PR-13. Single-window Workspace coordinator, warm TextKit 2 LRU pool, teardown hygiene, and session restore

This pull request changes multi-Workspace switching and cross-launch session restore and requires operator review before merge.

### Depends on

- [ ] `PR-08` and `PR-12` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Workspace/**`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Workspace/**`

### Change

- [ ] Implement `WorkspaceCoordinator` to switch between open Workspaces and standalone single-file sessions inside the single main window via `Cmd+1` through `Cmd+9`, `Cmd+Shift+[`, and `Cmd+Shift+]`.
- [ ] Implement `WarmWorkspaceCache` retaining live TextKit 2 stacks in an LRU pool capped at 6 to 8 Workspaces and dehydrating evicted Workspaces to hot `UTF8GapBuffer`, symbol snapshot, workspace-owned `UndoManager` controller, and `(scrollY, selectionUTF16Range)`.
- [ ] Apply the macOS 27.2.1 teardown hygiene from section 2.5 of the specification on every eviction and close: clear `textStorage`, call `removeTextLayoutManager`, nil `textContainer` and `documentView`, and pool empty `NSTextView` shells to prevent AppKit `rc=3` retention leaks.
- [ ] Restore deep-line scroll positions via `window.layoutIfNeeded()`, `ensureLayout`, `scrollRangeToVisible`, and exact `savedScrollY` pinning. Wire `SessionStore` (`PR-08`) to persist only open Workspaces, active Workspace, active file per Workspace, and exact vertical scroll offset across launches, and wire `OSSignposter` interval 4 (`Workspace switch -> first interactive frame`).

### Result you see

- [ ] Switching among open Workspaces and standalone files in one window completes within one 120 Hz frame with isolated undo stacks, flat memory footprint, constant file descriptors, and exact relaunch restoration.

### Verification

- [ ] **Unit.** Run `swift test --filter WorkspaceTests`. Confirm LRU hits and evictions (6 warm cap, 7th and 8th dehydrate and rehydrate), isolated per-Workspace `UndoManager` stacks, empty shell recycling, and `SessionStore` restore filtering.
- [ ] **Live.** Launch `.build/release/Galley.app` opening 8 real Workspaces (each containing a copy of `hostile_50k.md` scrolled deep with distinct unsaved edits), run 50 rapid switches across 6 warm Workspaces plus 10 eviction-rehydration cycles across Workspaces 7 and 8, then quit and relaunch `Galley.app`. Pass predicate. Every switch restores `scrollY` within `0.5 pt`, exact UTF-16 selection, and isolated undo history; relaunch restores open Workspaces, active Workspace, active file per Workspace, and exact scroll offsets while transient overlays start closed.
- [ ] **Perf.** Measure warm switch latency (p50 and p99 ms), evicted rehydration latency (ms), `phys_footprint` MiB delta across 50 switches plus 10 evictions, and open FD delta with `GALLEY_BENCH=1 swift test -c release --filter WorkspacePerfTests` (5 trials of 50 switches via `BenchRunner` sampling `task_vm_info.phys_footprint` and `/dev/fd`). Measure single-Workspace steady-state `phys_footprint` and FD count on `main` first, then compare against Spike 4 (`0.66 ms` p50, `1.02 ms` p99). Fail if warm switch p99 exceeds `8.33 ms` (hard oracle ceiling `50 ms`), rehydration exceeds `50 ms`, `phys_footprint` drifts above `15 MiB` after warmup, or FD count grows.
- [ ] **Operator review gate.** Operator verifies Workspace switching feel and quit-and-relaunch restoration before merge.

---

## PR-14. Hybrid AppKit keymap dispatch, dynamic `NSMenu`, clipboard actions, and international and IME safety

This pull request sets the native menu bar, shortcuts, clipboard output, and keyboard input routing and requires operator review before merge.

### Depends on

- [ ] `PR-05`, `PR-08`, and `PR-13` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Input/**`

### Change

- [ ] Implement `MainMenuBuilder` to generate dynamic AppKit `NSMenu` items from `CommandRegistry` merged with `~/.config/galley/keymap.json` (`PR-08`), binding all `Cmd`-modified chords to `@objc` responder actions with native menu-bar flashing and `NSUserInterfaceValidations`.
- [ ] Enforce Option C input routing from section 2.7 of the specification: route non-`Cmd` key events untouched through `NSTextInputContext` (protecting UK Option+3 `#`, German Option+5 `[`, Option+7 `|`, Option+Shift+7 `\`, dead keys such as Option+e followed by `e`, and Escape, Return, and arrows during active CJK IME `hasMarkedText()`), and guard mutating or copy `Cmd` shortcuts with `!hasMarkedText()`.
- [ ] Implement responder-chain clipboard actions on `GalleyTextView` backed by `ClipboardFormatter` (`PR-05`): `copyMarkdown:` (`Cmd+C` writing `public.utf8-plain-text`), `copyRenderedRichText:` (`Cmd+Shift+C` writing `public.html`, `public.rtf`, and stripped `public.utf8-plain-text` to `NSPasteboard`), and `copyPathAndHeadingReference:` (`Cmd+Shift+Opt+C`).

### Result you see

- [ ] Native menus flash when shortcuts fire, JSON keymap overrides update shortcuts at launch, all three copy actions populate exact macOS pasteboard formats, and international Option keys, dead keys, and CJK IME composition stay unbroken.

### Verification

- [ ] **Unit.** Run `swift test --filter InputTests`. Confirm all `15` of `15` Spike 6 international, dead-key, and CJK IME test cases, `validateUserInterfaceItem(_:)` gating across focus states, and all three pasteboard writers.
- [ ] **Live.** Launch `.build/release/Galley.app` with a temporary `keymap.json` override, drive real `NSEvent` key equivalents and `NSTextInputContext` sequences, invoke `Cmd+C`, `Cmd+Shift+C`, and `Cmd+Shift+Opt+C` below a heading, above all headings, and outside a Worktree, and inspect `NSPasteboard.general` directly. Pass predicate. `15` of `15` keyboard and IME cases pass with `0` stolen keys, the overridden menu shortcut displays and triggers the remapped action, and `NSPasteboard.general` holds exact raw Markdown, valid HTML, RTF, and stripped prose, and exact `docs/arch.md#layout` references.
- [ ] **Perf.** Measure key-event dispatch plus `validateUserInterfaceItem` latency (p99 ms) and live `Cmd+Shift+C` pasteboard write latency on a 1,000-line selection (p99 ms) with `GALLEY_BENCH=1 swift test -c release --filter "InputPerfTests|EditorPerfTests"` (5 interleaved trials on `main` versus branch for typing). Measure `EditorPerfTests` and `ClipboardPerfTests` on `main` right before `PR-14`. Fail if key dispatch p99 exceeds `0.25 ms`, `Cmd+Shift+C` p99 exceeds `15.0 ms`, or typing p99 regresses by more than `0.5 ms`.
- [ ] **Operator review gate.** Operator inspects menu organization, pastes rich text into Notes or TextEdit, and spot-checks international or IME typing before merge.

---

## PR-15. Quick Switcher (`Cmd+T`) and Command Palette (`Cmd+Shift+P`) with responder-chain parity

This pull request adds Quick Switcher and Command Palette UI panels and requires operator review before merge.

### Depends on

- [ ] `PR-07` and `PR-14` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Panels/**`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Implement `QuickSwitcherPanel` (`Cmd+T`) as a floating `NSPanel` backed by `FuzzyIndex`, `FuzzyRanker`, and session `FrecencyTracker` (`PR-07`) over the active Workspace `WorktreeSnapshot`, displaying match highlights and repo-relative paths and wiring `OSSignposter` interval 3 (`Cmd+T query -> filter -> rank`).
- [ ] Implement `CommandPalettePanel` (`Cmd+Shift+P`) querying the same `CommandRegistry` through `NSApp.target(forAction:to:from:)` and `validateUserInterfaceItem(_:)` to guarantee `100%` parity with `NSMenu` and keyboard shortcuts across `.editor`, `.outline`, `.palette`, and `.emptyWorkspace` focus states.
- [ ] Restore exact prior responder focus and clear transient query text whenever either panel closes or executes a command.

### Result you see

- [ ] `Cmd+T` finds and opens files across 35,000-path repositories within milliseconds with frecency promotion, and `Cmd+Shift+P` matches the enabled state of every macOS menu item across every focus context.

### Verification

- [ ] **Unit.** Run `swift test --filter PanelsTests`. Confirm `35` of `35` (`100%`) validation parity between `NSMenu` and `CommandPalettePanel` across all four focus states, Quick Switcher highlight ranges, frecency promotion after open, and focus restoration on Escape.
- [ ] **Live.** Launch `.build/release/Galley.app` on a 35,000-path synthetic Workspace, open `Cmd+T`, type queries, open a selected file, reopen `Cmd+T` to confirm frecency promotion, then open `Cmd+Shift+P` across editor, outline, palette, and empty-workspace focus states to execute **Toggle View Mode**, **Save**, and **Copy Path and Heading Reference**, capturing panel screenshots. Pass predicate. `35` of `35` (`100%`) commands match `NSMenu` enablement, the selected file opens in the editor, and repeat `Cmd+T` ranks that file higher via frecency.
- [ ] **Perf.** Measure end-to-end `Cmd+T` query to ranked table update latency (p50 and p99 ms) on 35,000 paths with `GALLEY_BENCH=1 swift test -c release --filter PanelsPerfTests` (1 warmup and 5 trials of all 80 queries driving the live `QuickSwitcherPanel` model and table reload). Measure `SearchPerfTests` on `main` right before `PR-15` to isolate panel overhead above `GalleyCore`. Fail if end-to-end p50 exceeds `2.0 ms` or p99 exceeds `10.0 ms` (Oracle 5 ceiling).
- [ ] **Operator review gate.** Operator inspects Quick Switcher and Command Palette screenshots against `docs/evidence/ui_switcher_palette.png`, plus contrast and keyboard responsiveness before merge.

---

## PR-16. End-to-end six-oracle acceptance runner, `xctrace` Instruments audit, and TSan and ASan CI gate

This pull request gates final v1 release sign-off and requires operator review before merge.

### Depends on

- [ ] `PR-15` merged to `main`.

### Files

- [ ] `scripts/verify-oracles.sh`
- [ ] `scripts/xctrace-audit.sh`
- [ ] `Tests/GalleyAppTests/Oracles/**`
- [ ] `.github/workflows/ci.yml`
- [ ] `docs/PLAN.md` (delete once all six oracles pass)

### Change

- [ ] Implement `scripts/verify-oracles.sh` to build Release `Galley.app`, execute all six non-negotiable acceptance oracles from section 3 of the specification, and emit a structured JSON summary at `.build/oracle-report.json`.
- [ ] Implement `scripts/xctrace-audit.sh` to record a live `xctrace` Instruments trace (`Time Profiler`, `os_signpost`, and hitches) against Release `Galley.app` over `hostile_50k.md`, 35,000-path Quick Switcher queries, and 50 Workspace switches, exporting and asserting all four `OSSignposter` intervals.
- [ ] Add `Tests/GalleyAppTests/Oracles/**` covering full cross-subsystem flows (opening hostile files, concealing and revealing, editing and undoing, switching Workspaces, toggling chrome modes, and saving for Oracle 1), add TSan, ASan, and oracle runner jobs to `.github/workflows/ci.yml`, and delete `docs/PLAN.md` while retaining `docs/SPEC.md`.

### Result you see

- [ ] Running `./scripts/verify-oracles.sh` executes every acceptance oracle, real `xctrace` trace audit, and sanitizer torture test against Release `Galley.app`, outputs one auditable pass-or-fail report, and leaves `docs/` holding only the permanent specification.

### Verification

- [ ] **Unit.** Run `swift test --filter OraclesTests`. Confirm every cross-subsystem acceptance test passes with `0` skipped assertions.
- [ ] **Live.** Run `./scripts/verify-oracles.sh` end-to-end against Release `.build/release/Galley.app` (including `./scripts/xctrace-audit.sh` and `swift scripts/ax-inspect.swift`). Pass predicate. `.build/oracle-report.json` reports `PASS` for all six oracles (`git diff --exit-code` across all five hostile files, `0` of `10,000` CST mismatches, `0` TextKit 1 fallbacks, `100%` `git check-ignore` parity, `0` TSan and ASan errors, `>= 85%` Top-3 accuracy, `15` of `15` keyboard and IME checks, and `35` of `35` command parity checks).
- [ ] **Perf.** Measure all four `OSSignposter` intervals in real `xctrace` plus scroll hitches, `phys_footprint` stability, and `lsof` FD counts via `./scripts/xctrace-audit.sh` (5 trial sweeps across `hostile_50k.md`, 35,000 paths, and 50 switches over 6 Workspaces). Measure trunk `PR-15` per-PR Release probes first and compare them against live `xctrace` traces. Fail if `hostile_50k.md` keystroke p99 exceeds `16.0 ms` (target `<= 8.33 ms`), any scroll hitch exceeds `16.67 ms`, same-wrap scroll jump differs from `0.00 pt`, 35k switcher p99 exceeds `10.0 ms`, any Workspace switch exceeds `50 ms` (warm target `<= 8.33 ms`), `phys_footprint` drifts above `15 MiB`, or open FD count grows.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, the `xctrace` summary, and final screenshots, and performs an optional live VoiceOver and physical keyboard spot-check before approving v1 release.

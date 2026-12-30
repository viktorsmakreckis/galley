# Galley v1.3 implementation plan

This plan turns [docs/v1.3/SPEC.md](SPEC.md) into 23 small, verifiable pull requests for `viktorsmakreckis/galley` on branch `main`, starting from commit `d21c0a0` (`v1.2.2`). Pull requests `PR-01` through `PR-22` cover sections 1.1 through 1.12 of the specification. One release gate pull request (`PR-23R`) locks `docs/v1.3/SPEC.md`, verifies all v1 through v1.3 acceptance oracles on Release `Galley.app`, and deletes this plan file.

Do not write production code from this plan until the operator approves execution.

## What changes

Galley v1.3 makes the editor behave like a familiar Mac app while keeping `GalleyCore` free of AppKit, preserving lossless Markdown files on disk, and meeting every v1 through v1.2 speed and TextKit 2 invariant.

- **Text size and line width (1.1).** `GalleyEditorTheme` scales fonts, list steps, ornaments, gutters, and table layout caches across 11 to 28 pt (`Cmd++`, `Cmd+=`, `Cmd+-`, `Cmd+0`), stored app-wide in `UserDefaults`. **View > Limit Line Width** caps lines at roughly 90 characters at the current size in both Technical IDE and Monospace Writer modes and starts enabled.
- **Spelling, Speech, and Transformations (1.2).** The **Edit** menu gains **Spelling and Grammar**, **Speech**, and **Transformations**. Continuous spell checking persists app-wide in `UserDefaults`, starts off, keeps automatic correction disabled, and excludes code, links, bare web addresses, and frontmatter using ranges from `ConcealmentPlan`. This updates the locked rendering-attributes rule so Galley still adds none while AppKit may add its spelling attributes.
- **Standard Mac menus and keymap file (1.3).** Galley adds **Window** (with full screen), **Help** (with search, release notes, and issue reporting with zero document data or network requests), **Services**, **File > Open Recent**, **File > Revert to Saved**, **Show in Finder**, **Copy Path**, `Cmd+Click` folder path menus on the titlebar, and **Help > Open Keyboard Shortcuts File** with JSONC comments, reserved system shortcuts, and one launch alert on mistakes. `README.md` documents updates and crash report locations.
- **Opening files everywhere (1.4).** One `open(_ urls:)` entry point handles Finder, Dock drops, multi-select open panels, startup arguments, and drops on the editor. `Resources/Info.plist` registers plain text and folders as `Alternate`. The `galley` CLI creates missing files when their parent folder exists, accepts multiple paths, and reads stdin via `galley -`. The initial document starts empty with a drawn gray hint that never enters `NSTextStorage`.
- **Persistence and Workspaces in Quick Switcher (1.5).** `SessionSnapshot` remembers window frame, sidebar width, files and outline split position, and per-Workspace view mode and outline visibility. This updates the locked v1 section 1.3 persistence list. `Cmd+T` finds open Workspaces and puts them first on an empty query in most-recent order, omitting the active file so `Cmd+T` and Return jump back to the previous file.
- **Stable file tree and file operations (1.6).** `WorktreeSidebarView` preserves scroll offset, selection, and closed folders on external updates, stores open folders per Workspace, scrolls to the active file only when it changes, truncates long names in the middle with full-name tooltips, and sorts naturally (`chapter 2` before `chapter 10`). Upward `.git` discovery supplies ancestor ignore rules and branch names for subfolders inside a repository. A draggable split separates files and outline. Context menus and drag-to-folder support non-overwriting file operations and Move to Trash while keeping open-file edits and Undo intact on rename.
- **Quick Switcher and outline keyboard navigation (1.7).** `FuzzyIndex` and `FuzzyRanker` support space-separated multi-word out-of-order queries, NFC and NFD Unicode accent matching, Markdown tie-breaking, and hidden-file filtering while staying at or above 85% Top-3 accuracy and at or below 10 ms p99 across 35,000 paths. `#` after `Cmd+T` lists and jumps to open-document headings. Arrow keys in the sidebar and floating outline preview headings live, Return focuses the editor, and Esc returns to the starting place.
- **Links, images, and history (1.8).** `BareAddressScanner` in `GalleyCore` implements GFM section 6.9 bare web addresses for styling, click, and rich copy. An explicit allowlist opens pictures, PDFs, audio, and video in their default apps, opens text in Galley, and shows folders, bundles, and unknown types in Finder so links never execute programs or scripts. Anchors support `#L10`, `#top`, `<a name>`, and `id`. Standalone images show muted text with a picture symbol and open on `Cmd+Click`. One-word footnotes (`[^1]: word`) are already fixed on trunk (`LinkReferenceDefinitionIndex.swift:142`) and receive regression coverage. `NavigationHistory` in `GalleyCore` powers per-Workspace Back (`Cmd+[`) and Forward (`Cmd+]`).
- **Find improvements (1.9).** Closing Find stays at the match while Back returns to the start (replacing `testEscapeReturnsToTheExactPlace`). Whole Word treats `_` as word-joining only between letters or digits so `_draft_` matches. Accents match across NFC and NFD forms. Visible-prose search finds `Click **Save** now` from `Click Save now`, and Replace All skips matches crossing a hidden mark and reports how many it skipped.
- **List alignment and marker-aware keys (1.10).** `ConcealmentPlan` records hidden structural indentation on list items and continuation lines so every line of an item aligns to the same `x` within 0.5 pt across spaces, tabs, wrapping, bullets, numbers, and tasks while preserving indented code shape. `Cmd+Left` stops behind markers before moving to line start, Backspace removes a whole marker or one `>`, `Option+Delete` cleans up trailing inline style marks, and typing `*`, `` ` ``, `(`, or `[` over a selection wraps it.
- **Accessibility and contrast (1.11).** All small text reaches at least 4.5:1 contrast in Light and Dark, and Increase Contrast supplies a stronger palette including `#` and `>` marks (which remain quiet by default). Every text, range, line, frame, point, and selection accessibility method on `GalleyTextView` maps through `StrippedProseProjection` in both directions (updating v1 section 2.2), supports word-diff writes that preserve hidden marks, holds prose still for non-empty selections, exposes table word frames, keeps `[ ]` and `[x]` task states, provides heading, link, and table rotors, and exposes real attributes. Quick Switcher and Command Palette share focus with their lists, and Find match counts and conflict banners announce changes.
- **Rich copy tables (1.12).** **Copy Rendered Rich Text** emits HTML tables with inline borders and column alignment and real RTF table rows (`\trowd`, `\cellx`, `\intbl`, `\cell`, `\row`).

All exclusions in section 4 of [docs/v1.3/SPEC.md](SPEC.md) stay out of scope. Several open files per Workspace, folder search, change marks, drawn images, code syntax colors, callouts, table editing, printing, settings windows, tabs, font pickers, and update checkers do not enter any pull request here.

## Settled empirical checks

Two throwaway Swift checks ran against macOS 27.2.1 (Apple M5, Swift 6.4) before writing this plan:

- **TextKit 2 continuous spell checking.** Running `NSTextView` with `isContinuousSpellCheckingEnabled = true` and `enabledTextCheckingTypes = 0` triggered `textView(_:didCheckTextIn:types:options:results:orthography:wordCount:)` and filtered excluded ranges without enabling smart quotes, dashes, links, or auto-correction. AppKit added four rendering attribute keys: `NSSpellingState`, `NSAccessibilitySpellingState`, `NSTextChecked`, and `NSTextEdited`. Calling `NSTextStorage.edited(.editedAttributes, ...)` did not clear those attributes and did not re-trigger spell checking.
- **RTF table round-trip.** Feeding `\trowd\trgaph108` rows with `\clbrdr*` borders, `\cellx` column edges, `\pard\plain\intbl` plus `\ql`, `\qc`, or `\qr` alignment, `\cell`, and `\row` into `NSAttributedString(rtf:documentAttributes:)` decoded all 6 `NSTextTableBlock` cells with exact row and column indices, `0.75 pt` borders, and left, center, and right alignment intact.

## Measured trunk baselines

All micro and subsystem baselines below were measured directly on trunk commit `d21c0a0` using `GALLEY_BENCH=1 swift test -c release --filter "PerfTests"` on macOS 27.2.1 (Build `26B131`, Apple M5 10-core, Swift 6.4). `GalleyCoreTests` ran cleanly with zero failures (21 of 21 tests passed, load average 2.77). `ChromePerfTests`, `EditorPerfTests`, and `WorkspacePerfTests` were re-measured standalone on `d21c0a0` (load average 3.44 to 4.28) to isolate AppKit timings from concurrent subagent work. Before merging any PR that touches a timed path, re-run its probe on the PR base commit on the same quiet Mac and compare base against head.

| Probe | Trials | Trunk median | Trunk p99 | Trunk max | Fail threshold |
| --- | --- | --- | --- | --- | --- |
| `EditorPerfTests` typing `hostile_50k` line 25k | 100 | 3.428 ms | 7.114 ms | 7.379 ms | p99 above 16.0 ms |
| `EditorPerfTests` typing with Find highlights | 100 | 3.868 ms | 8.627 ms | 9.528 ms | p99 above 16.0 ms |
| `EditorPerfTests` conceal toggle `hostile_50k` | 100 | 1.185 ms | 4.267 ms | 8.942 ms | median above 2.0 ms |
| `EditorPerfTests` scroll step `hostile_50k` | 300 | 2.503 ms | 14.574 ms | 14.999 ms | any hitch above 16.67 ms |
| `EditorPerfTests` scroll with Find highlights | 300 | 2.321 ms | 12.059 ms | 16.571 ms | any hitch above 16.67 ms |
| `EditorPerfTests` Find refresh 221,881 matches | 5 | 6.233 ms | 6.390 ms | 6.395 ms | p99 above 10.0 ms |
| `EditorPerfTests` Replace All 16,865 matches | 5 | 389.703 ms | 395.070 ms | 395.250 ms | p99 above 600.0 ms |
| `ChromePerfTests` IDE typing `hostile_50k` | 100 | 3.721 ms | 7.155 ms | 9.882 ms | p99 above 16.0 ms |
| `ChromePerfTests` live Light and Dark switch | 50 | 8.902 ms | 12.826 ms | 12.954 ms | p99 above 16.0 ms |
| `ChromePerfTests` IDE and Mono mode toggle (see note 1) | 50 | 15.981 ms | 22.677 ms | 23.936 ms | p99 regression over base |
| `BannerPerfTests` clean auto-reload `hostile_50k` | 5 | 605.504 ms | 613.144 ms | 613.197 ms | p99 above 850.0 ms |
| `BannerPerfTests` conflict banner show and layout | 5 | 1.076 ms | 1.410 ms | 1.417 ms | p99 above 5.0 ms |
| `InputPerfTests` key dispatch and validate per event | 8,400 | 0.002 ms | 0.003 ms | 0.054 ms | p99 above 0.5 ms |
| `InputPerfTests` `Cmd+Shift+C` pasteboard 1,000 lines | 5 | 1.980 ms | 2.699 ms | 2.727 ms | p99 above 10.0 ms |
| `PanelsPerfTests` Quick Switcher `updateQuery` 35k | 400 | 0.766 ms | 2.151 ms | 2.549 ms | p99 above 10.0 ms |
| `WorkspacePerfTests` 6 warm switches per switch (see note 2) | 250 | 6.626 ms | 11.755 ms | 12.488 ms | max above 50.0 ms, drift above 15 MiB, FD delta above 0 |
| `WorkspacePerfTests` eviction rehydration `hostile_50k` | 10 | 28.683 ms | 35.942 ms | 36.400 ms | max above 50.0 ms |
| `WorkspacePerfTests` new, Save As, close 200 cycles | 200 | 33.740 ms | 43.881 ms | 59.492 ms | footprint drift above 15 MiB or FD delta above 0 |
| `FileSystemPerfTests` atomic save external detection | 5 | 11.664 ms | 13.024 ms | 13.057 ms | p99 above 40.0 ms |
| `FileSystemPerfTests` 400-file `git checkout` stall | 5 | 0.316 ms | 0.855 ms | 0.869 ms | max stall above 16.0 ms |
| `ClipboardPerfTests` rich text 1,000-line slice | 5 | 1.620 ms | 1.739 ms | 1.740 ms | p99 above 10.0 ms |
| `ConcealmentPerfTests` 100-line viewport per move | 1,000 | 0.042 ms | 0.066 ms | 0.101 ms | p99 above 0.5 ms |
| `ConfigSessionPerfTests` cold keymap and session load | 5 | 0.158 ms | 0.187 ms | 0.188 ms | p99 above 2.0 ms |
| `DocumentSearchPerfTests` plain common word 50k | 5 | 0.759 ms | 0.793 ms | 0.795 ms | p99 above 10.0 ms |
| `DocumentSearchPerfTests` whole word common 50k | 5 | 3.119 ms | 3.286 ms | 3.291 ms | p99 above 10.0 ms |
| `DocumentSearchPerfTests` hidden matches per key | 5 | 0.296 ms | 0.327 ms | 0.328 ms | p99 above 5.0 ms |
| `DocumentSearchPerfTests` hidden matches after edit | 5 | 14.251 ms | 14.318 ms | 14.319 ms | p99 above 50.0 ms |
| `EditingPerfTests` Enter on `hostile_50k` | 5,645 | 0.007 ms | 0.017 ms | 0.075 ms | p99 above 1.0 ms |
| `LinksPerfTests` reference lookup cold | 10,000 | 0.011 ms | 0.018 ms | 0.080 ms | p99 above 1.0 ms |
| `SearchPerfTests` `FuzzyIndex` init 35k paths | 5 | 3.256 ms | 3.304 ms | 3.305 ms | p99 above 15.0 ms |
| `SearchPerfTests` `FuzzyRanker` adaptive 80q x 35k | 400 | 0.312 ms | 1.937 ms | 2.179 ms | p99 above 10.0 ms, Top-3 below 85% (trunk 91.2%) |
| `SyntaxPerfTests` `DualGrammarEngine` steady edit | 500 | 1.702 ms | 2.403 ms | 3.037 ms | p99 above 6.0 ms |
| `WorktreePerfTests` `git_torture` full walk | 5 | 1.402 ms | 3.843 ms | 3.943 ms | p99 above 15.0 ms |

Notes on trunk `d21c0a0` measurements at load average 3.44 to 4.28:
1. `ChromePerfTests.testHostile50kLine25000ModeTogglePerformance` already exceeds its 16.0 ms p99 assertion on trunk (`22.677 ms`, split as `restoreScroll=5.179/5.455 ms` and `commit=8.950/15.661 ms`). PRs touching mode toggle or layout must measure against the base commit on a quiet Mac and introduce zero regression.
2. `WorkspacePerfTests` warm switch already exceeds its 8.33 ms p99 assertion on trunk (`p50=6.626 ms`, `p99=11.755 ms`, `max=12.488 ms`) while staying well inside the 50.0 ms acceptance oracle (`physFootprint drift=-25.78 MiB`, `openFDs delta=0`).

## PR landing order

| PR | What it builds | Spec section | Size | Depends on | Review gate |
| --- | --- | --- | --- | --- | --- |
| `PR-01` | Text size scaling (`11` to `28 pt`) across theme, tables, ornaments, and gutter | 1.1 | M | `main` | Yes |
| `PR-02` | 90-character line width limit in both view modes (`View > Limit Line Width`) | 1.1 | S | `PR-01` | Yes |
| `PR-03` | Unified `open(_ urls:)`, editor file drops, Dock types, and empty start hint | 1.4 | M | `PR-02` | Yes |
| `PR-04` | `galley` CLI multi-file open, create-new file, and `galley -` stdin | 1.4 | S | `PR-03` | Yes |
| `PR-05` | Standard Mac menus, full screen, Open Recent, Revert to Saved, Show in Finder, Copy Path, titlebar path menu, and README updates | 1.3 | M | `PR-04` | Yes |
| `PR-06` | `keymap.json` generator, JSONC comments, reserved system shortcuts, and single launch alert | 1.3 | S | `PR-05` | Yes |
| `PR-07` | `BareAddressScanner` (GFM 6.9), link target allowlist, line and HTML anchors, and image link appearance | 1.8 | M | `PR-02`, `PR-05` | Yes |
| `PR-08` | `NavigationHistory` in `GalleyCore` and per-Workspace Back and Forward (`Cmd+[`, `Cmd+]`) | 1.8 | M | `PR-06`, `PR-07` | Yes |
| `PR-09` | Spelling, Speech, and Transformations menus, persistence, exclusions, and updated rendering-attributes rule | 1.2 | M | `PR-08` | Yes |
| `PR-10` | Closing Find stays at the match, Whole Word `_draft_`, and NFC and NFD accent matching | 1.9 | M | `PR-08` | Yes |
| `PR-11` | Visible-prose Find and Replace All skipping hidden-mark crossings with skipped count | 1.9 | M | `PR-10` | Yes |
| `PR-12` | Draggable files and outline split plus persisted window frame, sidebar width, split position, and per-Workspace mode and outline visibility | 1.5, 1.6 | M | `PR-05` | Yes |
| `PR-13` | Upward `.git` discovery, natural Finder sort, middle truncation with tooltips, per-Workspace open folders, tree state preservation, and scroll-to-open-file | 1.6 | M | `PR-12` | Yes |
| `PR-14` | Sidebar context menu and drag-to-folder file operations with non-overwriting rebind and Trash | 1.6 | M | `PR-08`, `PR-13` | Yes |
| `PR-15` | Multi-word out-of-order and accent-aware `FuzzyIndex` and `FuzzyRanker`, Markdown tie-breaker, hidden-file filter, and spaced benchmark queries | 1.7 | M | `main` | No |
| `PR-16` | `Cmd+T` open Workspaces, `#` heading switcher, and keyboard outline preview, commit, and cancel | 1.5, 1.7 | M | `PR-08`, `PR-15` | Yes |
| `PR-17` | List alignment via hidden structural indentation in `ConcealmentPlan` and enclosing item metrics | 1.10 | M | `PR-01`, `PR-07` | Yes |
| `PR-18` | Marker-aware `Cmd+Left`, Backspace, `Option+Delete`, and selection wrapping (`*`, `` ` ``, `(`, `[`) | 1.10 | M | `PR-09` | Yes |
| `PR-19` | Rich copy HTML table borders and alignment and real RTF table rows | 1.12 | S | `PR-07` | Yes |
| `PR-20` | WCAG 4.5:1 small-text contrast and Increase Contrast palettes with exhaustive pair test | 1.11 | M | `PR-01`, `PR-07` | Yes |
| `PR-21` | Full `StrippedProseProjection` editor accessibility, caret-only reveal, task states, table word frames, word-diff writes, attributes, rotors, and `ax-inspect.swift` | 1.11 | L | `PR-09`, `PR-17`, `PR-18`, `PR-20` | Yes |
| `PR-22` | Shared focus in Quick Switcher and Command Palette plus Find and Conflict banner announcements | 1.11 | S | `PR-11`, `PR-16`, `PR-21` | Yes |
| `PR-23R` | v1.3 acceptance oracle gate, `V13OraclesTests`, `verify-oracles.sh`, lock SPEC, and delete PLAN | 3 | M | `PR-01`..`PR-22` | Yes |

## Dependency graph and file ownership

Two branches start immediately from trunk `main` (`d21c0a0`) with disjoint `Sources/` files:

- **Main UI and editor spine from `main`.** `PR-01` through `PR-08` land in order, one after another.
- **Independent search branch from `main`.** `PR-15` touches only `Sources/GalleyCore/Search/Fuzzy*.swift`, `Sources/GalleyApp/Panels/WorkspaceFuzzySearchStore.swift`, `scripts/generate-corpus.py`, and search tests, so it can build and merge in parallel with `PR-01` through `PR-08`.

After `PR-05`, `PR-07`, and `PR-08` land, work fans out across parallel tracks while keeping shared files serialized:

```text
main (d21c0a0)
├── PR-15 (FuzzyIndex/Ranker, corpus) ────────────────────────────────────┐
└── PR-01 (Text size scaling)                                             │
    └── PR-02 (90-char line width limit)                                  │
        └── PR-03 (open(_ urls:), drops, Dock types, empty start hint)    │
            └── PR-04 (galley CLI create/multi/stdin)                     │
                └── PR-05 (Standard Mac menus, full screen, titlebar)     │
                    ├── PR-12 (Draggable split + window/session persist)  │
                    │   └── PR-13 (Upward .git, natural sort, tree keep)  │
                    │       └── PR-14 (Context menu + drag-to-folder) ◄───┤ (also waits on PR-08)
                    └── PR-06 (keymap.json comments, system chords)       │
                        └── PR-07 (Bare URLs, link policy, anchors, img)  │ (also waits on PR-02, PR-05)
                            ├── PR-19 (Rich copy HTML/RTF tables)         │
                            ├── PR-17 (List alignment in ConcealmentPlan) │
                            ├── PR-20 (Contrast 4.5 + Increase Contrast)  │
                            └── PR-08 (NavigationHistory, Cmd+[/]) ───────┤
                                ├── PR-09 (Spelling, Speech, Transform)   │
                                │   └── PR-18 (Cmd+Left, BS, Opt+Del,wrap)│
                                │       └── PR-21 (Editor AX + rotors) ◄──┤ (waits on PR-09, PR-17, PR-18, PR-20)
                                ├── PR-10 (Find stays, _draft_, accents)  │
                                │   └── PR-11 (Visible-prose Find/Repl)   │
                                └── PR-16 (Cmd+T Workspaces, #, outline) ◄┘ (waits on PR-08, PR-15)
                                            └── PR-22 (Panel/Banner AX) ◄── (waits on PR-11, PR-16, PR-21)
                                                └── PR-23R (v1.3 oracle gate, lock SPEC, delete PLAN)
```

Shared-file coordination rules:
- `CommandId.swift`, `CommandRegistry.swift`, `MainMenuBuilder.swift`, and `CommandPaletteValidationEngine.swift` are touched by `PR-01`, `PR-02`, `PR-05`, `PR-06`, `PR-08`, and `PR-09`. Those PRs stay strictly serialized along the spine so command-parity tests (`CommandsTests`, `DomainModelsTests`, `PanelsTests`, `InputTests`, `OraclesTests`) never conflict.
- `GalleyTextView.swift` is touched by `PR-01`, `PR-03`, `PR-07`, `PR-09`, `PR-18`, `PR-20`, and `PR-21`. Those PRs land in order (`PR-01`, `PR-03`, `PR-07`, `PR-09`, `PR-18`, `PR-21`), and `PR-20` lands before `PR-21`.
- `MainWindowController.swift` is touched by `PR-01`, `PR-02`, `PR-03`, `PR-05`, `PR-07`, `PR-08`, `PR-12`, `PR-13`, `PR-14`, and `PR-16`. Parallel branches touching `MainWindowController.swift` (`PR-12` and `PR-13` alongside `PR-06`, `PR-07`, and `PR-08`, or `PR-14` alongside `PR-16`) rebase on `main` before running final verification.
- `ConcealmentPlan.swift` is touched by `PR-07`, `PR-09`, `PR-17`, and `PR-21`. `PR-09` and `PR-17` both wait on `PR-07` and touch distinct areas (`spellCheckExcludedRanges` versus list indentation), and `PR-21` waits on both.
- `MarkdownRichTextExtractor.swift` is touched only by `PR-07` and `PR-19`, with `PR-19` waiting on `PR-07`.

---

## PR-01. Text size scaling across theme, tables, ornaments, and gutter

This pull request changes typography, layout scale, and zoom shortcuts across every document and requires operator review before merge.

### Depends on

- [ ] Trunk commit `d21c0a0` on `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyApp/Chrome/TextSizeController.swift` (new)
- [ ] `Sources/GalleyApp/Chrome/LineNumberGutterView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyContentStorageDelegate.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/OptionCInputRouter.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Sources/GalleyApp/Workspace/WarmWorkspaceCache.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/TextSizeScalingTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Editor/LineMetricsAndSpacingTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`

### Change

- [ ] Add `TextSizeController` in `GalleyApp/Chrome` (mirroring `AppearanceController` with injectable `UserDefaults` for tests) persisting one app-wide stepped body font size from `11` to `28` pt (default `14` pt, `textScale = bodyPointSize / 14.0`, clamping out-of-range stored values).
- [ ] Add `public let textScale: CGFloat` (default `1.0`) to `GalleyEditorTheme` and cached factory `GalleyEditorTheme.theme(for:textScale:)`, scaling every visible font (prose, headings, inline and fenced code, list markers, tables, frontmatter, gutter markers, language badges), `listIndentStep`, `listBulletRadius`, `taskCheckboxSize`, `taskCheckboxCornerRadius`, checkbox gap, `leftGutterWidth`, `gutterMarkerGap`, and table paddings and `cellLineSpacing`, while keeping `concealedFontSize` fixed at `0.01 pt`.
- [ ] Replace hardcoded ornament offsets in `GalleyLayoutFragment.swift`, hardcoded `+ 6` checkbox kerning in `GalleyContentStorageDelegate.swift` and `EditorTheme.swift`, and hardcoded `11 pt` font and `72` and `34` widths in `LineNumberGutterView.swift` with values derived from `theme` so scaled line numbers, `#` and `>` markers, bullets, and checkboxes never collide or clip up to `28 pt` (`200%`).
- [ ] Add `textScale` to `EditorDocumentState` and `PipeTableLayoutCacheKey`, clear `tableColumnWidthsCache` and `pipeTableLayoutCache` whenever `textScale` changes, and update all `GalleyEditorTheme.theme(for:)` call sites including `WarmWorkspaceCache.reattachTextKit2` and `WorkspaceCoordinator.acquireStackForNewWorkspace`.
- [ ] Add `GalleyEditorController.setTextScale(_:)` wrapped in `keepingTextInPlace` with full layout invalidation and `storage.edited(.editedAttributes, ...)` so the top reading line stays in place when scaling, and propagate changes live to every warm Workspace.
- [ ] Register `CommandId.increaseTextSize` (**Bigger**, `Cmd++`), `CommandId.decreaseTextSize` (**Smaller**, `Cmd+-`), and `CommandId.resetTextSize` (**Actual Size**, `Cmd+0`) in `CommandRegistry`, **View** menu, `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, `CommandPaletteValidationEngine`, and `MainWindowController`. Route un-overridden `Cmd+=` (and `Cmd+Shift+=` on US keyboards) in `OptionCInputRouter` to `.increaseTextSize` while honoring `keymap.json` overrides.

### Result you see

- [ ] Pressing `Cmd++`, `Cmd+=`, `Cmd+-`, or `Cmd+0` (or invoking **Bigger**, **Smaller**, or **Actual Size** from **View** or the Command Palette) scales prose, headings, code, tables, lists, checkboxes, and line numbers across all open Workspaces from 11 to 28 pt, keeps the top line in place, and persists across restart without adding a settings window or font picker.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "TextSizeScalingTests|LineMetricsAndSpacingTests|TableColumnStabilityTests|CommandsTests|DomainModelsTests|InputTests|PanelsTests"`. Confirm body size steps cleanly from 11 to 28 pt and clamps at both ends, `Cmd+=` maps to **Bigger** unless overridden in `keymap.json`, `PipeTableLayoutCacheKey` invalidates table layouts across scale changes, `LineBox` spacing stays even at 80%, 100%, and 200%, `ReadingPosition` keeps the top line within 1 pt after 3 presses of `Cmd++`, `UserDefaults` restores the saved scale on relaunch, and 100% menu-to-palette parity holds across all focus states.
- [ ] **Live.** Build Release `Galley.app` with `./scripts/build-app.sh release`, open `docs/v1.2/SPEC.md` scrolled to the middle in both Technical IDE and Monospace Writer modes, press `Cmd+=` three times, verify prose, fenced code, pipe tables, lists, and line numbers enlarge while the top line stays in place, quit and relaunch `Galley.app`, and press `Cmd+0`. Pass predicate. All text kinds and line numbers enlarge cleanly with zero clipped gutter numbers, top line drift stays within 1 pt, scale survives restart, `Cmd+0` restores 14 pt, and `hasEmptyRenderingAttributes()` stays true.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|ChromePerfTests"` at 100% and add a timed scale-step check on `hostile_50k.md` line 25,000. Trunk baseline on `d21c0a0`: typing p99 `7.114 ms`, scroll max `14.999 ms` (`0` hitches), IDE typing p99 `7.155 ms`. Fail if typing p99 exceeds `16.0 ms`, any scroll hitch exceeds `16.67 ms`, or a single scale step exceeds `32.0 ms` p99.
- [ ] **Operator review gate.** Operator inspects Light and Dark screenshots of `showcase_sample.md` and a pipe table at 80%, 100%, and 200% in both view modes before merge.

---

## PR-02. 90-character line width limit in both view modes

This pull request changes text column geometry in Technical IDE and Monospace Writer modes and requires operator review before merge.

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyApp/Chrome/TextSizeController.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/TextSizeScalingTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`

### Change

- [ ] Persist `limitLineWidth: Bool` (default `true`) in `UserDefaults` inside `TextSizeController` (with injectable `UserDefaults` suite for test isolation).
- [ ] Replace the fixed `EditorStageView.monospaceColumnMaxWidth = 900` constant in `MainWindowController.swift` with a column-width function on `GalleyEditorTheme` (about 90 characters of `bodyFont` plus horizontal gutters, scaling linearly with `textScale` and clamped to available stage width).
- [ ] Apply the bounded column width in `EditorStageView.layout()` for **both** `.technicalIDE` and `.monospaceWriter` when `limitLineWidth == true`, and expand to the full stage width in both modes when `limitLineWidth == false`, keeping `LineNumberGutterView` aligned beside the prose column and wrapping changes in `keepingTextInPlace`.
- [ ] Verify narrow and scaled windows: at `200%` (`28 pt`) inside a `1000 pt` window, clamp container width cleanly to the window stage width so no prose line, table, or code line is clipped off-screen.
- [ ] Add `CommandId.toggleLimitLineWidth` (**Limit Line Width**) to `CommandRegistry`, **View** menu (with active checkmark state in `GalleyInputCoordinator`), `GalleyPaletteCommandGate`, `CommandPaletteValidationEngine`, and `MainWindowController`. Update `ChromeTests` assertions that assumed a fixed `900 pt` column in Monospace Writer only.

### Result you see

- [ ] Prose wraps at about 90 characters in both Technical IDE and Monospace Writer modes at every text size, toggling **View > Limit Line Width** expands wide tables across the window while keeping the top line in place, and at 200% scale inside a 1000 pt window zero characters are cut off.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "TextSizeScalingTests|ChromeTests|ReadingPositionTests|CommandsTests|PanelsTests|InputTests"`. Confirm lines wrap around 90 characters in both modes at 80%, 100%, and 200% on a 1600 pt window, toggling `Limit Line Width` off lets wide tables use the full width and keeps the top line within 1 pt, toggling persists in `UserDefaults`, and at 200% in a 1000 pt window every wrapped line's glyph bounding box fits inside the visible viewport width with zero horizontal clipping.
- [ ] **Live.** Launch Release `Galley.app` in a 1600 pt wide window on `docs/v1.2/SPEC.md` in Technical IDE mode and Monospace Writer mode, toggle **View > Limit Line Width** off and on, then resize the window to 1000 pt width and zoom to 200% (`28 pt`). Pass predicate. Technical IDE wraps near 90 characters with the limit on, expands full width for wide tables when off, shows checkmark state in **View**, and renders zero cut-off lines at 200% in a 1000 pt window.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ChromePerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: IDE typing p99 `7.155 ms`, mode toggle p99 `22.677 ms` (compare against PR-01 head on the same quiet Mac). Fail if IDE typing p99 exceeds `16.0 ms` or mode toggle regresses above base.
- [ ] **Operator review gate.** Operator inspects Technical IDE and Monospace Writer screenshots at 100% (1600 pt wide, limit on and off) and 200% (1000 pt wide) before merge.

---

## PR-03. Unified `open(_ urls:)`, editor file drops, Dock types, and empty start hint

This pull request changes file opening, drag-and-drop onto the editor, Dock drop types, and the startup empty-document experience and requires operator review before merge.

### Depends on

- [ ] `PR-02` merged to `main`.

### Files

- [ ] `Resources/Info.plist`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/FileOpeningTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Workspace/FileLifecycleTests.swift`

### Change

- [ ] Add one unified `open(_ urls: [URL])` path on `MainWindowController` (called from `GalleyAppDelegate`), opening every valid URL in order, showing the last successfully opened URL on screen, collecting all per-URL failures into one consolidated alert (retaining the single-file alert with **Show in Finder** when one binary file fails), and replacing `pendingOpenURL: URL?` with `pendingOpenURLs: [URL]` and `LaunchConfiguration.openFilePaths: [String]`.
- [ ] Route `application(_:open:)`, startup URLs, **File > Open File** (`allowsMultipleSelection = true`), **File > Open Folder** (`allowsMultipleSelection = true`), and drag-and-drop onto the editor or window (`ChromeRootView`, `EditorStageView`, `MissingWorkspaceView`) through `open(_ urls:)`.
- [ ] Intercept `.fileURL` drags in `GalleyTextView.draggingEntered(_:)`, `draggingUpdated(_:)`, and `performDragOperation(_:)` so dropping files onto editor text calls `onDropFileURLs` and opens them instead of inserting file paths, while leaving plain-text drag-and-drop unchanged. Update `MarkdownEditingEditorTests.testADroppedFileIsItsPath` to assert file drops invoke `onDropFileURLs` without mutating text.
- [ ] Add `public.plain-text` (`Editor`, `LSHandlerRank = Alternate`) and `public.folder` (`Viewer`, `LSHandlerRank = Alternate`) entries to `CFBundleDocumentTypes` in `Resources/Info.plist`, keeping `LSHandlerRank = Alternate` everywhere so Galley never takes over a type.
- [ ] Change `MainWindowController.openStartupTarget(.scratchDocument)` to open an empty buffer (`""`) instead of inserting real welcome text. Draw the gray placeholder hint in `GalleyTextView.draw(_:)` only when `galleyTextStorage.length == 0`, `!hasMarkedText()`, and `placeholderText != nil` (set on scratch documents only), redrawing on text, marked-text, theme, and appearance updates without touching `NSTextStorage` or `renderingAttributes`.

### Result you see

- [ ] Opening three files at once from Finder, the Dock, **Open File**, **Open Folder**, or dragging them onto editor text opens all three Workspaces, displays the third one, and lists any failures in one alert. Launching Galley with no session shows an empty document with a gray hint that disappears on the first keystroke or IME composition and is never saved.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "FileOpeningTests|MarkdownEditingEditorTests|FileLifecycleTests"`. Confirm `open(_ urls:)` with 3 valid files opens all 3 and activates the 3rd, mixed valid and invalid URLs open the valid ones and report all failures in one batch, dropping 3 `.fileURL` items onto `GalleyTextView` opens them and leaves the open document text untouched, `plutil -lint Resources/Info.plist` passes with `Alternate` rank on Markdown, plain text, and folder types, and the startup scratch document has `length == 0`, `isDocumentDirty == false`, `accessibilityValue() == ""`, and hides its drawn hint when typing or composing IME text.
- [ ] **Live.** Build Release `Galley.app`, launch with an empty session (`--session-file`), verify the gray hint disappears on typing without leaving residual text on save, drag three Markdown files onto the editor text, drop a folder and a `.txt` file onto the Dock icon, and select three files in **File > Open File**. Pass predicate. All three files open with the last shown, Dock accepts folders and `.txt` files without stealing default associations (`lsregister` and Finder Open With stay `Alternate`), and invalid files produce one combined alert.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "WorkspacePerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: typing p99 `7.114 ms`, new, Save As, and close 200 cycles p99 `43.881 ms` (`openFDs delta=0`). Fail if typing p99 exceeds `16.0 ms` or 200-cycle FD delta exceeds `0`.
- [ ] **Operator review gate.** Operator inspects the empty-start hint in Light and Dark and verifies drag-and-drop and multi-file open alerts in Release `Galley.app` before merge.

---

## PR-04. `galley` CLI multi-file open, create-new file, and `galley -` stdin

This pull request changes the `galley` command-line contract for missing paths, multiple paths, and stdin and requires operator review before merge.

### Depends on

- [ ] `PR-03` merged to `main`.

### Files

- [ ] `Resources/galley`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `scripts/test-packaging.sh`
- [ ] `Tests/GalleyAppTests/Workspace/FileOpeningTests.swift`
- [ ] `README.md`

### Change

- [ ] Update `Resources/galley` to accept multiple path arguments (including after `--`), resolving every path and passing all of them in order to `exec open -a "$APP_BUNDLE" "$@"`.
- [ ] Allow `galley new.md` when the file does not yet exist and its parent directory exists (and the path does not end with `/` and is not a broken symlink or FIFO): create an empty file without truncating an existing one (`: >> "$TARGET"`), resolve its absolute path, and open it. Keep exit code `1` with stderr output when the parent folder does not exist, matching the revised locked rule in SPEC section 1.4.
- [ ] Support `galley -` to read standard input into a `0600` temporary `.md` file inside a dedicated `${TMPDIR:-/tmp}/galley-stdin/` directory and pass it to `Galley.app`. Reject duplicate `-` arguments with exit `1`.
- [ ] Teach `MainWindowController.open(_ urls:)` to recognize files inside the `galley-stdin` directory: read their bytes into a scratch document (so `Cmd+S` asks where to save and the temp path never enters `session.json` or `Open Recent`), immediately unlink the temp file after reading, and sweep orphan stdin temp files older than 24 hours on launch.
- [ ] Update `scripts/test-packaging.sh` (replacing the old single-path and existing-parent missing-file failure assertions with create-new, missing-parent failure, multi-file, and stdin checks) and update the CLI section of `README.md`.

### Result you see

- [ ] `galley new.md` creates and opens `new.md`, `galley missing-dir/new.md` exits `1`, `galley a.md b.md` opens both files with `b.md` on screen, and `printf '# Hello\n' | galley -` opens `# Hello` in a scratch document while leaving zero temp files behind.

### Verification

- [ ] **Unit.** Run `./scripts/test-packaging.sh` and `swift test -c release --filter "FileOpeningTests"`. Confirm `galley` passes multiple resolved paths to `open`, creates missing files when the parent folder exists, exits `1` when the parent folder is missing or on a broken symlink or named pipe, writes stdin into `galley-stdin` with mode `0600`, and `MainWindowController.open(_ urls:)` loads stdin temp files into an untitled scratch buffer and unlinks them.
- [ ] **Live.** Build Release `Galley.app` and run its bundled `Contents/SharedSupport/galley` from a shell against (a) a non-existent `fresh.md` in `/tmp`, (b) `/tmp/no-such-dir-xyz/fresh.md`, (c) three existing files `a.md b.md c.md`, and (d) `printf '# Pipe\n' | galley -`. Pass predicate. Case (a) creates and opens `fresh.md` with exit `0`, case (b) prints to stderr and exits `1`, case (c) opens all three with `c.md` active, and case (d) shows `# Pipe` as an untitled buffer with the temp file deleted from `$TMPDIR/galley-stdin/`.
- [ ] **Perf.** Measure shell wrapper startup and stdin pipe handoff for a 1 MB Markdown stream (`time`). Baseline on `d21c0a0`: single-arg wrapper resolves symlink and invokes `open` in under `50 ms`. Fail if single-arg invocation exceeds `100 ms` or 1 MB stdin buffering plus open exceeds `500 ms`.
- [ ] **Operator review gate.** Operator reviews the updated `galley --help` output, missing-parent error message, and `galley -` scratch save flow before merge.

---

## PR-05. Standard Mac menus, full screen, Open Recent, Revert to Saved, Show in Finder, Copy Path, and titlebar path menu

This pull request adds standard macOS menu-bar items, full-screen window behavior, titlebar `Cmd+Click` navigation, and README troubleshooting docs and requires operator review before merge.

### Depends on

- [ ] `PR-04` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Input/GalleyPasteboardWriter.swift`
- [ ] `Sources/GalleyApp/Input/RecentDocumentsStore.swift` (new)
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Chrome/PathBreadcrumbBar.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `README.md`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`
- [ ] `Tests/GalleyAppTests/Input/StandardMenusTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Add standard macOS menus in `MainMenuBuilder.swift` and wire `NSApp.servicesMenu`, `NSApp.windowsMenu`, and `NSApp.helpMenu` in `AppMain.swift`:
	- **Galley > Services** submenu.
	- **Window** menu with **Minimize** (`Cmd+M`, `performMiniaturize:`), **Zoom** (`performZoom:`), **Enter Full Screen** (`Ctrl+Cmd+F`, `toggleFullScreen:`), and **Bring All to Front** (`arrangeInFront:`). Add `.fullScreenPrimary` to `window.collectionBehavior` in `MainWindowController.init` and adjust `PathBreadcrumbBar.resolvedTrafficLightClearance()` when `window.styleMask.contains(.fullScreen)` so the IDE breadcrumb has no empty 88 pt gap in full screen.
	- **Help** menu (assigned to `NSApp.helpMenu` so macOS provides its search field) with **Release Notes and Updates** (opens `https://github.com/viktorsmakreckis/galley/releases`) and **Report a Problem...** (opens a pre-filled `https://github.com/viktorsmakreckis/galley/issues/new` URL containing only Galley version, macOS version, and CPU architecture, never a file name or document text, making zero network requests itself).
- [ ] Add **File > Open Recent** (with **Clear Menu**) backed by `RecentDocumentsStore` (injectable `UserDefaults` for test isolation, capped list, mirroring to `NSDocumentController.shared.noteNewRecentDocumentURL(_:)` in live app runs with a thin `GalleyDocumentController` subclass routing Dock recents to `open(_ urls:)`). Record opened files and folders in `open(_ urls:)` and Save As, skipping stdin scratch files.
- [ ] Add `CommandId.revertToSaved` (**File > Revert to Saved**), `CommandId.showInFinder` (**Show in Finder**), and `CommandId.copyPath` (**Copy Path**) across `CommandRegistry`, `CommandRuntimeState` (adding `hasFileURL` and `isDirty`), `MainMenuBuilder`, `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, `CommandPaletteValidationEngine`, `MainWindowController`, and `runInputLiveProbe`. Wire **Revert to Saved** to `GalleyEditorController.reloadFromDisk(actionName: "Revert to Saved")` so it registers one undo step just like reload.
- [ ] Set `window.representedURL = activeFileURL ?? workspaceRootURL` in `MainWindowController.syncChromeModels`. Add `Cmd+Click` handling inside `PathBreadcrumbBar.mouseDown(with:)` over `activeTitleFrame` to pop up an `NSMenu` walking the active file's ancestor folders with icons and revealing any clicked ancestor in Finder.
- [ ] Update `README.md` with sections explaining how to update Galley (`brew upgrade --cask galley` and GitHub Releases) and where macOS stores crash reports (`~/Library/Logs/DiagnosticReports/`).

### Result you see

- [ ] Galley shows native **Services**, **File > Open Recent**, **File > Revert to Saved**, **Show in Finder**, **Copy Path**, **Window** (Minimize, Zoom, Full Screen), and **Help** (with search field, Release Notes, and privacy-safe Report a Problem), `Cmd+Click` on the titlebar pops up the folder path menu in both view modes, and `README.md` documents updates and crash logs.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "StandardMenusTests|InputTests|CommandsTests|DomainModelsTests|PanelsTests|ChromeTests"`. Confirm every required menu and item exists with expected selectors and validation parity, **Revert to Saved** is enabled only for dirty on-disk files and reverts as one undo step preserving `ReadingPosition`, **Copy Path** writes the exact full filesystem path, **Show in Finder** forwards the active URL, **Report a Problem...** URL contains Galley and macOS versions and excludes any open file name or text, `Open Recent` records and clears entries, and `PathBreadcrumbBar` builds the exact ancestor folder menu on `Cmd+Click`.
- [ ] **Live.** Launch Release `Galley.app`, open a file, edit it, run **File > Revert to Saved** and press `Cmd+Z`, test **File > Open Recent**, **Show in Finder**, **Copy Path**, `Cmd+Click` on the titlebar in both Technical IDE and Monospace Writer modes, enter and exit Full Screen (`Ctrl+Cmd+F`), open **Help** and type in its search field, and inspect the browser URL opened by **Help > Report a Problem...**. Pass predicate. Every menu item functions natively, full screen shows clean breadcrumb alignment with no 88 pt gap, `Cmd+Z` restores edits after Revert, and the issue URL contains zero filenames or document content.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "InputPerfTests"` and `GalleyApp --input-live-probe --smoke-exit`. Trunk baseline on `d21c0a0`: key dispatch and validate p99 `0.003 ms`. Fail if p99 exceeds `0.5 ms` or `input_live_probe_summary` reports any focus-parity mismatch.
- [ ] **Operator review gate.** Operator tests Full Screen, `Cmd+Click` on the titlebar, Open Recent, and Help menu items in Release `Galley.app` before merge.

---

## PR-06. Keyboard shortcuts file, JSONC comments, reserved system shortcuts, and single launch alert

This pull request changes how `keymap.json` is generated, parsed, validated, and reported on launch and requires operator review before merge.

### Depends on

- [ ] `PR-05` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyCore/Commands/KeymapOverrideLoader.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigAndSessionLiveTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`

### Change

- [ ] Add a pure string-aware JSONC comment stripper in `KeymapOverrideLoader.swift` supporting `//` line comments and `/* ... */` block comments without corrupting quoted strings or escape sequences.
- [ ] Add `KeymapOverrideLoader.defaultTemplate(for: CommandRegistry = .default) -> String` emitting valid commented JSONC with every `CommandId` in `CommandId.allCases` and its default shortcut (or `null` when unbound).
- [ ] Define the reserved system-owned chords in `GalleyCore` (`Cmd+Q`, `Cmd+H`, `Cmd+Opt+H`, `Cmd+M`, `Ctrl+Cmd+F`, `Cmd+Z`, `Cmd+Shift+Z`, `Cmd+X`, `Cmd+V`, `Cmd+A`) and reject overrides targeting them with a new `KeymapDiagnosticReason.systemChordRejected(command:rawChord:)` so `OptionCInputRouter` can never steal system shortcuts. Update `ConfigSessionPerfTests.swift:51` so its fixture does not bind `Cmd+Ctrl+F`.
- [ ] Add `CommandId.openKeyboardShortcutsFile` (**Help > Open Keyboard Shortcuts File**) wired across `CommandRegistry`, **Help** menu, `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, `CommandPaletteValidationEngine`, and `MainWindowController`. When `keymap.json` is missing, create `~/.config/galley` and write `defaultTemplate()` atomically (`O_CREAT | O_EXCL` or non-overwriting atomic write), then open `keymap.json` via `open([keymapURL])`.
- [ ] In `GalleyAppDelegate.applicationDidFinishLaunching` (gated on `!configuration.isUnattended`), show **one** consolidated alert listing every diagnostic when `builtMainMenu.diagnostics` is non-empty instead of logging only to `stderr`.

### Result you see

- [ ] Clicking **Help > Open Keyboard Shortcuts File** creates a commented `~/.config/galley/keymap.json` containing every command and its default shortcut when absent and opens it in Galley. Comments parse cleanly, binding a system shortcut such as `Cmd+Z` is ignored so Undo still works, and any mistake in `keymap.json` shows one clear alert at launch.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "CommandsTests|ConfigAndSessionLiveTests|InputTests|PanelsTests|DomainModelsTests"`. Confirm `defaultTemplate()` parses back with zero diagnostics and lists every `CommandId.allCases` key, `//` and `/* ... */` comments (including URLs or slashes inside strings) strip cleanly, binding `Cmd+Z`, `Cmd+Q`, `Cmd+V`, or `Ctrl+Cmd+F` produces `.systemChordRejected` and leaves the system action intact, multiple mistakes collect into one launch diagnostic summary, and opening the shortcuts file creates it once without overwriting an existing file.
- [ ] **Live.** Point `Galley.app` at a temp keymap path (or move `~/.config/galley/keymap.json` aside temporarily), click **Help > Open Keyboard Shortcuts File**, add a `//` comment plus an invalid binding `"saveDocument": "Cmd+Z"` and an unknown command name, save, and relaunch `Galley.app`. Pass predicate. Exactly one alert appears summarizing both mistakes, `Cmd+Z` still triggers Undo, and valid commented overrides take effect.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConfigSessionPerfTests"`. Trunk baseline on `d21c0a0`: cold load and parse of 30-override keymap plus 20-workspace session p99 `0.187 ms`. Fail if p99 exceeds `2.0 ms`.
- [ ] **Operator review gate.** Operator inspects the generated `keymap.json` template and the launch mistake alert wording before merge.

---

## PR-07. Bare web addresses (GFM 6.9), link target allowlist, line and HTML anchors, and image link appearance

This pull request changes link recognition, image rendering, and link opening rules and requires operator review before merge.

### Depends on

- [ ] `PR-02` and `PR-05` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Links/BareAddressScanner.swift` (new)
- [ ] `Sources/GalleyCore/Links/LinkedFilePolicy.swift` (new)
- [ ] `Sources/GalleyCore/Links/AnchorResolver.swift` (new)
- [ ] `Sources/GalleyCore/Links/LinkTargetResolver.swift`
- [ ] `Sources/GalleyCore/Links/LinkReferenceDefinitionIndex.swift`
- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyContentStorageDelegate.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Sources/GalleyApp/Editor/LinkedFile.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyCoreTests/Links/BareAddressScannerTests.swift` (new)
- [ ] `Tests/GalleyCoreTests/Links/LinksTests.swift`
- [ ] `Tests/GalleyCoreTests/Links/LinkOpenPolicyTests.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkNavigationEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkAndTaskEditorTests.swift`

### Change

- [ ] Implement `BareAddressScanner` in `GalleyCore/Links/` following section 6.9 of the GFM specification (`www.` autolinks, `http://` and `https://` URL autolinks, bare email autolinks, start boundaries, domain validation, trailing punctuation trimming, balanced parentheses, and trailing HTML entity trimming). Wire `BareAddressScanner` into all three consumers: `ConcealmentPlan` (link styling in prose and tables), `LinkTargetResolver` (click, hover cursor, `LinkTip`, `Cmd+Return`), and `MarkdownRichTextExtractor` (rich copy).
- [ ] Implement `LinkedFilePolicy` in `GalleyCore/Links/` using an explicit allowlist:
	- Regular files whose extension is a picture, PDF, audio, or video type route to `.openInDefaultApp` (via `NSWorkspace.shared.open`).
	- Directories (including `.app`, `.pkg`, `.workflow`, `.rtfd` bundles), executables, scripts (`.command`, `.sh`, `.scpt`), binaries, and unknown types never launch through `NSWorkspace.shared.open`. Text files open in Galley (or show in Finder for `.command`/executable scripts), and folders and all other non-allowed types route to `.showInFinder`.
	- Update `LinkedFile.swift`, `MainWindowController.openLinkedFile`, and `LinkNavigationEditorTests.testLinksThatLeadNowhereReportWhyAndKeepTheDocument` so folder links reveal in Finder instead of showing an error.
- [ ] Implement `AnchorResolver` in `GalleyCore/Links/` supporting `#L<n>` (1-based line jumps), `#top` (matching an explicit `top` heading or HTML anchor first, else offset `0`), and HTML `<a name="...">` and `id="..."` attributes inside `html_block` and inline `html_tag` nodes. Wire into `MainWindowController.jumpToAnchor`. Add a regression test confirming one-word footnotes (`[^1]: word`) stay excluded by `LinkReferenceDefinitionIndex.swift:142`.
- [ ] Update standalone image presentation and clicking:
	- Split `.image` from `.link` in `GalleyContentStorageDelegate` and `PipeTableLayoutEngine` using muted text (`theme.imageColor`, no underline) and draw a small picture symbol (`photo` SF Symbol or Core Graphics path) in `GalleyLayoutFragment` and `PipeTableLayoutEngine` over a reserved concealed `.imageOpening` slot with zero `NSTextStorage` mutation and zero `renderingAttributes`.
	- Resolve standalone `![alt](src)` and reference images in `LinkTargetResolver` so `Cmd+Click` opens the image via `LinkedFilePolicy`, while keeping an enclosing link (`[![alt](pic.png)](page.md)`) winning over its inner image. Update `LinksTests.testImagesAreNotLinksButLinkedImagesAre`.

### Result you see

- [ ] Bare URLs such as `https://example.com` and `www.example.com` style, click, and rich-copy as links. `Cmd+Click` opens pictures, PDFs, audio, and video in their default app, reveals folders and `.app` or `.command` files in Finder without running them, and jumps to `#L10`, `#top`, `<a name>`, and `id` anchors. Images display muted text without an underline beside a small picture symbol and open on `Cmd+Click`.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "BareAddressScannerTests|LinksTests|LinkOpenPolicyTests|LinkNavigationEditorTests|LinkAndTaskEditorTests|ConcealmentTests|ClipboardTests"`. Confirm every GFM 6.9 example passes in `BareAddressScannerTests` and matches across style, click, and rich copy. Confirm `.command`, `.app`, folders, and binaries never call `openExternalURL` (`.app` and folders call `showInFinder`), while pictures, PDFs, audio, and video call `openExternalURL`. Confirm `#L10`, `#top`, `<a name>`, and `id` jump to the exact UTF-16 offset, `[^1]: word` is not a missing file, and standalone `![alt](pic.png)` resolves to `pic.png` while `[![alt](pic.png)](page.md)` resolves to `page.md`.
- [ ] **Live.** In Release `Galley.app`, open a temp fixture containing GFM 6.9 bare URLs, links to a `.png`, `.pdf`, folder, `.command`, `.app`, `#L25`, `#top`, `<a name="sec">`, `<div id="box">`, `[^1]: note`, and `![diagram](pic.png)`. Hover with `Cmd`, `Cmd+Click` each link, and copy with `Cmd+Shift+C`. Pass predicate. Bare URLs style, hover, click, and copy as links. `.png` and `.pdf` open in Preview, while the folder, `.command`, and `.app` reveal in Finder without launching. Anchors land on exact targets, the image shows muted text plus a picture icon without underline, and `hasEmptyRenderingAttributes()` stays true.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "LinksPerfTests|ConcealmentPerfTests|ClipboardPerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: `ConcealmentPlan` per-move p99 `0.066 ms`, `LinksPerfTests` cold lookup p99 `0.018 ms`, `ClipboardPerfTests` p99 `1.739 ms`, typing p99 `7.114 ms`. Fail if `ConcealmentPlan` p99 exceeds `0.5 ms`, `LinksPerfTests` exceeds `1.0 ms`, `ClipboardPerfTests` exceeds `10.0 ms`, or typing p99 exceeds `16.0 ms`.
- [ ] **Operator review gate.** Operator inspects image icon rendering in prose and tables (Light and Dark) and tests `Cmd+Click` on `.png`, folder, and `.command` links in Release `Galley.app` before merge.

---

## PR-08. `NavigationHistory` and per-Workspace Back and Forward (`Cmd+[`, `Cmd+]`)

This pull request adds in-document and cross-file navigation history per Workspace and requires operator review before merge.

### Depends on

- [ ] `PR-06` and `PR-07` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Domain/ReadingPosition.swift` (new)
- [ ] `Sources/GalleyCore/Navigation/NavigationHistory.swift` (new)
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Navigation/NavigationHistoryTests.swift` (new)
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkNavigationEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`

### Change

- [ ] Promote `ReadingPosition` (`character: Int`, `y: Double`, `Sendable`, `Equatable`) into `GalleyCore/Domain/ReadingPosition.swift` and alias or adopt it in `GalleyEditorController`.
- [ ] Implement pure `NavigationHistory` in `GalleyCore/Navigation/NavigationHistory.swift` with bounded back and forward stacks storing `NavigationPlace(filePath: String?, selection: UTF16Range, readingPosition: ReadingPosition?)`, deduplicating consecutive identical places, clearing forward history on new push, and supporting path updates when a file is renamed.
- [ ] Store one `NavigationHistory` per `WorkspaceSession` (surviving dehydration and rehydration within a run). Record the current place before: (1) following a link (`MainWindowController.follow(_:)`), (2) jumping to a heading (`jumpToSymbol(_:)`), (3) opening another file in the Workspace (`openFile(at:)` and `openFile(atRelativePath:)`), and (4) the first navigation move of a Find session (`FindController`). Suppress re-recording while executing Back or Forward.
- [ ] Register `CommandId.navigateBack` (**Back**, `Cmd+[`) and `CommandId.navigateForward` (**Forward**, `Cmd+]`) across `CommandRegistry`, `CommandRuntimeState` (`canNavigateBack`, `canNavigateForward`), **Navigate** menu, `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, `CommandPaletteValidationEngine`, `MainWindowController`, and `runInputLiveProbe`. Settle unsaved edits through `fileLifecycle.settleUnsavedWork` when Back or Forward crosses files.

### Result you see

- [ ] Pressing `Cmd+[` steps back to the exact file, selection, and reading position left before following a link, clicking a heading, opening another file, or starting a search, and `Cmd+]` steps forward again, with independent history per Workspace and menu and palette items disabled when a stack is empty.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "NavigationHistoryTests|LinkNavigationEditorTests|CommandsTests|DomainModelsTests|InputTests|PanelsTests"`. Confirm pure push, back, forward, duplicate suppression, forward-stack clearing, and path-rename updates in `NavigationHistoryTests`. Confirm cross-file and same-file Back and Forward restore exact file, selection, and top line within 1 pt across links, headings, file switches, and Find. Confirm Cancel on the unsaved-edits prompt leaves history intact and confirm 100% menu-to-palette parity.
- [ ] **Live.** In Release `Galley.app`, open a folder Workspace, click a heading in the outline, follow a relative link to a second file, press `Cmd+[` twice to return to the starting line of the first file, and press `Cmd+]` twice to return to the second file. Pass predicate. Both `Cmd+[` and `Cmd+]` restore exact file, caret, and top line within 1 pt, and **Navigate > Back** and **Forward** disable accurately at stack ends.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "InputPerfTests|WorkspacePerfTests"`. Trunk baseline on `d21c0a0`: key dispatch and validate p99 `0.003 ms`, warm switch p99 `11.755 ms` (max `12.488 ms`). Fail if input dispatch p99 exceeds `0.5 ms` or warm switch max exceeds `50.0 ms`.
- [ ] **Operator review gate.** Operator tests Back and Forward across links, headings, file switches, and dirty-file cancellation in Release `Galley.app` before merge.

---

## PR-09. Spelling, Speech, and Transformations

This pull request adds spell checking and standard text menus, updates the locked rendering-attributes rule in SPEC section 1.2, and requires operator review before merge.

### Depends on

- [ ] `PR-08` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyCore/Concealment/ConcealmentTypes.swift`
- [ ] `Sources/GalleyApp/Chrome/SpellingPreferenceController.swift` (new)
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WarmWorkspaceCache.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/SpellingTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`

### Change

- [ ] Add **Edit > Spelling and Grammar** (**Show Spelling and Grammar** `Cmd+:`, **Check Document Now** `Cmd+;`, **Check Spelling While Typing**), **Edit > Transformations** (**Make Upper Case**, **Make Lower Case**, **Capitalize**), and **Edit > Speech** (**Start Speaking**, **Stop Speaking**) to `MainMenuBuilder.swift`. Keep automatic spelling correction absent and hard-disabled (`isAutomaticSpellingCorrectionEnabled = false`, `enabledTextCheckingTypes = 0`, verified empirically).
- [ ] Add `SpellingPreferenceController` (injectable `UserDefaults`, default `false`) persisting **Check Spelling While Typing** app-wide. Intercept `toggleContinuousSpellChecking(_:)` to persist and apply across all warm, active, and reattached `GalleyTextView` instances (re-checking only the visible viewport when toggled on so 50k-line files never stall).
- [ ] Expose `spellCheckExcludedUTF16Ranges` on `ConcealmentPlan` (extending `PlanBuilder` to record `indented_code_block` and `link_reference_definition` ranges in addition to frontmatter, fenced code, inline code, links, images, and `BareAddressScanner` bare web addresses).
- [ ] Implement `NSTextViewDelegate.textView(_:didCheckTextIn:types:options:results:orthography:wordCount:)` on `GalleyEditorController` to filter out `.spelling` and `.grammar` results overlapping any excluded range (scoped to the checked paragraph range without rebuilding a full 50k-line plan).
- [ ] Update `GalleyTextView.hasEmptyRenderingAttributes()` to match the revised SPEC 1.2 rule. When spell checking is off, assert zero rendering attributes. When spell checking is on, assert Galley adds zero rendering attributes and only AppKit's four empirically verified keys (`NSSpellingState`, `NSAccessibilitySpellingState`, `NSTextChecked`, `NSTextEdited`) appear. Isolate `UserDefaults` in `EditorTests.testDisabledAutomaticSubstitutions`.

### Result you see

- [ ] Users can toggle **Edit > Spelling and Grammar > Check Spelling While Typing** (off by default, persisted across restarts and all documents) and use **Speech** and **Transformations**. Misspelled words in prose get red underlines, misspelled tokens in code blocks, inline code, links, bare web addresses, and frontmatter stay unmarked, and automatic correction never rewrites text.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SpellingTests|ConcealmentTests|EditorTests|InputTests"`. Confirm spell checking defaults off, persists in `UserDefaults`, applies across Workspaces, leaves `isAutomaticSpellingCorrectionEnabled == false`, marks misspelled prose words, suppresses marks in fenced code, indented code, inline code, inline and reference links, bare URLs, and frontmatter, keeps Transformations (**Make Upper Case**, **Make Lower Case**, **Capitalize**) undoable, and passes `hasEmptyRenderingAttributes()` with zero Galley attributes and zero TextKit 1 fallbacks.
- [ ] **Live.** Launch Release `Galley.app`, open a document with misspelled words in prose, inline code, fenced code, frontmatter, a link, and a bare URL, enable **Edit > Spelling and Grammar > Check Spelling While Typing**, quit and relaunch, and test **Transformations** and **Speech**. Pass predicate. Only prose misspellings show red underlines, the setting survives restart across all Workspaces, automatic correction never alters typed text, and **Transformations** and **Speech** work from the **Edit** menu.
- [ ] **Perf.** Add a `hostile_50k.md` line 25,000 typing benchmark with `isContinuousSpellCheckingEnabled = true` in `EditorPerfTests` and run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests"`. Trunk baseline on `d21c0a0` (spelling off): typing p99 `7.114 ms`, scroll max `14.999 ms`. Fail if typing p99 with spell checking enabled exceeds `16.0 ms` (hard SPEC 1.2 gate) or any scroll hitch exceeds `16.67 ms`.
- [ ] **Operator review gate.** Operator checks live red-underline placement in prose vs code, links, bare URLs, and frontmatter plus **Edit** submenus in Release `Galley.app` before merge.

---

## PR-10. Closing Find stays at the match, Whole Word `_draft_`, and NFC and NFD accents

This pull request changes Find close behavior and word and accent matching semantics and requires operator review before merge.

### Depends on

- [ ] `PR-08` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Search/DocumentSearchEngine.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchReferenceTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/JumpAndOutlineTests.swift`

### Change

- [ ] Change `FindController.close()` so closing Find (via `Esc` or **Done**) keeps the active match selection and `editor.placeToKeep`, focuses the editor, and clears highlights without jumping back to `previewOrigin`. Retain `searchStartLocation` only for incremental query typing, and rely on `NavigationHistory` (`PR-08`) recorded before the first Find move so `Cmd+[` returns to the exact starting place.
- [ ] Update Whole Word boundary checking in both `LiteralQuery.isInsideWord` and `regularExpressionMatches` in `DocumentSearchEngine.swift` so `_` joins a word only when both its immediate previous scalar and immediate next scalar are non-underscore word characters (letters, marks, or digits). Thus `_draft_`, `_cat`, and `cat_` match `draft` and `cat`, while `snake_case` still rejects `snake` and `case`.
- [ ] Add NFC and NFD canonical equivalence matching in `DocumentSearchEngine.swift` for both literal search (keeping an ASCII fast path that verifies a trailing base scalar is not followed by a combining mark) and regex search (mapping matched UTF-16 ranges accurately back to stored buffer offsets).
- [ ] Replace `FindEditorTests.testEscapeReturnsToTheExactPlace` with tests proving Esc stays at the match and `Cmd+[` returns to the exact prior place, update `FindEditorTests` (`L180`, `L398`), `JumpAndOutlineTests.testEscapeInFindMarksTheSectionThatItWasOpenedOn`, `DocumentSearchTests.testWholeWord`, `DocumentSearchTests.testCaseRuleOutsideASCII`, `DocumentSearchReferenceTests`, and `DocumentSearchPerfTests` (`\b` reference parity).

### Result you see

- [ ] Pressing `Esc` in Find leaves the caret and viewport on the current match so typing lands right there, and `Cmd+[` jumps back to where the search started. Whole Word matches `_draft_`, and accented searches match both NFC and NFD text.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "DocumentSearchTests|DocumentSearchReferenceTests|FindEditorTests|JumpAndOutlineTests"`. Confirm Esc stays on the match, typing immediately edits at the match, `Cmd+[` restores exact pre-Find selection and top line within 1 pt, Whole Word finds `_draft_` while rejecting `my_draft` in both plain and regex modes, and NFC `é` matches NFD `e\u{0301}` (and vice versa) with exact stored UTF-16 ranges.
- [ ] **Live.** In Release `Galley.app`, open a document containing `_draft_` and both NFC and NFD accented headings, scroll to line 10, press `Cmd+F`, search `_draft_` with Whole Word on, press `Esc`, type a word, and press `Cmd+[`. Pass predicate. Typing lands at `_draft_`, `Cmd+[` returns to line 10, and both NFC and NFD words highlight accurately.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "DocumentSearchPerfTests"`. Trunk baseline on `d21c0a0`: plain common word p99 `0.793 ms`, accented p99 `0.726 ms`, whole word p99 `3.286 ms`. Fail if plain or whole-word search on `hostile_50k.md` exceeds `10.0 ms` p99.
- [ ] **Operator review gate.** Operator tests `Cmd+F`, then `Esc`, then typing, then `Cmd+[`, and tests Whole Word `_draft_` in Release `Galley.app` before merge.

---

## PR-11. Visible-prose Find and Replace All skipping hidden-mark crossings

This pull request changes Find matching across concealed inline syntax and Replace All skip reporting and requires operator review before merge.

### Depends on

- [ ] `PR-10` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Search/VisibleProseSearchIndex.swift` (new)
- [ ] `Sources/GalleyCore/Search/DocumentSearchEngine.swift`
- [ ] `Sources/GalleyCore/Search/HiddenMatchClassifier.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Sources/GalleyApp/Banner/FindBarView.swift`
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/HiddenMatchClassifierTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindDrawingEditorTests.swift`

### Change

- [ ] Add `VisibleProseSearchIndex` in `GalleyCore/Search/` using incremental per-paragraph hash caching (matching `HiddenMatchClassifier`'s architecture) to record concealed inline delimiter spans (`**`, `*`, `_`, `~~`, `` ` ``, `[`, `](url)`, `\`, `<`, `>`) and project plain-text matches from visible prose back to exact source `UTF16Range`s.
- [ ] Extend plain (non-regex) Find to include visible-prose matches such as `Click Save now` finding `Click **Save** now` alongside raw-source matches (preserving explicit raw-mark queries such as `**` and hidden URL matches in v1.2 section 1.14), flagging any match whose source range spans across a concealed inline mark as `crossesHiddenMark = true`. Keep regex mode searching raw source so Markdown regexes continue working unchanged.
- [ ] Update `FindController.replace(_:)` so Replace All skips every match with `crossesHiddenMark == true` (preventing broken `**` or truncated `[](url)` syntax), applies all safe replacements as one undo step, and passes `skipped` to `FindBarStatus`.
- [ ] Extend `FindBarStatus` in `FindBarView.swift` (`.replaced(Int, skipped: Int = 0, remaining: Int)`) so the bar displays the skipped count (for example `"3 replaced, 2 skipped"`) whenever any match was skipped.

### Result you see

- [ ] Searching `Click Save now` finds and highlights `Click **Save** now`, and running Replace All replaces safe matches while skipping matches that cross hidden Markdown marks and showing how many were skipped.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "DocumentSearchTests|HiddenMatchClassifierTests|FindEditorTests|FindDrawingEditorTests"`. Confirm `Click Save now` finds `Click **Save** now`, `Click *Save* now`, and `Click [Save](https://example.com) now`. Confirm raw queries (`**` and `hidden.example`) and the v1.2 `CHANGELOG.md` 57-hidden-links Replace All test still pass. Confirm Replace All skips hidden-mark-crossing matches, leaves their Markdown intact, displays the exact skipped count, and stays one undo step, and confirm match highlights leave `renderingAttributes` empty.
- [ ] **Live.** In Release `Galley.app`, open a document with `Click **Save** now` and `Click Save now`, search `Click Save now`, step through both matches, run **Replace All**, and press `Cmd+Z`. Pass predicate. Both matches highlight cleanly on screen, Replace All replaces the plain match, skips the bold-crossing match, reports `"1 replaced, 1 skipped"`, and `Cmd+Z` restores the document byte-identically.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "DocumentSearchPerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: hidden matches after edit `14.318 ms` (background), Find refresh 221,881 matches p99 `6.390 ms`, typing with Find highlights p99 `8.627 ms`. Fail if plain Find refresh exceeds `10.0 ms` p99 on `hostile_50k.md` or typing with Find open exceeds `16.0 ms` p99.
- [ ] **Operator review gate.** Operator inspects highlighting on `Click **Save** now` and Replace All skipped-count copy in Release `Galley.app` before merge.

---

## PR-12. Draggable files and outline split plus window and per-Workspace persistence

This pull request makes the sidebar files and outline split draggable, updates the locked v1 section 1.3 persistence scope, and requires operator review before merge.

### Depends on

- [ ] `PR-05` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Session/SessionSnapshot.swift`
- [ ] `Sources/GalleyCore/Session/SessionStore.swift`
- [ ] `Sources/GalleyApp/Chrome/ChromeModels.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/SessionTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigAndSessionLiveTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SessionPersistenceAndPlaceTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Replace `SidebarContainerView`'s fixed height math in `MainWindowController.swift` with a vertical-stacking `NSSplitView` (`isVertical = false`, 1 pt divider using `ChromePalette.divider`, sensible min heights for both files and outline) so users can drag the divider between files and outline smoothly while hiding the outline cleanly collapses the bottom pane.
- [ ] Extend `SessionSnapshot` with optional `window: PersistedWindowState?` (`frame`, `sidebarWidth`, `outlineSplitHeight` or fraction) and extend `PersistedWorkspace` with optional `chromeMode: EditorChromeMode?`, `isSidebarOutlineVisible: Bool?`, and `isFloatingOutlineVisible: Bool?`, using `decodeIfPresent` and `encodeIfPresent` so v1.1 and v1.2 `session.json` files remain bidirectional-compatible. Preserve all new fields in `SessionSnapshot.withCanonicalPaths(except:)` and `WorkspaceCoordinator+SaveAs.swift:reopeningState`.
- [ ] Restore window frame (validated and clamped against visible `NSScreen.screens`, falling back to centered `defaultWindowRect` when missing or off-screen), sidebar width (clamped `180...420`), files and outline split position, and per-Workspace `chromeMode` and outline visibility in `MainWindowController` and `WorkspaceCoordinator.listSession()`.
- [ ] Trigger `workspaceCoordinator.sessionDidChange()` on window move and live-resize end (skipping frames while `window.styleMask.contains(.fullScreen)`), sidebar divider drag, files and outline split drag, `setChromeMode(_:)`, and `setOutlineVisible(_:)`.
- [ ] Update the old strict-schema assertions and closed-outline relaunch assertions in `SessionTests`, `DomainModelsTests`, `ConfigAndSessionLiveTests`, `WorkspaceTests`, `OraclesTests`, and `AppMain.swift` (`runWorkspaceLiveProbe` and `runWorkspaceRelaunchProbe`) to match the revised SPEC 1.5 persistence contract while keeping unknown garbage fields stripped.

### Result you see

- [ ] Users can drag the divider between the file tree and the outline, and quitting and restarting Galley restores the window frame, sidebar width, files and outline split, and each Workspace's view mode and outline visibility alongside its open file, caret, and reading position.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SessionTests|ConfigAndSessionLiveTests|DomainModelsTests|WorkspaceTests|SessionPersistenceAndPlaceTests|ChromeTests|OraclesTests/testOracle5"`. Confirm round-trip persistence of window frame, off-screen frame clamping, full-screen frame exclusion, sidebar width, files and outline split drag, per-Workspace `chromeMode` and sidebar and floating outline visibility, and bidirectional compatibility with v1.1 and v1.2 `session.json` fixtures.
- [ ] **Live.** Launch Release `Galley.app` with an isolated `--session-file`, move and resize the window, drag the sidebar width and files and outline split, switch one Workspace to Monospace Writer with the floating outline open and another to Technical IDE with the sidebar outline hidden, quit, and relaunch. Pass predicate. Every geometry dimension, mode, outline visibility state, caret, and top line match pre-quit state within 1 pt.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConfigSessionPerfTests|WorkspacePerfTests"` and `GalleyApp --workspace-live-probe --session-file ...`. Trunk baseline on `d21c0a0`: cold session load p99 `0.187 ms`, warm switch max `12.488 ms` (`openFDs delta=0`). Fail if session load p99 exceeds `2.0 ms`, warm switch max exceeds `50.0 ms`, or relaunch probe fails.
- [ ] **Operator review gate.** Operator drags the files and outline split and verifies quit-and-relaunch restoration in Release `Galley.app` before merge.

---

## PR-13. Upward `.git` discovery, natural Finder sort, tooltips, and file tree state preservation

This pull request fixes file tree stability, subfolder Git repository support, sorting, and truncation and requires operator review before merge.

### Depends on

- [ ] `PR-12` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Worktree/GitRepositoryLocator.swift` (new)
- [ ] `Sources/GalleyCore/Worktree/WorktreeTypes.swift`
- [ ] `Sources/GalleyCore/Worktree/GitIgnoreMatcher.swift`
- [ ] `Sources/GalleyCore/Worktree/WorktreeWalker.swift`
- [ ] `Sources/GalleyCore/Worktree/WorktreeSnapshot.swift`
- [ ] `Sources/GalleyApp/Chrome/ChromeModels.swift`
- [ ] `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Tests/GalleyCoreTests/Worktree/WorktreeTests.swift`
- [ ] `Tests/GalleyCoreTests/Worktree/WorktreeLinkTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/BackgroundWalkAndSymlinkTreeTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Add `GitRepositoryLocator` in `GalleyCore/Worktree/` that searches upward from the opened folder to locate an enclosing `.git` directory or linked-worktree `.git` pointer file (stopping at filesystem root or device boundary) and returns `(repoRoot, gitDir, commonDir, prefixFromRepoRoot)`.
- [ ] Wire `GitRepositoryLocator` into `WorktreeWalker.walk`, `GitIgnoreMatcher`, `WorktreeSnapshot.applying(changedPaths:)`, and `StatusStripModel.readGitBranch(workspaceRootURL:)` so opening a subfolder such as `docs` inside a repository loads `<commonDir>/info/exclude` plus every ancestor `.gitignore` from `repoRoot` down to `canonicalRoot`, evaluates rules on repo-relative paths (`git check-ignore` parity), and shows the repository branch in the status strip.
- [ ] Replace lexicographic sorting in `WorktreeNode.sidebarSortComparator` with natural Finder-order numeric sorting (`chapter 2` before `chapter 10`) with a deterministic UTF-8 tie-breaker.
- [ ] Update `SidebarItemCellView` in `WorktreeSidebarView.swift` to truncate long names in the middle (`.byTruncatingMiddle`) and expose the full file or folder name in `toolTip` (keeping symlink targets visible in symlink tooltips).
- [ ] Fix `WorktreeSidebarView` state preservation:
	- Store `expandedDirectoryPaths: Set<String>` per `WorkspaceSession` instead of clearing it on Workspace switches.
	- Preserve scroll origin, selected row (by `relativePath`), and user-closed folders across external snapshot updates (only auto-expanding ancestors and calling `scrollRowToVisible(row)` when `activeRelativePath` actually changes).

### Result you see

- [ ] When another app adds or removes a file, only that row changes in the sidebar while scroll position, selected row, and closed folders stay untouched. Switching Workspaces remembers each Workspace's open folders, switching files scrolls the tree to the newly opened file, long names truncate in the middle with full-name tooltips, `chapter 2` sorts before `chapter 10`, and opening `docs/` inside a Git repo uses the repo's ignore rules and displays its branch.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "WorktreeTests|WorktreeLinkTests|BackgroundWalkAndSymlinkTreeTests|ChromeTests"`. Confirm `WorktreeWalker.walk(rootURL: repo/docs)` matches the `docs/` slice of `WorktreeWalker.walk(rootURL: repo)` and 100% of `git check-ignore` results across root `.gitignore`, ancestor `.gitignore`, `!` negations, and `.git/info/exclude`. Confirm `StatusStripModel.readGitBranch` finds the branch from a nested subfolder and a linked Git worktree, `chapter 2.md` precedes `chapter 10.md`, external additions and removals preserve scroll offset, selected row, and closed folders, per-Workspace open folders persist across switches, and `scrollRowToVisible` triggers only when `activeRelativePath` changes.
- [ ] **Live.** Open `galley/docs` in Release `Galley.app`, close two folders, scroll down, select a row, create a new file in `docs/` from Terminal, then switch to another Workspace and back. Pass predicate. Status strip shows the repository branch, ignored files stay hidden, creating the external file changes only its own row without scrolling or re-expanding closed folders, tooltips show full middle-truncated names, and switching Workspaces restores each Workspace's expanded folders.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "WorktreePerfTests|FileSystemPerfTests"`. Trunk baseline on `d21c0a0`: `git_torture` full walk p99 `3.843 ms`, 400-file `git checkout` max main-thread stall `0.869 ms`. Fail if `git_torture` walk p99 exceeds `15.0 ms` or checkout stall exceeds `16.0 ms`.
- [ ] **Operator review gate.** Operator inspects middle truncation, tooltips, natural sort, and tree stability under external file creation in Release `Galley.app` before merge.

---

## PR-14. Sidebar context menu and drag-to-folder file operations

This pull request adds create, rename, move, and Trash operations to the sidebar and requires operator review before merge.

### Depends on

- [ ] `PR-08` and `PR-13` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Workspace/SidebarFileOperations.swift` (new)
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+MovedFiles.swift`
- [ ] `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SidebarFileOperationsTests.swift` (new)
- [ ] `Tests/GalleyAppTests/FileSystem/MovedAndDeletedFileTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Implement `SidebarFileOperations` performing strictly non-overwriting, non-destructive filesystem mutations:
	- **New File:** `O_CREAT | O_EXCL` (refusing collisions without overwriting), then open the new file.
	- **New Folder:** `mkdir` (refusing collisions without overwriting) and expand the parent folder.
	- **Rename** and **Move (drag onto folder):** `renamex_np(..., RENAME_EXCL)` so an existing destination is never overwritten, with explicit same-inode (`st_dev`, `st_ino`) fallback for case-only renames on case-insensitive APFS. Reject drops onto self, a descendant folder, or the item's current parent, and refuse rename or move while a save is in-flight (`session.isBeingSaved`).
	- **Move to Trash:** `FileManager.default.trashItem(at:resultingItemURL:)` (never permanent `unlink`/`removeItem`).
- [ ] Add a right-click `NSMenu` (`NSMenuDelegate`) on `WorktreeOutlineView` with **New File**, **New Folder**, **Rename**, **Move to Trash**, **Show in Finder**, and **Copy Path** (blank-area right-clicks target the Workspace root for create, reveal, and copy).
- [ ] Add `NSOutlineView` drag source and drop destination support on `WorktreeSidebarView` allowing files (and folders) to be dragged onto folders or the Workspace root.
- [ ] Fix `WorkspaceCoordinator.rebind` and rename handling so renaming or moving the active file (or an ancestor folder containing an open file in any Workspace, including dehydrated sessions) updates `editor.fileWasMoved(to:)`, `activeFileURL`, `activeRelativePath`, `placesByFile`, `NavigationHistory` paths, and `tree.applying(changedPaths: [oldPath, newPath])` immediately while preserving unsaved edits, caret, and the full `UndoManager` stack.

### Result you see

- [ ] Right-clicking any row in the file tree offers **New File**, **New Folder**, **Rename**, **Move to Trash**, **Show in Finder**, and **Copy Path**, dragging a file onto a folder moves it cleanly, collisions refuse without overwriting, Trash never deletes permanently, and renaming the open file preserves unsaved edits and Undo.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SidebarFileOperationsTests|MovedAndDeletedFileTests|ChromeTests"`. Confirm New File and New Folder refuse collisions without touching existing bytes, Rename and drag-move refuse overwriting a different file while allowing case-only rename on APFS, Move to Trash moves items to the Trash rather than unlinking, renaming an open dirty file keeps unsaved text, caret, and `UndoManager` stack and removes the old tree row immediately, and renaming an ancestor folder rebinds open files inside it across all Workspaces.
- [ ] **Live.** In Release `Galley.app`, open a temp folder, create a file and folder via right-click, type unsaved edits into the open file, rename it via right-click, press `Cmd+Z` to verify Undo still works, drag the file into the new folder, attempt to rename onto an existing filename, and Trash a test file. Pass predicate. Edits and Undo survive rename and drag-move, collision shows a clear message without overwriting, and the Trashed file appears in macOS Trash.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "FileSystemPerfTests|WorktreePerfTests"` plus run TSan and ASan on `SidebarFileOperationsTests|MovedAndDeletedFileTests`. Trunk baseline on `d21c0a0`: external detection p99 `13.024 ms`, `git_torture` walk p99 `3.843 ms`. Fail if external detection exceeds `40.0 ms` p99, walk exceeds `15.0 ms` p99, or any TSan or ASan issue occurs.
- [ ] **Operator review gate.** Operator tests right-click menu actions, drag-to-folder, and rename-while-dirty in Release `Galley.app` before merge.

---

## PR-15. Multi-word, accent-aware, Markdown-ordered `FuzzyIndex` and `FuzzyRanker`

This pull request updates Quick Switcher search ranking in `GalleyCore`, filters hidden tree files out of `WorkspaceFuzzySearchStore`, and expands the labeled benchmark corpus. It branches directly from trunk `main` (`d21c0a0`) with no UI interaction changes.

### Depends on

- [ ] Trunk commit `d21c0a0` on `main`.

### Files

- [ ] `Sources/GalleyCore/Search/FuzzyIndex.swift`
- [ ] `Sources/GalleyCore/Search/FuzzyRanker.swift`
- [ ] `Sources/GalleyApp/Panels/WorkspaceFuzzySearchStore.swift`
- [ ] `scripts/generate-corpus.py`
- [ ] `Tests/GalleyCoreTests/Search/SearchTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/SearchLiveTests.swift`
- [ ] `Tests/GalleyCoreTests/Search/SearchPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Extend `FuzzyRanker` to split queries on whitespace into words and match every word in any order (`weekly meeting`, `meeting weekly`, and `v1 spec` all find `2026-12-01-weekly-meeting.md` and `docs/v1/SPEC.md`), ORing word bitmasks in Stage 1, summing per-word DP scores in Stage 2, and merging deduplicated ascending `highlightByteOffsets`. Treat whitespace-only queries as empty queries.
- [ ] Add NFC and NFD canonical normalization and Unicode case-folding to `FuzzyIndex` and `FuzzyRanker` with a zero-overhead ASCII fast path for `< 0x80` paths and queries, mapping normalized match offsets back to raw UTF-8 byte ranges (covering combining marks in NFD paths) so `žurnāls` finds and highlights `Žurnāls.md` regardless of on-disk normalization.
- [ ] Record `isMarkdown: Bool` per entry in `FuzzyIndex.Entry` (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`, `.mdx`) and prefer Markdown files as the tie-breaker between equal scores in `scoredComesBefore` and `emptyQueryComesBefore`.
- [ ] Filter `snapshot.relativePaths` in `WorkspaceFuzzySearchStore.index(for:snapshot:)` through `WorktreeSidebarFilter.isDisplayableFile(name:)` so files hidden from the sidebar tree never appear in Quick Switcher.
- [ ] Add space-separated queries (in-order and out-of-order) to `scripts/generate-corpus.py` (`queries_labeled.json`, expanding beyond 80), regenerate `.build/test-corpus/nav_benchmark/`, and update the hardcoded query count (`80`) and multi-word highlight assertions in `SearchTests`, `SearchLiveTests`, `SearchPerfTests`, `PanelsTests`, `PanelsPerfTests`, and `OraclesTests`.

### Result you see

- [ ] `weekly meeting`, `meeting weekly`, and `v1 spec` rank `2026-12-01-weekly-meeting.md` and `docs/v1/SPEC.md` at the top, `žurnāls` matches `Žurnāls.md` in both NFC and NFD storage, Markdown wins score ties, hidden files stay out of `Cmd+T`, and 35k search stays above 85% Top-3 accuracy and under 10 ms p99.

### Verification

- [ ] **Unit.** Run `python3 scripts/generate-corpus.py && swift test -c release --filter "SearchTests|SearchLiveTests|PanelsTests|OraclesTests/testOracle5"`. Confirm multi-word out-of-order matches, NFC and NFD accent matching (`žurnāls` against NFC and NFD `Žurnāls.md`) with valid UTF-16 highlight ranges, Markdown winning equal-score ties, hidden tree files excluded from `WorkspaceFuzzySearchStore`, and Top-3 accuracy at or above `85.0%` across the expanded labeled corpus (including all new space-separated queries).
- [ ] **Live.** Launch Release `Galley.app` on the `galley` repository, press `Cmd+T`, type `v1 spec`, `spec v1`, and a query matching an NFD-named `Žurnāls.md` in a temp folder alongside a hidden non-displayable file. Pass predicate. `docs/v1/SPEC.md` ranks top for both word orders, `Žurnāls.md` matches and highlights cleanly, and hidden files do not appear.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "SearchPerfTests|PanelsPerfTests"`. Trunk baseline on `d21c0a0`: `FuzzyIndex` init 35k p99 `3.304 ms`, `FuzzyRanker` adaptive 35k p99 `1.937 ms` (Top-3 `91.2%`), `QuickSwitcherPanel.updateQuery` p99 `2.151 ms`. Fail if `FuzzyRanker` or `QuickSwitcherPanel.updateQuery` p99 exceeds `10.0 ms`, `FuzzyIndex` init exceeds `15.0 ms`, or Top-3 drops below `85.0%`.

---

## PR-16. `Cmd+T` open Workspaces, `#` heading switcher, and keyboard outline navigation

This pull request changes Quick Switcher rows, `#` heading mode, and keyboard outline navigation and requires operator review before merge.

### Depends on

- [ ] `PR-08` and `PR-15` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Panels/PanelModels.swift`
- [ ] `Sources/GalleyApp/Panels/QuickSwitcherPanel.swift`
- [ ] `Sources/GalleyApp/Panels/PanelCoordinator.swift`
- [ ] `Sources/GalleyApp/Chrome/DocumentSymbolsView.swift`
- [ ] `Sources/GalleyApp/Chrome/FloatingOutlinePopoverView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/JumpAndOutlineTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V11OraclesTests.swift`

### Change

- [ ] Expose MRU Workspace ordering (`recentWorkspaceIDs`) on `WorkspaceCoordinator` and record file visits cleanly so the previously viewed file within a folder Workspace always ranks first when returning.
- [ ] Introduce a typed `QuickSwitcherTarget` (`.workspace(id:)`, `.file(relativePath:)`, `.heading(DocumentSymbol)`) on `QuickSwitcherRowModel`:
	- Include all open Workspaces in `Cmd+T` (searchable by title and path on non-empty queries). On an empty query, list open Workspaces first in MRU order and exclude the active file on screen so `Cmd+T` followed by `Return` switches straight back to the previous file (whether another Workspace or the prior file in the same Workspace).
	- Detect a leading `#` in `QuickSwitcherPanel.updateQuery` to list headings of the active document (including standalone and scratch documents with no Worktree), filtering by multi-word and accent-aware fuzzy matching on `symbol.title`, and jumping via `jumpToSymbol(_:)` on `Return` or click (recording `NavigationHistory`).
	- Keep `V11OraclesTests.testOracle1NoScreenShowsLeftoverCopy` green with clean Workspace and heading row copy.
- [ ] Add full keyboard navigation to both `DocumentSymbolsView` and `FloatingOutlinePopoverView`:
	- Capture the starting `(selection, readingPosition)` when outline keyboard navigation begins.
	- Moving with Up and Down arrows calls `previewSymbol(_:)` (guarded by `isApplyingSelectionProgrammatically`) to jump the editor live without stealing focus from the outline and without pushing `NavigationHistory`.
	- Pressing `Return` commits the jump (pushing the captured origin to `NavigationHistory`), focuses the editor, and dismisses the floating popover.
	- Pressing `Esc` restores the exact captured `(selection, readingPosition)`, focuses the editor, and dismisses the floating popover.

### Result you see

- [ ] Pressing `Cmd+T` and `Return` toggles straight back to the previous file or Workspace, typing a Workspace name switches to it, typing `#` lists and jumps to headings of the open document, and navigating either outline with arrow keys previews each heading live while `Return` enters the text and `Esc` returns to where you started.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "PanelsTests|ChromeTests|JumpAndOutlineTests|V11OraclesTests/testOracle1"`. Confirm empty-query `Cmd+T` puts other open Workspaces first in MRU order, omits the on-screen file, switches back to the previous file on Return (both across Workspaces and within one folder Workspace), fuzzy-matches open Workspaces by name, lists and jumps to headings on `#` (including in standalone files), and drives Up and Down live preview, Return commit (with `NavigationHistory` push), and Esc exact restore in both `DocumentSymbolsView` and `FloatingOutlinePopoverView`.
- [ ] **Live.** In Release `Galley.app`, open two Workspaces and two files, press `Cmd+T` then `Return` twice to ping-pong between the two files, press `Cmd+T`, type `#` and a heading word, press `Return`, then focus the outline, step down three headings with Down arrow, press `Esc` (verify return to prior line), step again, and press `Return`. Pass predicate. Every step matches without focus loss or leftover copy, and `Cmd+[` returns to the pre-heading place after Return.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "PanelsPerfTests"`. Trunk baseline on `d21c0a0`: `QuickSwitcherPanel.updateQuery(80q x 35k)` p99 `2.151 ms`. Fail if p99 exceeds `10.0 ms`.
- [ ] **Operator review gate.** Operator tests `Cmd+T` ping-pong, `#` headings, and keyboard outline preview, Esc, and Return in Release `Galley.app` before merge.

---

## PR-17. List alignment via `ConcealmentPlan`

This pull request fixes list continuation and tabbed sub-item alignment across both view modes and requires operator review before merge.

### Depends on

- [ ] `PR-01` and `PR-07` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/ConcealmentTypes.swift`
- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyContentStorageDelegate.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/ListAlignmentTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Record hidden structural list indentation in `ConcealmentPlan` (not in drawing code) via a dedicated `ConcealedDelimiterKind.listIndentation`:
	- Conceal leading spaces and tabs before ordered list markers (`\t1. item`) so visible markers start cleanly at their target column instead of jumping on 28 pt default tab stops.
	- Conceal structural leading spaces and tabs on continuation lines (manual wraps and subsequent paragraphs inside any unordered, ordered, or task list item) up to the enclosing item's CommonMark `contentColumn`.
	- Preserve relative indentation inside `indented_code_block` and fenced code blocks within a list item. When a single `\t` crosses `contentColumn` into indented code, conceal the `\t` and record the leftover visual column offset (`(tabEnd - contentColumn)`) on the line's list descriptor so `firstLineHeadIndent` preserves exact code shape without breaking same-length storage.
- [ ] Propagate the enclosing `ListItemDescriptor` (ordered marker width, task checkbox slot, depth, and leftover code-tab offset) to every continuation line inside `GalleyContentStorageDelegate.resolveListContext`, and configure 4-space-equivalent tab stops on list paragraph styles so revealed markers with tabs do not jump to 28 pt tab stops.
- [ ] Update `GalleyLayoutFragment.checkboxVisualRect` so ordered task checkbox placement measures from `markerRange.lowerBound` after concealed leading indentation, scaling cleanly with `PR-01`'s `textScale`.

### Result you see

- [ ] Every line of a list item starts at the exact same `x` coordinate within 0.5 pt across auto-wrapped and manually wrapped lines, spaces and tabs, bullets, numbers, and tasks, three levels deep (including `docs/v1.3/SPEC.md` itself), while indented code inside a list item keeps its indentation shape.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ListAlignmentTests|ConcealmentTests|EditorTests/testTier1Unordered|EditorTests/testTier1GFMTask"`. Confirm via rendered glyph and fragment `x` coordinates (`Shot` and `NSTextLayoutFragment` line fragments) that the first visible letter of every line of an item shares the same `x` within `0.5 pt`, three levels deep, across spaces, tabs, mixed markers, multi-digit ordered lists, tasks, auto-wraps, and manual wraps in both Technical IDE and Monospace Writer modes and at 80%, 100%, and 200% scale. Confirm indented code inside a list item preserves its relative indentation and confirm byte-identical round-trip save.
- [ ] **Live.** Open `docs/v1.2/SPEC.md` and `docs/v1.3/SPEC.md` (which use tab-indented nested lists) in Release `Galley.app` in both view modes and inspect wrapped and nested items at 100% and 200%. Pass predicate. Visual left edges of every line within each item align cleanly with zero 6 to 46 pt tab drift, indented code blocks keep their relative indent, and moving the caret through markers keeps scroll jump at `0.00 pt`.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConcealmentPerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: `ConcealmentPlan` per-move p99 `0.066 ms`, typing p99 `7.114 ms`, conceal toggle median `1.185 ms`. Fail if `ConcealmentPlan` p99 exceeds `0.5 ms`, typing p99 exceeds `16.0 ms`, or toggle median exceeds `2.0 ms`.
- [ ] **Operator review gate.** Operator inspects Light and Dark screenshots of nested tab-indented lists, numbered lists, task lists, and indented code inside lists before merge.

---

## PR-18. Marker-aware `Cmd+Left`, Backspace, `Option+Delete`, and selection wrapping

This pull request changes keyboard editing interactions around Markdown markers and inline styles and requires operator review before merge.

### Depends on

- [ ] `PR-09` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Navigation.swift` (new)
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Deletion.swift` (new)
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Formatting.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`
- [ ] `Tests/GalleyCoreTests/Editing/MarkerKeysEditingTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V12OraclesTests.swift`

### Change

- [ ] Add pure `MarkdownEditAssistant` helpers in `GalleyCore/Editing/` (reusing `MarkdownLinePrefix`, `ListWalk`, `MarkdownInlineRun`, and `MarkdownEmphasis`):
	- **Smart `Cmd+Left`:** on the first visual line of a paragraph, compute `textStart` behind the line's list marker, checkbox, blockquote `>`, or ATX `#` prefix. The first press stops at `textStart`, and the second press goes to line offset `0`. Keep standard visual-line-start behavior on wrapped lines after the first visual line.
	- **Smart Backspace:** when the selection is empty at `prefix.contentStart` (outside literal code and frontmatter), remove the entire list marker plus checkbox (maintaining sibling numbering via `ListWalk`) or one level of `>` in one undoable `MarkdownEditPlan`.
	- **Smart `Option+Delete`:** when deleting backward across a styled inline span (`**bold**`, `*italic*`, `~~strike~~`, `` `code` ``), remove the enclosing marks when the whole span content is deleted or close them flush against the remaining word so no orphan `**` remains.
	- **Wrap selection:** when typing `*`, `` ` ``, `(`, or `[` over a non-empty selection (outside marked IME text and yank), wrap the selection with the matching pair (`*...*`, `` `...` ``, `(...)`, `[...]`) keeping the inner text selected (so pressing `*` twice produces `**word**`) as one undo step.
- [ ] Wire `moveToLeftEndOfLine(_:)`, `moveToBeginningOfLine(_:)` (plus `*AndModifySelection`), `deleteBackward(_:)`, `deleteWordBackward(_:)`, and `insertText(_:replacementRange:)` in `GalleyTextView` and `GalleyTextView+MarkdownEditing.swift`, strictly guarded by `!hasMarkedText()`. Verify `NoLostTextSession` random-editing oracle stays compatible with smart Backspace.

### Result you see

- [ ] `Cmd+Left` stops cleanly at item text before jumping to line start on the second press, Backspace at item start removes the whole marker or one quote level, `Option+Delete` after a bold word leaves no stray `**`, and typing `*`, `` ` ``, `(`, or `[` over selected text wraps it in one undo step.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "MarkerKeysEditingTests|MarkdownEditingEditorTests|ListStructureOracleTests|InputTests/testAll15Spike6"`. Confirm every case for `Cmd+Left` (and `Shift+Cmd+Left`), Backspace on bullets, numbers, tasks, and nested quotes, `Option+Delete` on single-word and multi-word bold, italic, code, and strikethrough spans, selection wrapping for `*`, `` ` ``, `(`, and `[` (including double `*` producing `**word**`), single-step Undo for every edit, and zero interference with dead keys, Option keys, or CJK IME composition (`hasMarkedText()`).
- [ ] **Live.** In Release `Galley.app`, type `- [x] **hello world**` and `> > quoted`, test `Cmd+Left` twice, Backspace at text start, `Option+Delete` after `**bold**`, and selecting a word and pressing `*`, `` ` ``, `(`, `[`, plus `Cmd+Z` after each. Pass predicate. Every keystroke behaves as specified, `Cmd+Z` cleanly reverses each action in one step, and dead-key and IME composition remain unaffected.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditingPerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: Enter on `hostile_50k` p99 `0.017 ms`, bold on `hostile_50k` p99 `0.212 ms`, typing p99 `7.114 ms`. Fail if new edit-plan helpers exceed `1.0 ms` p99 or typing p99 exceeds `16.0 ms`.
- [ ] **Operator review gate.** Operator tests `Cmd+Left`, Backspace, `Option+Delete`, and selection wrapping in Release `Galley.app` before merge.

---

## PR-19. Rich copy HTML table borders and alignment and real RTF table rows

This pull request changes **Copy Rendered Rich Text** table output and requires operator review in Mail, Pages, and Google Docs before merge.

### Depends on

- [ ] `PR-07` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Clipboard/ClipboardTypes.swift`
- [ ] `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`
- [ ] `Sources/GalleyCore/Clipboard/HTMLRenderer.swift`
- [ ] `Sources/GalleyCore/Clipboard/RTFRenderer.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardTests.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardLiveTests.swift`

### Change

- [ ] Add `alignments: [PipeTableColumnAlignment]` to `RichTextBlock.table(alignments:headers:rows:)` in `ClipboardTypes.swift`.
- [ ] Parse `pipe_table_align_left` and `pipe_table_align_right` from `pipe_table_delimiter_cell` in `MarkdownRichTextExtractor.extractPipeTable`, slicing column alignments accurately when a partial row selection omits leading columns.
- [ ] Update `HTMLRenderer.swift` to emit inline table styles (preserved by Mail, Google Docs, and Pages): `<table style="border-collapse:collapse;">`, `<th>` and `<td>` with `border:1px solid #d0d7de;padding:6px 12px;` plus `text-align:left|center|right;` (and `font-weight:600;` on `<th>`).
- [ ] Replace tab-separated table paragraphs in `RTFRenderer.swift` with real 7-bit ASCII RTF table rows (`\trowd\trgaph108`, `\trhdr` on header row, `\clbrdrt`/`\clbrdrl`/`\clbrdrb`/`\clbrdrr` borders using a border color in `\colortbl`, normalized `\cellx` boundaries per column, `\pard\plain\intbl` plus `\ql`/`\qc`/`\qr` alignment, `\cell`, and `\row`), normalizing column counts across all rows so `NSAttributedString(rtf:)` and Pages parse every row cleanly.
- [ ] Update table HTML assertions in `ClipboardTests.swift` (`L252`, `L256-274`, `L282-284`, `L534`) and add `NSTextTableBlock` row, column, border, and alignment round-trip assertions on both `NSAttributedString(rtf:)` and `NSAttributedString(html:)` in `ClipboardLiveTests.swift`.

### Result you see

- [ ] Copying a pipe table with `Cmd+Shift+C` produces bordered, aligned HTML tables and real RTF tables that paste with intact rows, columns, borders, and column alignment into Mail, Pages, and Google Docs.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ClipboardTests|ClipboardLiveTests"`. Confirm all 29 trial tables still produce identical cell text to cmark-gfm, HTML contains inline `border-collapse`, cell borders, and `text-align` matching left, center, and right alignment (including partial-column selections), RTF stays 100% 7-bit ASCII, and `NSAttributedString(rtf:)` and `NSAttributedString(html:)` decode real `NSTextTableBlock` rows, columns, borders, and `NSParagraphStyle.alignment`.
- [ ] **Live.** In Release `Galley.app`, select a Markdown table with left, center, and right aligned columns plus inline bold, code, and links, press `Cmd+Shift+C`, and paste into Apple Mail, Apple Pages, and Google Docs. Pass predicate. All three apps preserve rows, columns, visible borders, and left, center, and right alignment with zero dropped cells or broken tabs.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ClipboardPerfTests|InputPerfTests/testLiveCmdShiftC"`. Trunk baseline on `d21c0a0`: `ClipboardPerfTests` 1,000-line slice p99 `1.739 ms`, live `Cmd+Shift+C` pasteboard write p99 `2.699 ms`. Fail if either p99 exceeds `10.0 ms`.
- [ ] **Operator review gate.** Operator confirms pasted table appearance in Mail, Pages, and Google Docs before merge.

---

## PR-20. WCAG 4.5:1 small-text contrast and Increase Contrast palettes

This pull request adjusts text and border colors across all Light and Dark palettes, adds Increase Contrast support, and requires operator review before merge.

### Depends on

- [ ] `PR-01` and `PR-07` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Chrome/AppearanceController.swift`
- [ ] `Sources/GalleyApp/Chrome/ChromePalette.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/MatchHighlights.swift`
- [ ] `Sources/GalleyApp/Panels/PanelModels.swift`
- [ ] `Sources/GalleyApp/Panels/QuickSwitcherPanel.swift`
- [ ] `Sources/GalleyApp/Banner/ConflictBannerView.swift`
- [ ] `Sources/GalleyApp/Banner/FindBarControls.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ContrastAuditTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/SelectionVisibilityTests.swift`

### Change

- [ ] Fix every small-text foreground and background token pair currently below `4.5:1` across `ChromePalette`, `GalleyEditorTheme`, `PanelPalette`, and `BannerPalette` (including `mutedText`, `dimText`, `mutedLineNumber`, `headingBadgeText`, `accentBlue` on popover selection, `dirtyAmber`, `revealedDelimiterColor`, `fencedCodeDelimiterColor`, `fencedCodeLanguageBadgeColor`, `tableDelimiterColor`, `frontmatterFence`, `imageColor`, `PanelPalette` placeholder, disabled, and selected-highlight tokens, and `sheetGutterText`) so every small-text pair reaches at least `4.5:1` in Light and Dark. Keep `gutterMarkerColor` (`#` and `>` marks) quiet by default as v1 decided.
- [ ] Add Increase Contrast support across all palettes and views:
	- Resolve explicit `.light` and `.dark` in `AppearanceController` to `.accessibilityHighContrastAqua` and `.accessibilityHighContrastDarkAqua` when `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast` is true, and observe `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` to refresh live.
	- Update `bestMatch(from:)` in `ChromePalette.adaptiveColor`, `GalleyTextView.viewDidChangeEffectiveAppearance()`, `QuickSwitcherPanel`, and `MatchHighlights` to include `[.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]`.
	- Supply stronger text colors, stronger borders, and high-contrast `#` and `>` `gutterMarkerColor` tokens (at least `4.5:1`) under high-contrast appearances.
- [ ] Add `ContrastAuditTests.swift` enumerating and computing exact WCAG 2.1 relative-luminance contrast for every rendered small-text pair across Light, Dark, Increase Contrast Light, and Increase Contrast Dark (plus asserting high-contrast `#` and `>` marks exceed `4.5:1` and borders strengthen). Update `SelectionVisibilityTests.testFillsWithoutASelectionLookAsTheyAlwaysDid` so high-contrast appearances test against their own strengthened tokens while normal Light and Dark fills stay unchanged.

### Result you see

- [ ] Every small text label, line number, code badge, table delimiter, and panel hint meets WCAG 4.5:1 contrast in Light and Dark, `#` and `>` gutter marks stay quiet by default, and turning on macOS **Increase Contrast** switches colors, borders, and `#` and `>` marks live to a stronger palette.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ContrastAuditTests|ChromeTests|SelectionVisibilityTests|FindDrawingEditorTests"`. Confirm 100% of small-text pairs pass `>= 4.5:1` in Light, Dark, Increase Contrast Light, and Increase Contrast Dark, `gutterMarkerColor` stays quiet in standard modes and reaches `>= 4.5:1` under Increase Contrast, and selection visibility contrast (`>= 1.3`, `>= 1.2` unfocused table header) still holds in all four appearances.
- [ ] **Live.** Launch Release `Galley.app` and toggle macOS **System Settings > Accessibility > Display > Increase Contrast** (and Light and Dark appearance) with editor, sidebar, outline, Find bar, Quick Switcher, and Conflict banner open. Pass predicate. Every window view, border, and `#` and `>` gutter mark updates immediately with zero stale layer colors and zero TextKit 1 fallbacks.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ChromePerfTests/testHostile50kLine25000AppearanceSwitchPerformance"`. Trunk baseline on `d21c0a0`: live Light and Dark switch p99 `12.826 ms`. Fail if appearance switch p99 exceeds `16.0 ms`.
- [ ] **Operator review gate.** Operator inspects Light, Dark, Increase Contrast Light, and Increase Contrast Dark screenshots across editor, sidebar, panels, and banners before merge.

---

## PR-21. Full `StrippedProseProjection` editor accessibility, writes, table word frames, attributes, and rotors

This pull request updates the locked v1 section 2.2 accessibility mapping, implements safe cross-process correction writes, custom rotors, and table word frames, and requires operator review before merge.

### Depends on

- [ ] `PR-09`, `PR-17`, `PR-18`, and `PR-20` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyCore/Concealment/StrippedProseProjection.swift`
- [ ] `Sources/GalleyCore/Concealment/ProseDiffWriter.swift` (new)
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `scripts/ax-inspect.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ProseDiffWriterTests.swift` (new)
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/AccessibilityEditorTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Add an assistive projection mode in `ConcealmentPlan` and `EditorDocumentState.accessibilityProseProjection()`:
	- Only a caret (`selection?.isEmpty == true`) opens marks for assistive tools. A non-empty selection holds prose steady without shifting offsets. A caret inside a link still exposes the raw link.
	- Keep `[ ]` and `[x]` in assistive prose for task list items so VoiceOver distinguishes open and finished tasks, without changing the file, screen, or clipboard copy.
	- Post `NSAccessibility.post(element: textView, notification: .valueChanged)` whenever caret movement opens or closes a concealed mark.
- [ ] Implement pure `ProseDiffWriter` in `GalleyCore/Concealment/` comparing old and new assistive prose word-by-word and emitting minimal raw Markdown edits that leave untouched hidden marks (`**`, `*`, `[](url)`, `\`, etc.) intact and place text inserted at the start of a list item behind its marker.
- [ ] Route **every** text, range, line, frame, point, and selection accessibility method on `GalleyTextView` through `StrippedProseProjection` in both directions:
	- `accessibilityLine(for:)`, `accessibilityRange(forLine:)`, `accessibilityInsertionPointLineNumber()`, `accessibilityRange(forIndex:)`, `accessibilityStyleRange(forIndex:)`, `accessibilitySharedCharacterRange()`, `accessibilitySelectedTextRanges()`, and `setAccessibilitySelectedTextRanges(_:)`.
	- `accessibilityFrame(for:)` mapping prose ranges to screen rectangles, delegating finished pipe-table rows to `PipeTableLayoutEngine.boxes(ofSource:in:cardRect:theme:)` so table words report real on-screen frames.
	- `accessibilityRange(for point:)` mapping screen points via `GalleyEditorController.hitTestUTF16Offset(atViewPoint:)` and rendered table hit-testing back to prose ranges.
	- `setAccessibilityValue(_:)` and `setAccessibilitySelectedText(_:)` routed through `ProseDiffWriter` and Galley's undoable edit path.
- [ ] Populate real per-run attributes in `accessibilityAttributedString(for:)` (bold, italic, and heading fonts in `.accessibilityFont`, `.accessibilityHeadingLevel` on headings, `.accessibilityLink` and `.accessibilityUnderline` on links, `.accessibilityStrikethrough` on strikethrough and completed tasks) using `ConcealmentPlan.semanticSpans`.
- [ ] Implement `accessibilityCustomRotors()` (`NSAccessibilityCustomRotorItemSearchDelegate`) on `GalleyTextView` for `.heading`, `.link`, and `.table`, returning `NSAccessibilityCustomRotorItemResult` with prose-coordinate `targetRange`.
- [ ] Extend `scripts/ax-inspect.swift` with checks for `AXBoundsForRange`, `AXLineForIndex`, `AXRangeForLine`, `AXRangeForPosition`, `AXAttributedStringForRange` attributes, `AXCustomRotors`, and a cross-process write mode (`AXSelectedText` and `AXValue` word replacement) asserting a one-line diff touching only the replaced word.

### Result you see

- [ ] VoiceOver and correction tools read clean prose with task `[ ]` and `[x]` states, exact word frames (including inside pipe tables), accurate lines, real bold, link, and heading attributes, and heading, link, and table rotors. Replacing a word through macOS Accessibility from a second process changes only that word in a one-line diff while leaving `**`, links, and list markers intact.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ProseDiffWriterTests|AccessibilityEditorTests|ConcealmentTests|EditorTests/testTier1Symmetric"`. Confirm in a fixture containing links, bold, lists, tasks (`[ ]` and `[x]`), a pipe table, a quote, and emoji that every word's `accessibilityFrame(for:)` matches its actual rendered box on screen, `accessibilityLine(for:)` and `accessibilityRange(forLine:)` contain that word, `accessibilityRange(for point:)` round-trips, non-empty selection does not reveal marks while a caret inside a link does, `.valueChanged` posts on caret reveal and collapse, `accessibilityAttributedString(for:)` exposes real bold, link, and heading attributes, custom rotors enumerate every heading, link, and table, and `setAccessibilityValue` and `setAccessibilitySelectedText` edits produce a one-line diff preserving all hidden marks and list markers.
- [ ] **Live.** Launch Release `Galley.app` on a temp Git-tracked fixture containing links, bold, lists, tasks, a pipe table, a quote, and emoji, then run the expanded `swift scripts/ax-inspect.swift <pid>` from a second process to audit frames, lines, attributes, rotors, and replace one word inside bold text and one word beside a link via `AXUIElementSetAttributeValue`, save, and run `git diff`. Pass predicate. `ax-inspect.swift` exits `0`, every word frame and line check passes, and `git diff` touches only the replaced word on its single line with all `**` and `[](url)` marks intact.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConcealmentPerfTests|EditorPerfTests"`. Trunk baseline on `d21c0a0`: `ConcealmentPlan` per-move p99 `0.066 ms`, typing p99 `7.114 ms`. Fail if normal typing without assistive queries regresses above `16.0 ms` p99 or `ConcealmentPlan` per-move exceeds `0.5 ms` p99. (Note: 50k-line typing with active VoiceOver is explicitly scoped to v1.4 section 1.9.)
- [ ] **Operator review gate.** Operator runs `ax-inspect.swift` and tests VoiceOver rotor navigation (headings, links, tables) plus a live correction edit in Release `Galley.app` before merge.

---

## PR-22. Shared focus in Quick Switcher and Command Palette and Find and Conflict announcements

This pull request completes VoiceOver usability for panels, Find, and Conflict banners and requires operator review before merge.

### Depends on

- [ ] `PR-11`, `PR-16`, and `PR-21` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Panels/FloatingPanelShell.swift`
- [ ] `Sources/GalleyApp/Panels/QuickSwitcherPanel.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPalettePanel.swift`
- [ ] `Sources/GalleyApp/Banner/FindBarView.swift`
- [ ] `Sources/GalleyApp/Banner/ConflictBannerView.swift`
- [ ] `Sources/GalleyApp/Banner/FileDeletedBannerView.swift`
- [ ] `Sources/GalleyApp/Banner/NoticeBannerView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsAccessibilityTests.swift` (new)
- [ ] `Tests/GalleyAppTests/Banner/BannerTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`

### Change

- [ ] Wire `accessibilitySharedFocusElements` between `searchField` (including its active field editor `NSTextView` in `PanelSearchTextField`) and `tableView` in both `QuickSwitcherPanel` and `CommandPalettePanel`, add explicit `accessibilityLabel` on both search fields, verify clean VoiceOver row traversal inside `NSTableRowView`, and announce filtered result count changes when results update.
- [ ] Announce Find match count changes in `FindBarView` via `NSAccessibility.post(element: notification: .announcementRequested, userInfo: ...)` when queries return matches, reach zero matches, or step between matches (coordinating cleanly with Replace All question and skipped-count announcements).
- [ ] Announce `ConflictBannerView` appearance (as well as `FileDeletedBannerView` and `NoticeBannerView` appearances) via `.announcementRequested` (`.high` priority) when transitioning from hidden to visible, and verify every banner action button (**View Diff**, **Reload from Disk**, **Keep My Edits**) is exposed and reachable through VoiceOver from `GalleyEditorScrollView.accessibilityChildren()`.

### Result you see

- [ ] With VoiceOver on, arrowing through Quick Switcher or Command Palette reads the highlighted row while typing continues in the search field, Find speaks the live match count, and an external edit on a dirty file announces the conflict banner and lets VoiceOver reach and trigger its actions.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "PanelsAccessibilityTests|BannerTests|FindEditorTests"`. Confirm `searchField` and its field editor expose `tableView` in `accessibilitySharedFocusElements` for both Quick Switcher and Command Palette, confirm Find posts an announcement with the match count on query and step updates (via injectable announcement observer), and confirm showing `ConflictBannerView` posts a high-priority announcement and exposes all three action buttons in `GalleyEditorScrollView.accessibilityChildren()`.
- [ ] **Live.** Enable VoiceOver on Release `Galley.app` and execute the v1.3 Oracle 6 workflow eyes-free: press `Cmd+T` to open a file, use `#` or the heading rotor to jump to a heading, edit a word, modify the file externally from Terminal to trigger the conflict banner, hear the announcement, navigate to **View Diff**, **Keep My Edits**, or **Reload from Disk**, and resolve the conflict. Pass predicate. Every panel selection, Find match count, and conflict banner appearance speaks clearly and every action completes via keyboard and VoiceOver alone.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "PanelsPerfTests|BannerPerfTests"`. Trunk baseline on `d21c0a0`: Quick Switcher `updateQuery` p99 `2.151 ms`, conflict banner show and layout p99 `1.410 ms`. Fail if Quick Switcher p99 exceeds `10.0 ms` or conflict banner layout exceeds `5.0 ms`.
- [ ] **Operator review gate.** Operator performs the live VoiceOver "By ear" walkthrough on Release `Galley.app` before merge.

---

## PR-23R. v1.3 release oracle gate, SPEC lock, and plan cleanup

This pull request proves all v1 through v1.3 acceptance oracles on Release `Galley.app`, locks `docs/v1.3/SPEC.md`, deletes `docs/v1.3/PLAN.md`, and requires operator review before merge and tagging `v1.3.0`.

### Depends on

- [ ] `PR-01` through `PR-22` merged to `main`.

### Files

- [ ] `Tests/GalleyAppTests/Oracles/V13OraclesTests.swift` (new)
- [ ] `scripts/verify-oracles.sh`
- [ ] `docs/v1.3/SPEC.md` (update status from Draft to Locked and keep permanently)
- [ ] `docs/v1.3/PLAN.md` (delete once every v1, v1.1, v1.2, and v1.3 oracle passes)

### Change

- [ ] Create `Tests/GalleyAppTests/Oracles/V13OraclesTests.swift` proving all six v1.3 acceptance oracles from SPEC section 3 plus section-specific gates:
	- **Oracle 1 (Mac).** Menu audit verifying every standard Mac menu item plus opening three files via `open(_ urls:)`, drop, Dock document types, and `galley` CLI.
	- **Oracle 2 (Size).** Run the v1.2 space, reading-position, and selection visibility oracles at 80%, 100%, and 200% `textScale` (plus 3x `Cmd++` restart persistence and 200% no-clipping in a 1000 pt window).
	- **Oracle 3 (Return).** Quit and restart verifying window frame, sidebar width, files and outline split, Workspaces, open files, per-Workspace view mode and outline visibility, caret, and reading position.
	- **Oracle 4 (Links).** GFM 6.9 bare-address examples across style, click, and rich copy, plus policy proof that `.command` and `.app` links never execute.
	- **Oracle 5 (Alignment).** First letter of every line of an item shares the same `x` within `0.5 pt`, three levels deep, across spaces, tabs, numbers, and tasks.
	- **Oracle 6 (By ear).** Automated AX checks for word frames (including tables), line containment, word-diff writes, task states, rotors, real attributes, shared focus, Find and conflict announcements, and exhaustive 4.5:1 contrast audit across Light, Dark, and Increase Contrast.
- [ ] Extend `scripts/verify-oracles.sh` with `V13_CLAUSES`, `v13_tests` in `TEST_GROUPS`, expanded `ax-inspect.swift` second-process write and frame audit step in full mode, `hostile_50k.md` spellcheck typing perf gate (`<= 16 ms` p99), and `v1_3_oracles` reporting in `.build/oracle-report.json`.
- [ ] Update `docs/v1.3/SPEC.md` from **Draft** to **Locked** and delete `docs/v1.3/PLAN.md` once all v1, v1.1, v1.2, and v1.3 acceptance oracles pass.

### Result you see

- [ ] Running `./scripts/verify-oracles.sh` proves every acceptance oracle across v1, v1.1, v1.2, and v1.3 against Release `Galley.app` with TSan, ASan, `xctrace`, cross-process `ax-inspect.swift`, and Light, Dark, and Increase Contrast screenshots, leaving `docs/v1.3/SPEC.md` locked and removing this temporary plan file.

### Verification

- [ ] **Unit.** Run `./scripts/run-with-watchdog.sh -- swift test -c release --filter "OraclesTests|V11OraclesTests|V12OraclesTests|V13OraclesTests"`. Confirm zero failures and zero skips.
- [ ] **Live.** Run full `./scripts/verify-oracles.sh` (including `xctrace-audit.sh`, TSan, ASan, expanded `ax-inspect.swift`, and screenshots) on a quiet Mac running the newest macOS, verify green CI on `macos-15` and `macos-26`, and perform the manual VoiceOver eyes-free check (Oracle 6) and real Mail, Pages, and Google Docs paste check (1.12). Pass predicate. `.build/oracle-report.json` reports `PASS` for every oracle across v1, v1.1, v1.2, and v1.3, zero TSan races, zero ASan errors, and zero AppKit links in `GalleyCore`.
- [ ] **Perf.** Verify all `OSSignposter` intervals in `.build/xctrace-summary.json` and all `*PerfTests` release budgets against `d21c0a0` baselines: typing p99 at or below `16.0 ms` (both spelling off and spelling on), scroll hitches above `16.67 ms` at `0`, same-wrap scroll jump at `0.00 pt`, Quick Switcher 35k p99 at or below `10.0 ms` with Top-3 at or above `85.0%`, Find 50k p99 at or below `10.0 ms`, Workspace switch max at or below `50.0 ms`, footprint drift at or below `15.0 MiB`, and open FD delta at or below `0`.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, `.build/xctrace-summary.md`, screenshots, and the live VoiceOver walkthrough before approving `PR-23R` and releasing `v1.3.0`.

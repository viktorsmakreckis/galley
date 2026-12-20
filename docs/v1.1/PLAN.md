# Galley v1.1 implementation plan

This plan turns [docs/v1.1/SPEC.md](SPEC.md) into 8 small, verifiable pull requests (`PR-17` through `PR-24`) for `/Users/viktorsm/projects/galley` on branch `main`, starting from the v1.0 baseline (`PR-01` through `PR-16`). Each pull request delivers one cohesive change with explicit dependencies, allowed file paths, an observable result, and three verification gates (unit, live, and performance).

Do not write code from this plan until the operator approves execution.

## What changes

Galley v1.1 refines visual polish, adds native System/Light/Dark appearance support, expands Tier 1 Markdown rendering on top of the existing dual-grammar Tree-sitter engine, and rounds out everyday writing workflows without regressing any v1.0 acceptance oracle.

- `GalleyCore` remains pure Swift with zero AppKit links. It gains `AppearancePreference`, expanded `CommandId` cases, Tier 1 Markdown classification inside `ConcealmentPlan` and `StrippedProseProjection`, shared `LinkTargetResolver` and `LinkReferenceDefinitionIndex`, pure `MarkdownEditAssistant`, and `DocumentSearchEngine`.
- `GalleyApp` cleans up spike-era badges and copy across titlebar chrome and floating panels, replaces hardcoded `.darkAqua` styling with adaptive Light/Dark palettes, renders Tier 1 Markdown constructs inside same-length TextKit 2 paragraphs and `GalleyLayoutFragment`, adds `Cmd+Click` link following and clickable task checkboxes, wires smart Enter/Tab and formatting shortcuts, adds an inline Find & Replace bar with empty-`renderingAttributes` match highlighting, and adds `New File`, `Save As…`, and unsaved-changes confirmation sheets.
- Verification tests and `scripts/verify-oracles.sh` re-prove all six v1.0 oracles plus the v1.1 acceptance gates against Release `Galley.app`.

Out-of-scope items from section 4 of [docs/v1/SPEC.md](../v1/SPEC.md) and section 4 of [docs/v1.1/SPEC.md](SPEC.md) (including all Tier 2 Markdown features: indented code blocks, link reference definitions, GFM callouts, HTML tags/entities, LaTeX math, and fenced code syntax highlighting) stay excluded across every pull request.

## Landing order and scope summary

| PR | Title | Depends on | Branch base | Review gate | Allowed paths |
| --- | --- | --- | --- | --- | --- |
| `PR-17` | Chrome, badge, and panel copy cleanup | v1.0 `main` (`PR-16`) | `main` | Yes | `Sources/GalleyApp/Chrome/PathBreadcrumbBar.swift`, `Sources/GalleyApp/Chrome/ChromePalette.swift`, `Sources/GalleyApp/Chrome/FloatingOutlinePopoverView.swift`, `Sources/GalleyApp/Panels/QuickSwitcherPanel.swift`, `Sources/GalleyApp/Panels/CommandPalettePanel.swift`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Sources/GalleyApp/Panels/PanelModels.swift`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Panels/**` |
| `PR-18` | System, Light, and Dark appearance support | `PR-17` | `main` after `PR-17` | Yes | `Sources/GalleyCore/Domain/**`, `Sources/GalleyCore/Commands/**`, `Sources/GalleyApp/Chrome/**`, `Sources/GalleyApp/Editor/EditorTheme.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Panels/**`, `Sources/GalleyApp/Banner/**`, `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyCoreTests/Domain/**`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Panels/**`, `Tests/GalleyAppTests/Input/**` |
| `PR-19` | Tier 1 Markdown concealment and TextKit 2 rendering (lists, task lists, rules, tables, frontmatter, autolinks, escapes) | `PR-18` | `main` after `PR-18` | Yes | `Sources/GalleyCore/Concealment/**`, `Sources/GalleyApp/Editor/**`, `Tests/GalleyCoreTests/Concealment/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-20` | `Cmd+Click` link following, shared link resolver, and clickable task checkboxes | `PR-19` | `main` after `PR-19` | Yes | `Sources/GalleyCore/Links/**`, `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`, `Sources/GalleyCore/Domain/CommandId.swift`, `Sources/GalleyCore/Commands/**`, `Sources/GalleyApp/Editor/**`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Tests/GalleyCoreTests/Links/**`, `Tests/GalleyCoreTests/Clipboard/**`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Input/**`, `Tests/GalleyAppTests/Panels/**` |
| `PR-21` | Markdown editing helpers (smart Enter, list indent/outdent, formatting wrap chords, task toggle) | `PR-20` | `main` after `PR-20` | Yes | `Sources/GalleyCore/Editing/**`, `Sources/GalleyCore/Domain/CommandId.swift`, `Sources/GalleyCore/Commands/**`, `Sources/GalleyApp/Editor/**`, `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Input/**`, `Tests/GalleyAppTests/Panels/**` |
| `PR-22` | In-document Find & Replace (`Cmd+F` / `Cmd+Opt+F`) with empty-`renderingAttributes` highlighting | `PR-18`, `PR-21` | `main` after `PR-21` | Yes | `Sources/GalleyCore/Search/DocumentSearchEngine.swift`, `Sources/GalleyCore/Domain/CommandId.swift`, `Sources/GalleyCore/Commands/**`, `Sources/GalleyApp/Banner/**`, `Sources/GalleyApp/Editor/**`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Tests/GalleyCoreTests/Search/**`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyAppTests/Banner/**`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Input/**`, `Tests/GalleyAppTests/Panels/**` |
| `PR-23` | `New File` (`Cmd+N`), `Save As…` (`Cmd+Shift+S`), and unsaved-changes confirmation sheets | `PR-22` | `main` after `PR-22` | Yes | `Sources/GalleyCore/Domain/CommandId.swift`, `Sources/GalleyCore/Commands/**`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`, `Sources/GalleyApp/Workspace/**`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Input/**`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Commands/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Input/**`, `Tests/GalleyAppTests/Panels/**` |
| `PR-24` | v1.1 six-oracle + v1.1 acceptance suite, `xctrace` audit, and plan cleanup | `PR-23` | `main` after `PR-23` | Yes | `Tests/GalleyAppTests/Oracles/**`, `scripts/verify-oracles.sh`, `scripts/xctrace-audit.sh`, `docs/v1.1/SPEC.md` (keep), `docs/v1.1/PLAN.md` (delete) |

## Dependency graph

```mermaid
flowchart LR
	PR17["PR-17 Chrome and panel cleanup"]
	PR18["PR-18 System, Light, and Dark themes"]
	PR19["PR-19 Tier 1 Markdown rendering"]
	PR20["PR-20 Cmd+Click links and checkboxes"]
	PR21["PR-21 Markdown editing helpers"]
	PR22["PR-22 In-document Find and Replace"]
	PR23["PR-23 New File, Save As, and dirty prompts"]
	PR24["PR-24 v1.1 oracles and xctrace gate"]

	PR17 --> PR18
	PR18 --> PR19
	PR19 --> PR20
	PR20 --> PR21
	PR21 --> PR22
	PR22 --> PR23
	PR23 --> PR24
```

### Parallel lanes and file isolation

- Because `PR-18` through `PR-23` all wire into shared AppKit shell files (`CommandRegistry.swift`, `MainMenuBuilder.swift`, `GalleyInputCoordinator.swift`, `GalleyTextView.swift`, and `MainWindowController.swift`), landing them serially on `main` avoids merge conflicts and keeps responder-chain parity green on every commit.
- If desired, the pure `GalleyCore` engines for `PR-21` (`Sources/GalleyCore/Editing/**`) and `PR-22` (`Sources/GalleyCore/Search/DocumentSearchEngine.swift`) have completely disjoint file paths and can be prototyped in parallel ahead of their AppKit wiring PRs.

## Shared verification rules

Follow these rules on every pull request before checking its verification boxes.

- Treat `docs/v1.1/PLAN.md` as read-only on `PR-17` through `PR-23`. Post checked verification boxes and evidence inside each PR description. `PR-24` deletes `docs/v1.1/PLAN.md` once all v1.0 and v1.1 oracles pass while keeping `docs/v1.1/SPEC.md` and `docs/v1/SPEC.md` permanently.
- Build every performance probe in Release mode (`swift test -c release` or `swift build -c release`) with optimization enabled.
- Run each timed probe for at least 5 trials after 1 unrecorded warmup run, alternating trunk (`main`) and candidate runs whenever `main` already implements the timed path.
- Report median, p95, p99, trial range, error count (must equal `0`), verified work checksum or item count, and observed limiter in the PR description.
- Ensure `.build/test-corpus/` is generated via `python3 scripts/generate-corpus.py` before running live or performance checks.
- Stop after verification on any pull request with an **Operator review gate** checkbox and wait for explicit approval before merge.

---

## PR-17. Chrome, badge, and panel copy cleanup

This pull request changes visible titlebar, popover, Quick Switcher, and Command Palette chrome and requires operator review before merge.

### Depends on

- [ ] v1.0 `main` (`PR-16` merged).

### Files

- [ ] `Sources/GalleyApp/Chrome/PathBreadcrumbBar.swift`
- [ ] `Sources/GalleyApp/Chrome/ChromePalette.swift`
- [ ] `Sources/GalleyApp/Chrome/FloatingOutlinePopoverView.swift`
- [ ] `Sources/GalleyApp/Panels/QuickSwitcherPanel.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPalettePanel.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Sources/GalleyApp/Panels/PanelModels.swift`
- [ ] `Tests/GalleyAppTests/Chrome/**`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Remove `engineBadgeView` (`TextKit 2`), `StaticPillBadgeView`, and unused `enginePill*` palette tokens from `PathBreadcrumbBar.swift` and `ChromePalette.swift`.
- [ ] Remove `keycapGroupView` (`⌘ ⇧ \`) and unused `ShortcutKeycapView` / `ShortcutKeycapGroupView` from `FloatingOutlinePopoverView.swift` so the popover header shows only `ON THIS PAGE`.
- [ ] Update `QuickSwitcherPanel.swift` and `PanelModels.swift`: remove `shortcutPill` (`⌘T Quick Switcher`), retain `telemetryLabel` (`0.00 ms · 35k`), replace bordered row pills (`Unvisited`, `★ Exact · #1`, `★ Match · #1`) with a quiet borderless recency label shown only on visited rows (empty on unvisited rows), and replace `2-Stage DP · 72h Frecency` / `4-Core DP · 72h Frecency` footer text with a plain match count (or blank when unfiltered).
- [ ] Update `CommandPalettePanel.swift` and `CommandPaletteValidationEngine.swift`: remove `shortcutPill` (`⇧⌘P Command Palette`), `focusBadgePill` (`Focus: …`), and the entire `RESPONDER-VALIDATED ACTIONS` subheader row; replace `Validated via NSUserInterfaceValidations · 100% NSMenu parity` with `↑↓ Navigate   ↵ Run   ⎋ Dismiss`; simplify `0/0 Enabled` to `"\(count) commands"` (or `"0 matches"`); and replace `"Search and run responder-validated commands"` with `"Search and run commands"`.
- [ ] Update affected UI assertions in `ChromeTests` and `PanelsTests` (including removing obsolete `shortcutPillText` assertions while preserving all 100% responder-chain validation parity tests).

### Result you see

- [ ] Technical IDE titlebar, Floating Outline popover, Quick Switcher, and Command Palette present clean, shipping-grade chrome free of spike/diagnostic badges and internal architecture jargon, while Quick Switcher keeps its compact `0.00 ms · 35k` readout and both panels share consistent keyboard footer hints.

### Verification

- [ ] **Unit.** Run `swift test --filter "ChromeTests|PanelsTests"`. Confirm all tests pass, removed badges/strings no longer appear in view hierarchies, Quick Switcher telemetry text remains intact, and `100%` `NSMenu` ↔ Command Palette validation parity holds across all focus states.
- [ ] **Live.** Build Release `Galley.app` via `./scripts/build-app.sh release`, capture screenshots of Technical IDE chrome, Floating Outline popover, Quick Switcher (with both visited and unvisited rows), and Command Palette. Pass predicate. Zero forbidden strings (`TextKit 2`, `Quick Switcher` pill, `Command Palette` pill, `Focus:`, `RESPONDER-VALIDATED`, `NSUserInterfaceValidations`, `2-Stage DP`, `4-Core DP`, `Unvisited`) appear, and Command Palette footer displays `↑↓ Navigate   ↵ Run   ⎋ Dismiss`.
- [ ] **Perf.** Measure Quick Switcher query-to-table-update latency on 35,000 paths with `GALLEY_BENCH=1 swift test -c release --filter PanelsPerfTests` (5 interleaved trials on `main` vs branch). Fail if p99 regresses by more than `0.5 ms` or exceeds `10.0 ms`.
- [ ] **Operator review gate.** Operator inspects before/after screenshots of Technical IDE titlebar, Floating Outline, Quick Switcher, and Command Palette before merge.

---

## PR-18. System, Light, and Dark appearance support

This pull request introduces Light and System appearances across every view and requires operator review before merge.

### Depends on

- [ ] `PR-17` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/**`
- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyApp/Chrome/**`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Panels/**`
- [ ] `Sources/GalleyApp/Banner/**`
- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyCoreTests/Domain/**`
- [ ] `Tests/GalleyAppTests/Chrome/**`
- [ ] `Tests/GalleyAppTests/Panels/**`
- [ ] `Tests/GalleyAppTests/Input/**`

### Change

- [ ] Add `AppearancePreference` (`.system`, `.light`, `.dark`) to `GalleyCore/Domain/` and add `setAppearanceSystem`, `setAppearanceLight`, and `setAppearanceDark` to `CommandId` and `CommandRegistry` (default chord `nil`, enabled across all non-blocked focus contexts).
- [ ] Implement `AppearanceController` in `GalleyApp` persisting `AppearancePreference` in `UserDefaults` (`com.galley.appearancePreference`, default `.system`) and applying `NSApp.appearance` (`nil` for `.system`, `.aqua` for `.light`, `.darkAqua` for `.dark`). Keep `SessionStore` (`session.json`) untouched.
- [ ] Replace static dark-only hex colors in `ChromePalette`, `PanelPalette`, `BannerPalette`, and `GalleyEditorTheme` with adaptive Light + Dark dynamic `NSColor` pairs (preserving current dark palette values in `.darkAqua` and introducing balanced, high-contrast light palette values in `.aqua`).
- [ ] Remove hardcoded `NSAppearance(named: .darkAqua)` overrides in `MainWindowController`, `FloatingPanelWindow`, `PanelBackdropView`, and `ConflictDiffSheetController`.
- [ ] Implement `viewDidChangeEffectiveAppearance()` refresh hooks on layer-backed views (`PathBreadcrumbBar`, `StatusStripView`, `WorktreeSidebarView`, `DocumentSymbolsView`, `FloatingOutlinePopoverView`, `ConflictBannerView`, `ConflictDiffSheetController`, `PanelBackdropView`, `QuickSwitcherPanel`, `CommandPalettePanel`) and trigger visible TextKit 2 paragraph re-layout in `GalleyEditorController` without populating `NSTextLayoutManager.renderingAttributes`.
- [ ] Wire **View → Appearance** submenu (`System`, `Light`, `Dark` with active state checkmarks) in `MainMenuBuilder`, `GalleyInputCoordinator`, `GalleyPaletteCommandGate`, and `CommandPaletteValidationEngine`.

### Result you see

- [ ] Galley follows macOS Light/Dark mode by default and switches cleanly and instantaneously between System, Light, and Dark across the editor, sidebar, status strip, floating panels, conflict banner, and diff sheet.

### Verification

- [ ] **Unit.** Run `swift test --filter "DomainModelsTests|CommandsTests|ChromeTests|PanelsTests|InputTests"`. Confirm `AppearancePreference` persistence round-trip, `SessionStore` schema unchanged, live dynamic color resolution differences between `.aqua` and `.darkAqua`, zero `willSwitchToNSLayoutManagerNotification` and empty `renderingAttributes` across 10 Light ↔ Dark switches, and `100%` menu/palette validation parity including the three appearance commands.
- [ ] **Live.** Build Release `Galley.app` and capture Light and Dark screenshots of Technical IDE, Monospace Writer, Floating Outline, Quick Switcher, Command Palette, and Conflict Banner + Diff Sheet. Pass predicate. All text, borders, pills, and selection highlights remain legible in both Light and Dark modes with zero dark-on-dark or light-on-light stale `CALayer` artifacts.
- [ ] **Perf.** Measure Light ↔ Dark live switch latency on `hostile_50k.md` and `EditorPerfTests` typing regression with `GALLEY_BENCH=1 swift test -c release --filter "ChromePerfTests|EditorPerfTests"` (5 interleaved trials on `main` vs branch). Fail if typing p99 regresses by more than `1.0 ms` or exceeds `16.0 ms`, or theme switch exceeds `16.0 ms`.
- [ ] **Operator review gate.** Operator reviews Light and Dark screenshots across all surfaces before merge.

---

## PR-19. Tier 1 Markdown concealment and TextKit 2 rendering

This pull request expands live Markdown rendering across lists, task lists, thematic breaks, pipe tables, frontmatter, autolinks, and backslash escapes and requires operator review before merge.

### Depends on

- [ ] `PR-18` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/**`
- [ ] `Sources/GalleyApp/Editor/**`
- [ ] `Tests/GalleyCoreTests/Concealment/**`
- [ ] `Tests/GalleyAppTests/Editor/**`

### Change

- [ ] Extend `ConcealmentTypes.swift` and `ConcealmentPlan.swift` to classify all six Tier 1 constructs from existing vendored Tree-sitter nodes (no grammar changes):
	- **Unordered & ordered lists** (`list`, `list_item`, `list_marker_*`): emit list depth, marker kind, marker/content UTF-16 ranges, and inactive concealed delimiter spans for unordered bullet characters (`-`, `*`, `+`) that reveal on caret entry.
	- **GFM task lists** (`task_list_marker_unchecked`, `task_list_marker_checked`): emit `TaskCheckboxDescriptor` (line, checked state, full bracket range, item text range), conceal inactive marker tokens, and emit completed-item semantic spans.
	- **Thematic breaks** (`thematic_break`): emit `ThematicBreakDescriptor` and conceal raw line tokens when caret is outside that line.
	- **GFM pipe tables** (`pipe_table*`): emit `PipeTableDescriptor` (block bounds, header row, delimiter row, pipe delimiter ranges) while keeping existing `pipe_table_cell` inline concealment.
	- **YAML / TOML frontmatter** (`minus_metadata`, `plus_metadata`): emit `FrontmatterDescriptor` (block bounds, fence delimiter lines, key ranges) with zero inline Markdown concealment inside frontmatter.
	- **Autolinks & backslash escapes** (`uri_autolink`, `email_autolink`, `backslash_escape`): conceal `<` / `>` on autolinks and leading `\` on escapes when inactive, reveal on caret entry, and emit `.link` semantic spans for autolinks.
- [ ] Update `StrippedProseProjection` and `AtomicSkipRange` generation so hidden list/task/rule/autolink/escape delimiters step symmetrically in `GalleyAtomicNavigator` and omit raw syntax in Accessibility overrides.
- [ ] Extend `GalleyContentStorageDelegate`, `EditorDocumentState`, `EditorTheme`, and `GalleyLayoutFragment` to render all six constructs in both Light and Dark themes and both chrome modes:
	- Depth-scaled hanging paragraph indents for lists + drawn bullet glyphs and rounded task checkboxes (exposing checkbox hit-rect geometry on `GalleyLayoutFragment` for `PR-20`).
	- Dimmed + strikethrough styling on checked task items.
	- Centered `1 pt` horizontal rule for concealed thematic breaks.
	- Monospace table alignment, bold header row, muted `|` pipes and delimiter row, and rounded card/header shading.
	- Quiet monospace frontmatter card with dimmed `---`/`+++` fences and muted keys.
- [ ] Keep `NSTextLayoutManager.renderingAttributes` empty and preserve `0.00 pt` same-wrap vertical scroll stability.

### Result you see

- [ ] Real Markdown documents with nested lists, task checklists, horizontal rules, GFM tables, YAML/TOML frontmatter, autolinks, and escaped punctuation render cleanly as live prose while keeping raw Markdown byte-identical in `NSTextStorage` and revealing exact delimiters on caret entry.

### Verification

- [ ] **Unit.** Run `swift test --filter "ConcealmentTests|ConcealmentLiveTests|EditorTests"`. Confirm all six Tier 1 constructs classify, conceal/reveal on caret sweep, preserve `0` concealment invariant violations, step symmetrically with `GalleyAtomicNavigator`, expose clean Accessibility prose, emit `0` TextKit 1 fallback notifications, and keep `renderingAttributes` empty.
- [ ] **Live.** Build Release `Galley.app`, open a rich fixture combining all six Tier 1 constructs (plus `.build/test-corpus/markdown/showcase_sample.md` and `gfm_edge_cases.md`) in Technical IDE and Monospace Writer (Light and Dark), sweep caret into/out of each construct, inspect Accessibility output via `swift scripts/ax-inspect.swift`, and capture PNG screenshots. Pass predicate. Raw `NSTextStorage` stays byte-identical, all six constructs visually conceal and reveal cleanly, and `git diff --exit-code` passes after save.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConcealmentPerfTests|EditorPerfTests"` (5 interleaved trials on `main` vs branch over `hostile_50k.md`). Fail if concealment p99 exceeds `1.5 ms`, typing p99 regresses by more than `1.0 ms` or exceeds `16.0 ms` (target `<= 8.33 ms`), or same-wrap scroll jump differs from `0.00 pt`.
- [ ] **Operator review gate.** Operator inspects Light and Dark screenshots of lists, checkboxes, horizontal rules, pipe tables, frontmatter, autolinks, and backslash escapes before merge.

---

## PR-20. `Cmd+Click` link following, shared link resolver, and clickable task checkboxes

This pull request adds interactive pointer/keyboard link navigation and click-to-toggle task checkboxes and requires operator review before merge.

### Depends on

- [ ] `PR-19` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Links/**`
- [ ] `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`
- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyApp/Editor/**`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Links/**`
- [ ] `Tests/GalleyCoreTests/Clipboard/**`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyAppTests/Editor/**`
- [ ] `Tests/GalleyAppTests/Input/**`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Extract `LinkReferenceDefinitionIndex` from `MarkdownRichTextExtractor.swift` into `Sources/GalleyCore/Links/` so clipboard extraction and live link navigation share one reference-definition parser.
- [ ] Implement pure `LinkTargetResolver` in `Sources/GalleyCore/Links/` to resolve the link node intersecting a UTF-16 offset (`inline_link`, `full_reference_link`, `collapsed_reference_link`, `shortcut_link`, `uri_autolink`, `email_autolink`) into a typed `ResolvedLinkTarget`: `.externalURL(URL)`, `.documentAnchor(slug: String)`, or `.relativeFile(path: String, anchor: String?)`.
- [ ] Add `followLink` (`Cmd+Return`, **Navigate → Follow Link**) to `CommandId`, `CommandRegistry`, `MainMenuBuilder`, `GalleyInputCoordinator`, `GalleyPaletteCommandGate`, and `CommandPaletteValidationEngine`.
- [ ] Wire `GalleyTextView` mouse/modifier handling:
	- `Cmd+Click` over a link resolves and routes the target (external URL via `NSWorkspace.shared.open`, `#anchor` via `DocumentSymbol` jump, relative `.md` file via `MainWindowController` open + optional `#anchor` jump). Plain click continues to place the caret and reveal delimiters.
	- Hovering over a link while holding `Cmd` (and pressing/releasing `Cmd` while hovering) updates the cursor to `NSCursor.pointingHand`.
	- Plain clicking a drawn task checkbox hit-rect in `GalleyLayoutFragment` toggles `[ ]` ↔ `[x]` cleanly through `NSTextView`'s undoable text replacement without stealing focus or jumping scroll.

### Result you see

- [ ] `Cmd+Click` (and `Cmd+Return`) opens web/mailto links, jumps to `#heading` anchors, and opens relative Markdown files in the workspace with a pointing-hand hover cue, while plain clicking a task checkbox toggles `[ ]` ↔ `[x]` undoably.

### Verification

- [ ] **Unit.** Run `swift test --filter "LinksTests|ClipboardTests|CommandsTests|EditorTests|InputTests|PanelsTests"`. Confirm `LinkTargetResolver` across inline, reference, shortcut, and autolinks, anchor slugs, and relative paths with spaces/`../`; confirm checkbox click toggle updates exact single character `[ ]` ↔ `[x]` and undoes cleanly with `Cmd+Z`; confirm `100%` menu/palette validation parity.
- [ ] **Live.** Launch Release `Galley.app` on a multi-file temp Workspace containing external URLs, `#anchor` links, relative `docs/target.md#section` links, and task lists. Verify `Cmd+Click` opens relative file + jumps to `#section`, `#anchor` jumps in-file, plain click reveals delimiters, and clicking a task checkbox produces a 1-line `git diff` after `Cmd+S`. Pass predicate. `0` lost edits, `0` unintended URL opens on plain click, and exact target navigation.
- [ ] **Perf.** Measure `LinkTargetResolver` lookup latency on `hostile_50k.md` with `GALLEY_BENCH=1 swift test -c release --filter "LinksPerfTests|EditorPerfTests"` (5 trials via `BenchRunner`). Fail if link lookup p99 exceeds `0.5 ms` or typing p99 regresses by more than `0.5 ms`.
- [ ] **Operator review gate.** Operator spot-checks `Cmd+Click` link hover/navigation and checkbox click toggle feel before merge.

---

## PR-21. Markdown editing helpers (smart Enter, list indent/outdent, formatting wrap chords, task toggle)

This pull request adds active Markdown editing assistance and formatting shortcuts and requires operator review before merge.

### Depends on

- [ ] `PR-20` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Editing/**`
- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyApp/Editor/**`
- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Editing/**`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyAppTests/Editor/**`
- [ ] `Tests/GalleyAppTests/Input/**`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Implement pure `MarkdownEditAssistant` in `Sources/GalleyCore/Editing/` returning deterministic `(replacementRange: UTF16Range, replacementText: String, newSelection: UTF16Range)` edit plans preserving buffer line endings (`LF`, `CRLF`, `CR`):
	- **Smart Enter:** continue `- `, `* `, `+ `, ordered `N.` / `N)` (incrementing `N + 1`), task `- [ ] ` (always unchecked on continuation), and `> ` / nested `> > `; clear the line's prefix when pressing Enter on an empty marker line.
	- **List Tab / Shift+Tab:** indent/outdent single or multi-line list selections by 2 spaces (or existing indent unit) while keeping non-list Tab behavior unchanged.
	- **Formatting toggles:** wrap/unwrap Bold (`**`), Italic (`*`), Inline Code (`` ` ``), Strikethrough (`~~`), Insert Link (`[text](url)` with optional pasteboard URL autofill), and Toggle Task Checkbox (`[ ]` ↔ `[x]`, or `- item` → `- [ ] item`).
- [ ] Add `.editing` to `CommandCategory` and register `toggleBold` (`Cmd+B`), `toggleItalic` (`Cmd+I`), `toggleInlineCode` (`Cmd+E`), `insertLink` (`Cmd+K`), `toggleStrikethrough` (`Cmd+Shift+X`), and `toggleTaskCheckbox` (`Cmd+L`) in `CommandId`, `CommandRegistry`, `MainMenuBuilder` (**Edit → Format** submenu), `GalleyInputCoordinator`, `GalleyPaletteCommandGate`, and `CommandPaletteValidationEngine`.
- [ ] Wire smart Enter (`insertNewline:`), Tab (`insertTab:`), Shift+Tab (`insertBacktab:`), and formatting responder actions into `GalleyTextView` with strict `!hasMarkedText()` guards so CJK IME composition, dead keys, and international Option keys stay 100% unaffected.

### Result you see

- [ ] Pressing Enter continues and exits lists/tasks/blockquotes effortlessly, Tab/Shift+Tab nests list items, and `Cmd+B` / `Cmd+I` / `Cmd+E` / `Cmd+K` / `Cmd+Shift+X` / `Cmd+L` toggle formatting undoably with zero IME interference.

### Verification

- [ ] **Unit.** Run `swift test --filter "EditingTests|CommandsTests|EditorTests|InputTests|PanelsTests"`. Confirm all smart Enter cases (nested lists, ordered increment, task continuation, blockquote nesting, empty-marker exit, `CRLF` preservation), Tab/Shift+Tab multi-line indent/outdent, wrap/unwrap symmetry, single-step Undo, all `15/15` international/IME cases plus active-IME guards on Enter/Tab/formatting chords, and `100%` menu/palette parity.
- [ ] **Live.** Launch Release `Galley.app`, exercise smart Enter, Tab/Shift+Tab, formatting chords, and Undo/Redo on `CRLF` and `LF` files in a temp Git repo, verify `Cmd+B` via menu and Command Palette, and verify active CJK IME Enter commits composition without triggering list continuation. Pass predicate. Exact line endings preserved, `0` stolen IME keys, and clean undo history.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|InputPerfTests"` (5 interleaved trials on `main` vs branch). Fail if key dispatch p99 exceeds `0.25 ms` or typing p99 regresses by more than `0.5 ms`.
- [ ] **Operator review gate.** Operator spot-checks typing lists, blockquotes, Tab nesting, and formatting shortcuts interactively before merge.

---

## PR-22. In-document Find & Replace (`Cmd+F` / `Cmd+Opt+F`) with empty-`renderingAttributes` highlighting

This pull request adds an inline Find & Replace bar and custom visible-range match highlight drawing and requires operator review before merge.

### Depends on

- [ ] `PR-18` and `PR-21` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Search/DocumentSearchEngine.swift`
- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyApp/Banner/**`
- [ ] `Sources/GalleyApp/Editor/**`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Tests/GalleyCoreTests/Search/**`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyAppTests/Banner/**`
- [ ] `Tests/GalleyAppTests/Editor/**`
- [ ] `Tests/GalleyAppTests/Input/**`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Implement pure `DocumentSearchEngine` in `Sources/GalleyCore/Search/DocumentSearchEngine.swift` scanning `UTF8GapBuffer` (literal, case-sensitive, whole-word, and regex modes) and returning sorted `UTF16Range` matches plus typed regex error diagnostics.
- [ ] Register `findInDocument` (`Cmd+F`), `findAndReplaceInDocument` (`Cmd+Opt+F`), `findNextMatch` (`Cmd+G`), and `findPreviousMatch` (`Cmd+Shift+G`) in `CommandId`, `CommandRegistry`, `MainMenuBuilder` (**Edit → Find** submenu), `GalleyInputCoordinator`, `GalleyPaletteCommandGate`, and `CommandPaletteValidationEngine`.
- [ ] Implement non-blocking `FindBarView` pinned inside `GalleyEditorScrollView` (stacking cleanly with `ConflictBannerView` inside `tile()`), supporting Light and Dark themes, live match count (`3 of 18` / `No matches`), `Aa` / `\b` / `.*` toggles, Next/Previous navigation, expandable Replace row (**Replace** and single-undo **Replace All**), selection pre-fill on open, and `Esc` dismiss restoring editor focus.
- [ ] Draw match highlights directly in `GalleyTextView` background drawing for **visible matches only** via `NSTextLayoutManager.enumerateTextSegments`, distinguishing the active match from secondary matches while keeping `NSTextLayoutManager.renderingAttributes` strictly empty.

### Result you see

- [ ] `Cmd+F` and `Cmd+Opt+F` open a crisp inline Find & Replace bar that searches 50,000-line Markdown documents in milliseconds, highlights matches cleanly in Light and Dark themes without violating TextKit 2's empty `renderingAttributes` invariant, and supports single-undo Replace All.

### Verification

- [ ] **Unit.** Run `swift test --filter "SearchTests|CommandsTests|BannerTests|EditorTests|InputTests|PanelsTests"`. Confirm literal, case-sensitive, whole-word, regex, Unicode/emoji UTF-16 match bounds, invalid regex handling, `ConflictBannerView` + `FindBarView` simultaneous stacking, single-undo Replace All, `hasEmptyRenderingAttributes() == true` while matches are highlighted, and `100%` menu/palette parity.
- [ ] **Live.** Launch Release `Galley.app` on `hostile_50k.md` (Light and Dark), open `Cmd+F`, step across concealed and revealed spans, open `Cmd+Opt+F` to run Replace and Replace All, undo with `Cmd+Z`, stack with Conflict Banner, and capture screenshots. Pass predicate. `0` TextKit 1 fallbacks, `hasEmptyRenderingAttributes() == true`, `Esc` restores caret focus, and `Cmd+Z` reverts Replace All in one step.
- [ ] **Perf.** Measure literal and regex search latency on `hostile_50k.md` plus typing/scroll regression while Find highlights are active with `GALLEY_BENCH=1 swift test -c release --filter "DocumentSearchPerfTests|EditorPerfTests"` (1 warmup and 5 trials via `BenchRunner`). Fail if 50k-line literal search p99 exceeds `10.0 ms`, typing p99 regresses by more than `1.0 ms` or exceeds `16.0 ms`, or scroll hitches exceed `16.67 ms`.
- [ ] **Operator review gate.** Operator inspects Light and Dark Find & Replace bar visuals (standalone and stacked with Conflict Banner) and match-stepping feel before merge.

---

## PR-23. `New File` (`Cmd+N`), `Save As…` (`Cmd+Shift+S`), and unsaved-changes confirmation sheets

This pull request adds file creation, Save As, and dirty-buffer close/quit protection and requires operator review before merge.

### Depends on

- [ ] `PR-22` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/**`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`
- [ ] `Sources/GalleyApp/Workspace/**`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Input/**`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Commands/**`
- [ ] `Tests/GalleyAppTests/Workspace/**`
- [ ] `Tests/GalleyAppTests/Chrome/**`
- [ ] `Tests/GalleyAppTests/Input/**`
- [ ] `Tests/GalleyAppTests/Panels/**`

### Change

- [ ] Register `newFile` (`Cmd+N`, **File → New File**) and `saveDocumentAs` (`Cmd+Shift+S`, **File → Save As…**) in `CommandId`, `CommandRegistry`, `MainMenuBuilder`, `GalleyInputCoordinator`, `GalleyPaletteCommandGate`, and `CommandPaletteValidationEngine`.
- [ ] Implement `newFile` creating an untitled scratch buffer that remembers the active Workspace root directory (when one is open) as its default save directory.
- [ ] Enable `saveDocument` (`Cmd+S`) for untitled scratch buffers, routing it to `saveDocumentAs` (`NSSavePanel`).
- [ ] Implement `saveDocumentAs` (`Cmd+Shift+S`): present `NSSavePanel` pre-populated with default directory (current file's directory or remembered Workspace root) and filename (`Untitled.md` if untitled), write atomically via `CoordinatedDocumentIO` preserving `DocumentMetadata`, rebind `GalleyEditorController` and `WorkspaceSession` to the new URL, refresh breadcrumb/titlebar/Worktree sidebar/FSEvents watcher, and transition `BufferSyncState` to `.clean`.
- [ ] Add native **Save / Don't Save / Cancel** confirmation sheets on `closeWorkspace` (`Cmd+W`) and `applicationShouldTerminate` (`Cmd+Q`) whenever an affected buffer has unsaved edits (bypassing interactive prompts during CLI smoke/live-probe flags and keeping `WorkspaceCoordinator` unit-testable with injectable decision handlers).

### Result you see

- [ ] `Cmd+N` opens a clean untitled buffer whose `Cmd+S` save panel defaults to the active Workspace folder, `Cmd+Shift+S` saves atomically to a new path and updates the sidebar/watcher immediately, and closing or quitting with unsaved changes prompts Save / Don't Save / Cancel.

### Verification

- [ ] **Unit.** Run `swift test --filter "CommandsTests|WorkspaceTests|ChromeTests|InputTests|PanelsTests"`. Confirm `Cmd+N` default save directory inheritance inside/outside a Workspace, `Cmd+S` routing on untitled buffers, `Save As…` atomic write + metadata preservation + URL rebinding, dirty-close and dirty-quit **Save / Don't Save / Cancel** decision paths (including Cancel aborting termination), and `100%` menu/palette parity.
- [ ] **Live.** Launch Release `Galley.app` in a temp Workspace: press `Cmd+N`, type Markdown, press `Cmd+S` (confirming `NSSavePanel` defaults to Workspace root), save as `new-note.md` (confirming sidebar refresh and `clean` state), edit, test `Cmd+Shift+S` to `renamed-note.md`, edit again, and verify `Cmd+W` / `Cmd+Q` confirmation sheet behavior for Cancel, Don't Save, and Save. Pass predicate. Zero lost edits, zero stale watchers, zero FD growth, and byte-exact saved files.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "WorkspacePerfTests|FileSystemPerfTests"` (5 trials via `BenchRunner`). Fail if warm Workspace switch p99 exceeds `8.33 ms`, `phys_footprint` drifts above `15 MiB`, or open FD count grows after repeated `New File` + `Save As…` + `Close Workspace` cycles.
- [ ] **Operator review gate.** Operator verifies `Cmd+N` → `Cmd+S`, `Cmd+Shift+S`, and dirty-buffer close/quit sheet UX interactively before merge.

---

## PR-24. v1.1 six-oracle + v1.1 acceptance suite, `xctrace` audit, and plan cleanup

This pull request gates final v1.1 release sign-off and requires operator review before merge.

### Depends on

- [ ] `PR-23` merged to `main`.

### Files

- [ ] `Tests/GalleyAppTests/Oracles/**`
- [ ] `scripts/verify-oracles.sh`
- [ ] `scripts/xctrace-audit.sh`
- [ ] `docs/v1.1/SPEC.md` (keep permanently)
- [ ] `docs/v1.1/PLAN.md` (delete once all v1.0 and v1.1 oracles pass)

### Change

- [ ] Extend `Tests/GalleyAppTests/Oracles/OraclesTests.swift` to verify all v1.1 acceptance criteria alongside the six v1.0 oracles:
	- Chrome & copy cleanup assertions (absence of removed badges/strings, presence of Quick Switcher telemetry and Command Palette keyboard footer).
	- Light and Dark appearance live switching with zero TextKit 1 fallbacks and empty `renderingAttributes`.
	- Tier 1 Markdown corpus sweep (lists, task lists, thematic breaks, pipe tables, frontmatter, autolinks, backslash escapes) for lossless Git round-trip, Accessibility prose, and `0.00 pt` same-wrap toggle scroll stability.
	- `Cmd+Click` link resolution, checkbox toggle, smart Enter/Tab/formatting IME safety, Find & Replace empty-`renderingAttributes` verification, and `New File` / `Save As…` / dirty-prompt workflows.
	- Full `100%` `NSMenu` ↔ Command Palette parity across all `CommandId.allCases` (v1.0 + v1.1).
- [ ] Update `scripts/verify-oracles.sh` and `scripts/xctrace-audit.sh` if needed so `.build/oracle-report.json` records v1.1 oracle pass/fail gates and captures Light + Dark release screenshots.
- [ ] Delete `docs/v1.1/PLAN.md` once every oracle passes while retaining `docs/v1.1/SPEC.md` and `docs/v1/SPEC.md` permanently.

### Result you see

- [ ] Running `./scripts/verify-oracles.sh` proves every v1.0 and v1.1 acceptance oracle, live `xctrace` trace audit, and TSan/ASan sanitizer gate against Release `Galley.app` and leaves `docs/v1.1/` holding only the permanent v1.1 specification.

### Verification

- [ ] **Unit.** Run `swift test --filter OraclesTests`. Confirm every v1.0 and v1.1 acceptance test passes with `0` skipped assertions.
- [ ] **Live.** Run `./scripts/verify-oracles.sh` end-to-end against Release `.build/release/Galley.app` (including `./scripts/xctrace-audit.sh`, TSan, ASan, and `swift scripts/ax-inspect.swift`). Pass predicate. `.build/oracle-report.json` reports `PASS` for every oracle, `GalleyCore` contains zero AppKit/Cocoa links, `0` TSan races, `0` ASan errors, and `100%` parity across all `CommandId.allCases`.
- [ ] **Perf.** Verify all four `OSSignposter` intervals in real `xctrace` plus `hostile_50k.md` typing/scroll with Tier 1 Markdown and Find bar active (`5` trial sweeps). Fail if typing p99 exceeds `16.0 ms` (target `<= 8.33 ms`), scroll hitches exceed `16.67 ms`, same-wrap scroll jump differs from `0.00 pt`, 35k Quick Switcher p99 exceeds `10.0 ms`, 50k Find p99 exceeds `10.0 ms`, warm Workspace switch exceeds `8.33 ms`, `phys_footprint` drifts above `15 MiB`, or open FD count grows.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, the `xctrace` summary, Light and Dark screenshots, and performs an interactive spot-check before approving v1.1 release.

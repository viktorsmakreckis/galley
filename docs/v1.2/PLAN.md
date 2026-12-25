# Galley v1.2 implementation plan

This plan turns [docs/v1.2/SPEC.md](SPEC.md) into 30 small, verifiable pull requests across three releases for `viktorsmakreckis/galley` on branch `main`, starting from commit `2441655` (v1.1.0 plus the v1.2 specification). Pull requests `PR-01` through `PR-27` map one to one to rows 1 through 27 in section 4 of the specification. Three release gate pull requests (`PR-03R`, `PR-21R`, and `PR-27R`) close v1.1.1, v1.2, and v1.2.1 with full acceptance oracle runs.

Do not write production code from this plan until the operator approves execution.

## What changes

Galley v1.2 repairs scrolling, reading position, jumping, line metrics, selection, reload safety, file durability, list editing, paste, workspace resilience, parser edge cases, and release testing. It adds one feature, crash recovery (section 1.6), and three small commands, **Save a Copy...**, **Paste as Is**, and **Convert to UTF-8**.

- **CI, packaging, and test hygiene.** GitHub Actions runs on every pull request and before every release on `macos-15` and `macos-26`. A watchdog script samples and terminates stalled test runs after 300 seconds of silence. Tests close every window and remove `com.galley.tests.*` preference files. Minimum macOS moves to macOS 15 Sequoia.
- **`GalleyCore` stays free of AppKit.** Pure additions cover `RecoveryStore`, `LineEndingBase`, `LinkOpenPolicy`, `TypingUndoCoalescer`, damaged-UTF-8 and Windows-1252 codec paths, `BufferDiff` line mapping, `PersistedActiveFile` optional place fields, `CommandId.pasteAsIs`, whole-item list shifting and container continuation in `MarkdownEditAssistant`, reference-checked link concealment, hidden-match classification in `DocumentSearchEngine`, and closed internal symlink entries plus background-safe `WorktreeWalker`.
- **`CTreeSitterMarkdown` gains two table patches.** `scanner.c` requires a `-` in every delimiter cell, and a committed grammar patch plus regeneration script updates `parser.c` (ABI 15) so pipe table cells may be empty.
- **`GalleyApp` enforces one owner per fact.** `ReadingPosition` in `GalleyEditorController` replaces `WorkspaceScrollRestorer`, `restoreExactScrollYIfNeeded`, `restoreScrollYAfterFullReplacement`, and every forced `setFrameSize`. `GalleyEditorController.jump(to:placing:)` replaces `jumpToSymbol` scrolling and `reveal`. `LineBox` and `GalleyLayoutFragment.textRise` replace `lineHeightMultiple` and four scattered baseline offsets. `GalleySelectionNavigation` replaces the `mouseDown` early return on rendered tables. Session files write off the main thread on every workspace change.
- **Release gates prove every oracle.** `scripts/verify-oracles.sh`, `Tests/GalleyAppTests/Oracles/`, and `scripts/xctrace-audit.sh` enforce all v1, v1.1, and v1.2 acceptance oracles across the three releases. `PR-27R` removes `docs/v1.2/PLAN.md` after v1.2.1 passes and keeps `docs/v1.2/SPEC.md` permanently.

All exclusions in section 5 of [docs/v1.2/SPEC.md](SPEC.md) stay out of scope. Features in [v1.3](../v1.3/SPEC.md), [v1.4](../v1.4/SPEC.md), and [v1.5](../v1.5/SPEC.md) do not enter any pull request here.

## Measured trunk baselines

All micro and subsystem baselines below were measured directly on trunk commit `2441655` using `GALLEY_BENCH=1 swift test -c release --filter "PerfTests"` (macOS 27.2.0, Apple Silicon 10-core, Swift 6.4, load average 2.42, zero errors across 17 benchmark suites). Live `xctrace` baselines come from the v1.1.0 release audit on commit `774971d` (`.build/autopilot/evidence/pr-24/local/oracle-report-774971d.json`, 5 trials, zero errors, identical Swift code to `2441655`). Before merging any PR that modifies a timed path, re-run its probe on the PR base commit on the same quiet Mac and compare base to head.

| Probe | Trials | Trunk median | Trunk p99 | Trunk max | Fail threshold |
| --- | --- | --- | --- | --- | --- |
| `EditorPerfTests` typing `hostile_50k` line 25k | 100 | 3.682 ms | 4.136 ms | 5.019 ms | p99 above 16.0 ms |
| `EditorPerfTests` typing with Find highlights | 100 | 3.945 ms | 4.587 ms | 4.647 ms | p99 above 16.0 ms |
| `EditorPerfTests` conceal toggle `hostile_50k` | 100 | 1.299 ms | 2.035 ms | 3.310 ms | median above 2.0 ms |
| `EditorPerfTests` scroll step `hostile_50k` | 300 | 1.659 ms | 9.820 ms | 10.310 ms | any hitch above 16.67 ms |
| `EditorPerfTests` scroll with Find highlights | 300 | 1.077 ms | 10.006 ms | 11.685 ms | any hitch above 16.67 ms |
| `ChromePerfTests` IDE and Mono mode toggle | 50 | 8.545 ms | 13.225 ms | 13.820 ms | p99 above 16.0 ms |
| `ChromePerfTests` IDE typing `hostile_50k` | 100 | 3.951 ms | 4.590 ms | 5.518 ms | p99 above 16.0 ms |
| `ChromePerfTests` live Light and Dark switch | 50 | 8.319 ms | 10.153 ms | 10.705 ms | p99 above 16.0 ms |
| `BannerPerfTests` clean auto-reload `hostile_50k` | 5 | 538.585 ms | 550.427 ms | 550.616 ms | regression above 25% over base |
| `BannerPerfTests` conflict banner show and layout | 5 | 0.883 ms | 1.896 ms | 1.937 ms | p99 above 8.33 ms |
| `WorkspacePerfTests` warm switch (6 warm) | 250 | 2.867 ms | 4.551 ms | 5.583 ms | p99 above 8.33 ms or max above 50.0 ms |
| `WorkspacePerfTests` dehydrated rehydration | 10 | 19.441 ms | 27.174 ms | 27.350 ms | max above 50.0 ms |
| `WorkspacePerfTests` 200 New, Save As, Close cycles | 200 | 15.729 ms | 22.628 ms | 43.622 ms | footprint drift above 15.0 MiB or FD delta above 0 |
| `PanelsPerfTests` Quick Switcher 35k paths | 400 | 0.719 ms | 2.095 ms | 2.216 ms | p99 above 10.0 ms or Top-3 below 85% (trunk 91.2%) |
| `FileSystemPerfTests` external atomic detection | 5 | 15.100 ms | 24.231 ms | 24.604 ms | median above 25.0 ms or p99 above 40.0 ms |
| `FileSystemPerfTests` 400-file checkout main stall | 5 | 0.462 ms | 0.512 ms | 0.514 ms | max above 5.0 ms |
| `CodecPerfTests` round-trip `hostile_50k` | 5 | 3.573 ms | 3.921 ms | 3.923 ms | median above 25.0 ms or p99 above 45.0 ms |
| `SyntaxPerfTests` steady-state per edit | 500 | 1.647 ms | 1.777 ms | 2.215 ms | median above 2.5 ms or p99 above 8.33 ms |
| `SyntaxPerfTests` first post-stabilization keystroke | 5 | 3.012 ms | 3.054 ms | 3.055 ms | max above 15.0 ms |
| `ConcealmentPerfTests` viewport per caret move | 1,000 | 0.041 ms | 0.052 ms | 0.087 ms | median above 0.25 ms or p99 above 1.0 ms |
| `ConfigSessionPerfTests` cold keymap and session load | 5 | 0.169 ms | 0.191 ms | 0.192 ms | p99 above 1.0 ms |
| `DocumentSearchPerfTests` plain 50k search (worst) | 5 | 3.085 ms | 3.206 ms | 3.206 ms | any plain scenario p99 above 10.0 ms |
| `EditorPerfTests` `Find.refresh.221881_matches` | 5 | 5.796 ms | 5.828 ms | 5.830 ms | max above 750.0 ms freeze limit |
| `EditingPerfTests` `hostile_50k` Enter and Tab | 5,645 | 0.004 ms | 0.012 ms | 0.036 ms | Enter or Tab p99 at or above 0.5 ms |
| `EditingPerfTests` `hostile_50k` inline styles | 5,645 | 0.031 ms | 0.203 ms | 0.298 ms | any style p99 at or above 2.0 ms |
| `LinksPerfTests` cold and warm lookups, index update | 2,000 to 10,000 | 0.002 to 0.043 ms | 0.003 to 0.054 ms | 0.100 ms | any lookup or update p99 above 0.5 ms |
| `ClipboardPerfTests` 1,000-line rich text format | 5 | 1.625 ms | 1.712 ms | 1.715 ms | median above 5.0 ms or p99 above 12.0 ms |
| `InputPerfTests` key dispatch and validate per event | 8,200 | 0.001 ms | 0.002 ms | 0.012 ms | p99 above 0.25 ms |
| `InputPerfTests` live `Cmd+Shift+C` 1,000 lines | 5 | 1.761 ms | 1.805 ms | 1.807 ms | p99 above 15.0 ms |
| `WorktreePerfTests` `git_torture` full walk | 5 | 1.123 ms | 1.163 ms | 1.164 ms | median above 35.0 ms or p99 above 55.0 ms |
| `xctrace-audit.sh` `edit -> parse -> layout -> frame` | 200 | 6.505 ms | 9.671 ms | 11.445 ms | p99 above 16.0 ms or any hitch above 16.67 ms |
| `xctrace-audit.sh` `Workspace switch -> first interactive frame` | 250 | 8.185 ms | 24.638 ms | 25.106 ms | max above 50.0 ms, drift above 15 MiB, FD delta above 0 |

## Landing order and scope summary

Each PR branches from `main` after its listed dependencies merge. Rows that share `GalleyEditorController.swift`, `GalleyTextView.swift`, `MainWindowController.swift`, or `WorkspaceCoordinator.swift` land sequentially to avoid silent semantic conflicts. If v1.2 must ship earlier, it may stop after any merged row in the v1.2 block.

| PR | Release | Spec | Title | Depends on | Branch base | Review gate | Allowed paths |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `PR-01` | v1.1.1 | 1.15 | CI on PRs, release gate, watchdog, test hygiene, macOS 15 minimum | `main` (`2441655`) | `main` | No | `.github/workflows/ci.yml`, `.github/workflows/release-please.yml`, `Package.swift`, `Resources/Info.plist`, `README.md`, `scripts/render-cask.sh`, `scripts/test-packaging.sh`, `scripts/run-with-watchdog.sh`, `scripts/test-watchdog.sh`, `Sources/GalleyApp/Panels/PanelCoordinator.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/GalleyAppTests/**`, `Tests/GalleyCoreTests/Clipboard/ClipboardLiveTests.swift` |
| `PR-02` | v1.1.1 | 1.1, 1.15 | Delete off-screen pruning, full layout up to 100k chars, off-screen fence refresh, `Reader` | `PR-01` | `main` after `PR-01` | Yes | `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/EditorDocumentState.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/Fixtures/**`, `Tests/GalleyAppTests/Support/Reader.swift`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Banner/BannerPerfTests.swift`, `Tests/GalleyAppTests/Oracles/OraclesTests.swift` |
| `PR-03` | v1.1.1 | 1.12 | Inline parse 50 ms CPU limit, formatting crash guards, named pipe `O_NONBLOCK` | `PR-02` | `main` after `PR-02` | No | `Sources/GalleyCore/Syntax/TreeSitterSupport.swift`, `Sources/GalleyCore/Syntax/ChunkedInlineTreeCache.swift`, `Sources/GalleyCore/Syntax/DocumentSymbolExtractor.swift`, `Sources/GalleyCore/Editing/MarkdownInlineSpan.swift`, `Sources/GalleyCore/Editing/MarkdownEditPlan.swift`, `Sources/GalleyCore/Editing/MarkdownInlineRun.swift`, `Sources/GalleyCore/Editing/MarkdownSource.swift`, `Sources/GalleyCore/Editing/MarkdownEditAssistant.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Tests/GalleyCoreTests/Syntax/**`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-03R` | v1.1.1 | 1.15, 2.2, 3 | v1.1.1 release oracle gate and release notes check | `PR-03` | `main` after `PR-03` | Yes | `scripts/verify-oracles.sh`, `Tests/GalleyAppTests/Oracles/**`, `docs/v1.2/PLAN.md` |
| `PR-04` | v1.2 | 1.2 | Single `ReadingPosition` owner for resize, sidebar, mode, bars, and unloaded Workspaces | `PR-02` (after `PR-03R`) | `main` after `PR-03R` | Yes | `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Workspace/WorkspaceScrollRestorer.swift`, `Sources/GalleyApp/Workspace/WorkspaceModels.swift`, `Sources/GalleyApp/Workspace/WarmWorkspaceCache.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Banner/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Oracles/OraclesTests.swift` |
| `PR-05` | v1.2 | 1.3 | Unified `jump(to:placing:)`, dynamic bottom room, marked outline row | `PR-04` | `main` after `PR-04` | Yes | `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Editor/FindController.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Chrome/DocumentSymbolsView.swift`, `Sources/GalleyApp/Chrome/FloatingOutlinePopoverView.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Chrome/**` |
| `PR-06` | v1.2 | 1.4, 1.15 | `LineBox`, `textRise`, table row height stability, shared `Shot` helper (#46) | `PR-05` | `main` after `PR-05` | Yes | `Sources/GalleyApp/Editor/EditorTheme.swift`, `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`, `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`, `Sources/GalleyApp/Editor/MatchHighlights.swift`, `Sources/GalleyApp/Editor/GalleyTextView+Pointer.swift`, `Sources/GalleyApp/Chrome/LineNumberGutterView.swift`, `Tests/GalleyAppTests/Support/Shot.swift`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Oracles/**` |
| `PR-07` | v1.2 | 1.5 | See-through cards via `pageTint`, whole-pixel edges, raw table pipe contrast | `PR-06` | `main` after `PR-06` | Yes | `Sources/GalleyApp/Chrome/ChromePalette.swift`, `Sources/GalleyApp/Editor/EditorTheme.swift`, `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`, `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`, `Sources/GalleyApp/Editor/GalleyContentStorageDelegate.swift`, `Tests/GalleyAppTests/Editor/**` |
| `PR-08` | v1.2 | 1.5 | `GalleySelectionNavigation`, rendered table selection, Up and Down column memory | `PR-07` | `main` after `PR-07` | Yes | `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`, `Sources/GalleyApp/Editor/GalleySelectionNavigation.swift`, `Sources/GalleyApp/Editor/EditorDocumentState.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`, `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Editor/FindController.swift`, `Tests/GalleyCoreTests/Concealment/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-09` | v1.2 | 1.2, 1.7 | Reload with `BufferDiff` place, 250 ms half-written guard, undoable reload, typing guard (#42), filled **View Diff** | `PR-04` (serialize after `PR-08` on editor files) | `main` after `PR-08` | Yes | `Sources/GalleyCore/Codec/BufferDiff.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Banner/ConflictBannerView.swift`, `Sources/GalleyApp/Banner/ConflictDiffSheet.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Tests/GalleyCoreTests/Codec/**`, `Tests/GalleyAppTests/Banner/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Oracles/OraclesTests.swift` |
| `PR-10` | v1.2 | 1.2, 1.10 | Relaunch place and caret, per-file places, async session writes, sidebar highlight after open | `PR-09` | `main` after `PR-09` | Yes | `Sources/GalleyCore/Session/SessionSnapshot.swift`, `Sources/GalleyCore/Session/SessionStore.swift`, `Sources/GalleyApp/Workspace/WorkspaceModels.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`, `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`, `Tests/GalleyCoreTests/Session/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Oracles/OraclesTests.swift` |
| `PR-11` | v1.2 | 1.10 | Missing Workspaces and missing file states (#45), named **Workspace** menu | `PR-10` | `main` after `PR-10` | Yes | `Sources/GalleyApp/Chrome/MissingWorkspaceView.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Workspace/WorkspaceModels.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Input/MainMenuBuilder.swift`, `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Chrome/**`, `Tests/GalleyAppTests/Input/**` |
| `PR-12` | v1.2 | 1.6 | Crash recovery (`RecoveryStore`), two-crash safe start, stuck save **Save a Copy...** and **Quit Anyway** (#48) | `PR-11` | `main` after `PR-11` | Yes | `Sources/GalleyCore/Session/RecoveryStore.swift`, `Sources/GalleyApp/Banner/RecoveryBannerView.swift`, `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`, `Sources/GalleyApp/Workspace/SavePrompts.swift`, `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Session/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Banner/**` |
| `PR-13` | v1.2 | 1.8 | Save through symbolic links (#41), external link confirmation and targeted watcher | `PR-03` | `main` after `PR-03R` | Yes | `Sources/GalleyCore/Codec/AtomicFileWriter.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`, `Sources/GalleyApp/Workspace/SaveFailure.swift`, `Sources/GalleyApp/Workspace/SavePrompts.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Chrome/ChromeModels.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/GalleyCoreTests/Codec/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Workspace/**` |
| `PR-14` | v1.2 | 1.8 | Mixed line endings via `LineEndingBase` and `BufferDiff` (#43) | `PR-09`, `PR-13` | `main` after `PR-09`, `PR-13` | No | `Sources/GalleyCore/Codec/LineEndingBase.swift`, `Sources/GalleyCore/Codec/FileCodec.swift`, `Sources/GalleyApp/FileSystem/FileSystemTypes.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Editor/EditorDocumentState.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Tests/GalleyCoreTests/Codec/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Banner/**` |
| `PR-15` | v1.2 | 1.8 | Creation dates, ACLs, live permissions, `F_FULLFSYNC`, read-only refusal, in-place writes | `PR-12`, `PR-14` | `main` after `PR-12`, `PR-14` | No | `Sources/GalleyCore/Codec/AtomicFileWriter.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Workspace/SaveFailure.swift`, `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`, `Tests/GalleyCoreTests/Codec/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Workspace/**` |
| `PR-16` | v1.2 | 1.10 | Moved, renamed, and deleted file tracking with 500 ms backup-rename guard | `PR-11`, `PR-13` | `main` after `PR-11`, `PR-13` | Yes | `Sources/GalleyApp/Banner/FileDeletedBannerView.swift`, `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`, `Sources/GalleyApp/FileSystem/WorktreeFSEventsWatcher.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Banner/**` |
| `PR-17` | v1.2 | 1.7 | Typing undo step boundaries and Undo or Redo caret reveal | `PR-09` | `main` after `PR-09` | Yes | `Sources/GalleyCore/Editing/TypingUndoCoalescer.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-18` | v1.2 | 1.9 | Whole-item Tab and Shift+Tab list shifting (#44) | `PR-01` | `main` after `PR-01` (independent) | Yes | `Sources/GalleyCore/Editing/MarkdownEditAssistant+Lists.swift`, `Sources/GalleyCore/Editing/MarkdownListItem.swift`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift` |
| `PR-19` | v1.2 | 1.8, 1.9 | Shared container continuation, Return (#49), multi-line Tab in code, Ctrl+Return | `PR-17`, `PR-18` | `main` after `PR-17`, `PR-18` | Yes | `Sources/GalleyCore/Editing/MarkdownEditAssistant.swift`, `Sources/GalleyCore/Editing/MarkdownEditAssistant+Containers.swift`, `Sources/GalleyCore/Editing/MarkdownEditAssistant+Newline.swift`, `Sources/GalleyCore/Editing/MarkdownEditAssistant+Lists.swift`, `Sources/GalleyCore/Editing/MarkdownEditPlan.swift`, `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift` |
| `PR-20` | v1.2 | 1.9 | Container-preserving Paste and drop, **Paste as Is** (`CommandId.pasteAsIs`) | `PR-19` | `main` after `PR-19` | Yes | `Sources/GalleyCore/Editing/MarkdownEditAssistant+Paste.swift`, `Sources/GalleyCore/Domain/CommandId.swift`, `Sources/GalleyCore/Commands/CommandRegistry.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`, `Sources/GalleyApp/Input/MainMenuBuilder.swift`, `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`, `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Editing/**`, `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`, `Tests/GalleyCoreTests/Commands/CommandsTests.swift`, `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`, `Tests/GalleyAppTests/Input/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-21` | v1.2 | 1.11 | Table parser patches, closed code block end in lists, HTML comments and indented code in rich copy | `PR-08` | `main` after `PR-08` | No | `Sources/CTreeSitterMarkdown/src/scanner.c`, `Sources/CTreeSitterMarkdown/src/parser.c`, `patches/tree-sitter-markdown-41ff24a.patch`, `scripts/regenerate-markdown-parser.sh`, `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`, `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`, `Tests/GalleyCoreTests/Syntax/**`, `Tests/GalleyCoreTests/Concealment/**`, `Tests/GalleyCoreTests/Clipboard/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-21R` | v1.2 | 2.2, 2.3, 3 | v1.2 release oracle gate | `PR-15`, `PR-16`, `PR-20`, `PR-21` | `main` after all v1.2 PRs | Yes | `scripts/verify-oracles.sh`, `scripts/xctrace-audit.sh`, `Tests/GalleyAppTests/Oracles/**`, `docs/v1.2/PLAN.md` |
| `PR-22` | v1.2.1 | 1.13 | Unreadable subfolders, single-file watch, closed internal folder symlinks, background walk | `PR-16` (after `PR-21R`) | `main` after `PR-21R` | Yes | `Sources/GalleyCore/Worktree/WorktreeTypes.swift`, `Sources/GalleyCore/Worktree/WorktreeWalker.swift`, `Sources/GalleyCore/Worktree/WorktreeSnapshot.swift`, `Sources/GalleyApp/FileSystem/WorktreeFSEventsWatcher.swift`, `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`, `Tests/GalleyCoreTests/Worktree/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Chrome/**` |
| `PR-23` | v1.2.1 | 1.14 | Stable 128-row table column widths | `PR-08`, `PR-21` (after `PR-21R`) | `main` after `PR-21R` | No | `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`, `Sources/GalleyApp/Editor/EditorDocumentState.swift`, `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`, `Tests/GalleyCoreTests/Concealment/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-24` | v1.2.1 | 1.14 | Damaged UTF-8 sentinel preservation, Windows-1252 fallback, **Convert to UTF-8** | `PR-15` (after `PR-21R`) | `main` after `PR-21R` | Yes | `Sources/GalleyCore/Domain/TextEncoding.swift`, `Sources/GalleyCore/Codec/FileCodec.swift`, `Sources/GalleyCore/Clipboard/ClipboardFormatter.swift`, `Sources/GalleyApp/Input/GalleyPasteboardWriter.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`, `Sources/GalleyApp/Workspace/SaveFailure.swift`, `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`, `Tests/GalleyCoreTests/Codec/**`, `Tests/GalleyCoreTests/Clipboard/**`, `Tests/GalleyAppTests/Editor/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Chrome/ChromeTests.swift` |
| `PR-25` | v1.2.1 | 1.14 | Hidden-match count and two-step Replace All | `PR-08` (after `PR-21R`) | `main` after `PR-21R` | Yes | `Sources/GalleyCore/Search/DocumentSearchEngine.swift`, `Sources/GalleyCore/Search/HiddenMatchClassifier.swift`, `Sources/GalleyApp/Banner/FindBarView.swift`, `Sources/GalleyApp/Banner/ConflictBannerView.swift`, `Sources/GalleyApp/Editor/FindController.swift`, `Tests/GalleyCoreTests/Search/**`, `Tests/GalleyAppTests/Banner/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-26` | v1.2.1 | 1.13, 1.14 | `LinkOpenPolicy`, Cmd-hover link tooltip, `matrix[i][j]` reference-checked concealment | `PR-22` (serialize with `PR-23` on `ConcealmentPlan.swift`) | `main` after `PR-22`, `PR-23` | Yes | `Sources/GalleyCore/Links/LinkOpenPolicy.swift`, `Sources/GalleyCore/Links/LinkTargetResolver.swift`, `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`, `Sources/GalleyApp/Editor/EditorDocumentState.swift`, `Sources/GalleyApp/Editor/GalleyTextView.swift`, `Sources/GalleyApp/Editor/GalleyTextView+Pointer.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Tests/GalleyCoreTests/Links/**`, `Tests/GalleyCoreTests/Concealment/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-27` | v1.2.1 | 1.13 | Binary file refusal and 5 MB non-Markdown prompt in `loadFile` | `PR-22` | `main` after `PR-22` | Yes | `Sources/GalleyApp/FileSystem/FileSystemTypes.swift`, `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`, `Sources/GalleyApp/Editor/GalleyEditorController.swift`, `Sources/GalleyApp/Workspace/SavePrompts.swift`, `Sources/GalleyApp/Chrome/MainWindowController.swift`, `Sources/GalleyApp/AppMain.swift`, `Tests/GalleyAppTests/FileSystem/**`, `Tests/GalleyAppTests/Workspace/**`, `Tests/GalleyAppTests/Editor/**` |
| `PR-27R` | v1.2.1 | 2.2, 2.3, 3 | v1.2.1 release oracle gate and plan cleanup | `PR-21R`, `PR-23`, `PR-24`, `PR-25`, `PR-26`, `PR-27` | `main` after all v1.2.1 PRs | Yes | `scripts/verify-oracles.sh`, `Tests/GalleyAppTests/Oracles/**`, `docs/v1.2/PLAN.md` (delete), `docs/v1.2/SPEC.md` (keep) |

## Dependency graph and parallel tracks

```mermaid
flowchart TD
	Main["main (2441655)"] --> PR01["PR-01: CI, watchdog, hygiene, macOS 15"]
	PR01 --> PR02["PR-02: delete pruning, 100k layout, Reader"]
	PR01 --> PR18["PR-18: whole-item list Tab and Shift+Tab"]
	PR02 --> PR03["PR-03: parse limit, format crash, named pipe"]
	PR03 --> PR03R["PR-03R: v1.1.1 release gate"]

	PR03R --> PR04["PR-04: ReadingPosition for resize, mode, bars"]
	PR03R --> PR13["PR-13: save through symlinks"]
	PR04 --> PR05["PR-05: jump(to:placing:), bottom room, outline"]
	PR05 --> PR06["PR-06: LineBox, textRise, table height, Shot"]
	PR06 --> PR07["PR-07: see-through cards"]
	PR07 --> PR08["PR-08: table selection, Up and Down"]

	PR08 --> PR09["PR-09: reload place, 250 ms wait, reload Undo"]
	PR08 --> PR21["PR-21: table parser, code end, rich copy"]
	PR09 --> PR10["PR-10: relaunch place and caret, async session"]
	PR09 --> PR14["PR-14: mixed line endings via BufferDiff"]
	PR09 --> PR17["PR-17: typing Undo steps"]
	PR13 --> PR14
	PR10 --> PR11["PR-11: missing Workspaces, named menu"]
	PR11 --> PR12["PR-12: crash recovery, two-crash start, stuck save"]
	PR11 --> PR16["PR-16: moved and deleted files"]
	PR13 --> PR16
	PR12 --> PR15["PR-15: crtime, ACLs, F_FULLFSYNC, in-place write"]
	PR14 --> PR15
	PR17 --> PR19["PR-19: Return, Tab in code, Ctrl+Return"]
	PR18 --> PR19
	PR19 --> PR20["PR-20: Paste and Paste as Is"]

	PR15 --> PR21R["PR-21R: v1.2 release gate"]
	PR16 --> PR21R
	PR20 --> PR21R
	PR21 --> PR21R

	PR21R --> PR22["PR-22: unreadable folders, folder links, bg walk"]
	PR21R --> PR23["PR-23: 128-row table column widths"]
	PR21R --> PR24["PR-24: damaged UTF-8, Windows-1252, Convert to UTF-8"]
	PR21R --> PR25["PR-25: Replace All hidden-match split"]
	PR22 --> PR26["PR-26: LinkOpenPolicy, tooltip, matrix[i][j]"]
	PR23 --> PR26
	PR22 --> PR27["PR-27: binary refusal and 5 MB non-Markdown guard"]

	PR24 --> PR27R["PR-27R: v1.2.1 release gate and plan cleanup"]
	PR25 --> PR27R
	PR26 --> PR27R
	PR27 --> PR27R
```

Parallel work is safe only along disjoint file sets.

- **Independent after `PR-01`.** `PR-18` touches only `GalleyCore/Editing` list shifting and editing tests, so it can branch from `main` after `PR-01` and develop alongside `PR-02` through `PR-17`.
- **Parallel after `PR-03R`.** `PR-13` (symlinks in `AtomicFileWriter`, `CoordinatedDocumentIO`, `FileLifecycleCoordinator`) can develop alongside the editor chain `PR-04` through `PR-08`, merging `MainWindowController` and `GalleyEditorController` glue after `PR-08`.
- **Parallel after `PR-08`.** `PR-21` (Tree-sitter table patches, `ConcealmentPlan`, `MarkdownRichTextExtractor`) is disjoint from `PR-09` through `PR-20`.
- **Parallel in v1.2.1 after `PR-21R`.** `PR-22` (worktree walk), `PR-23` (table columns), `PR-24` (encoding and damaged bytes), and `PR-25` (Replace All) touch mostly separate subsystems (`PR-23` and `PR-26` serialize on `ConcealmentPlan.swift` and `EditorDocumentState.swift`, and `PR-27` waits on `PR-22`).
- **Strictly sequential chains.** `PR-01` then `PR-02` then `PR-03` then `PR-03R` (v1.1.1). `PR-04` then `PR-05` then `PR-06` then `PR-07` then `PR-08` (shared editor rendering files). `PR-09` then `PR-10` then `PR-11` then `PR-12` then `PR-15` (shared workspace, session, and recovery lifecycle). `PR-17` and `PR-18` then `PR-19` then `PR-20` (shared `MarkdownEditAssistant` helpers).

## Open items and known hazards to settle in owning PRs

The specification names several unverified gaps and missing fixtures. Each owning PR closes its item before marking its unit and live boxes done.

- **Missing external recordings (`PR-02`, `PR-03`, `PR-21`).** Sessions `60`, `84`, `92`, `130`, `143`, and `201` (section 1.1), the recorded crashing formatting selections beyond `a ***__[` with `Cmd+B` (section 1.12), and the 29 trial tables (section 1.11) are not committed in `Tests/Fixtures/`. Either import the operator's original fixtures or commit deterministic seeds that reproduce the exact v1.1.0 failure before applying each fix.
- **External `cmark` and `cmark-gfm` binaries (`PR-18`, `PR-19`, `PR-20`, `PR-21`).** Neither `cmark` nor `cmark-gfm` nor the `tree-sitter` CLI is installed on `PATH`, and CI runs offline. `PR-18` through `PR-20` should run the 3,000-list second-reader check through macOS Foundation's built-in CommonMark parser (`AttributedString(markdown:)`) plus an optional `cmark` CLI cross-check locally. `PR-21` should commit both the `tree-sitter-markdown` `41ff24a` grammar patch and regeneration script (`npx tree-sitter-cli generate --abi 15`), and encode the 29 `cmark-gfm` expected cell matrices directly in `Tests/Fixtures/`.
- **Three of twelve reload jumps (`PR-09`).** Section 1.2 notes that the reload prototype jumped by 74, 95, and 245 pt in 3 of 12 spots for an unknown reason. Diagnose and fix that root cause on trunk before writing `BufferDiff` reload mapping.
- **Four jump prototype gaps (`PR-05`).** Live scroll must stop an animated jump, Find bar toggle at EOF must move text by 0 pt, first `End` press must stop at text end before extra bottom room, and making the window taller at EOF must not shift the heading.
- **Unprobed live-drag pause (`PR-02`, `PR-04`).** Pausing full-document layout while dragging a window edge or `ChromeSplitView` divider was not tried in the prototype. `NSSplitView` emits no dedicated drag-start or drag-end notifications, so `ChromeSplitView` needs explicit mouse-tracking hooks shared by `PR-02` and `PR-04`.
- **Wrapped-line `Shift+Up` and `Shift+Down` (`PR-08`).** Fix the prototype's off-by-one bug on wrapped lines before merge.
- **Git-invisible semantic conflict (`PR-08` and `PR-23`).** `PR-23` builds a second `ConcealmentPlan` in `EditorDocumentState` to measure the first 128 rows of a table. That call must pass `PR-08`'s pre-selection caret and open-table-row state, or the two plans disagree about which row is open.
- **Unknown cause of issue #47 (`PR-01`) and mark-reveal delta (`PR-21R`).** `PR-01` closes all leaked test windows, bounds `NSAttributedString(html:)` and three `while` loops, and installs `scripts/run-with-watchdog.sh` so any future CI freeze prints a `sample` stack trace (checking for `_estimatedTextLocationForVerticalOffset`). `PR-21R` measured the mark-reveal delta noted in section 2.3 again: it is about 0.2 ms now, and it goes into the redraw when marks appear (see the result in `PR-21R`).

---

## Release 1 (v1.1.1)

---

## PR-01. CI on PRs, release gate, watchdog, test hygiene, and macOS 15 minimum

No operator review gate is required because this pull request changes no runtime user interaction.

### Depends on

- [ ] Trunk `main` at commit `2441655`.

### Files

- [ ] `.github/workflows/ci.yml`
- [ ] `.github/workflows/release-please.yml`
- [ ] `Package.swift`
- [ ] `Resources/Info.plist`
- [ ] `README.md`
- [ ] `scripts/render-cask.sh`
- [ ] `scripts/test-packaging.sh`
- [ ] `scripts/run-with-watchdog.sh` (create, executable)
- [ ] `scripts/test-watchdog.sh` (create, executable)
- [ ] `Sources/GalleyApp/Panels/PanelCoordinator.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorHarness.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindDrawingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkAndTaskEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/FindBarBannerTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromePerfTests.swift`
- [ ] `Tests/GalleyAppTests/Panels/PanelsTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/AppQuitTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/FileLifecycleTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SlowSaveTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspacePerfTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V11OraclesTests.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardLiveTests.swift`

### Change

- [ ] Bump minimum macOS from 14 to 15 everywhere:
	- Change `.macOS(.v14)` to `.macOS(.v15)` in `Package.swift`.
	- Change `LSMinimumSystemVersion` from `14.0` to `15.0` in `Resources/Info.plist`.
	- Change `depends_on macos: :sonoma` to `depends_on macos: :sequoia` in `scripts/render-cask.sh` and update the assertion in `scripts/test-packaging.sh`.
	- Update the macOS requirement sentence in `README.md` to macOS 15 Sequoia.
- [ ] Add `scripts/run-with-watchdog.sh` and `scripts/test-watchdog.sh`:
	- Disable output buffering (`NSUnbufferedIO=YES` plus a small Python PTY or line-unbuffered supervisor), record the last `Test Case '...' started.` line, and watch silence duration (default 300 seconds, overridable via flag or env for testing).
	- On timeout, print the last running test, run `sample` on the child and all descendant PIDs, terminate the process group (`TERM` then `KILL`), and exit `124`. On normal finish, return the child's exact exit code.
	- Cover pass-through exit `0`, non-zero exit propagation, periodic output surviving past the timeout, and hung parent-plus-child sampling and exit `124` in `scripts/test-watchdog.sh`.
- [ ] Update `.github/workflows/ci.yml` and `.github/workflows/release-please.yml`:
	- Trigger `ci.yml` on `pull_request` (plus `workflow_dispatch` and `workflow_call` if shared with `release-please.yml`).
	- Expand `build-and-test` to matrix `[macos-15, macos-26]`, add `./scripts/test-packaging.sh` and `./scripts/test-watchdog.sh`, wrap test commands in `./scripts/run-with-watchdog.sh`, and add `timeout-minutes` to every job.
	- Add pre-release test jobs (`macos-15` and `macos-26`) to `release-please.yml` on the exact commit before `release-please`, make `release-please` depend on them via `needs:`, and keep `build-and-publish` at `timeout-minutes: 15`.
- [ ] Close every test window and remove leaked test preference files:
	- Close both `FloatingPanelWindow` instances in `PanelCoordinator` when `MainWindowController.shutdownWorkspaces()` or `close()` runs.
	- Add explicit teardown `close()` to `EditorHarness` (stopping watchers, clearing `contentView` and `editorController`, calling `orderOut(nil)` and `close()`) and wire it into every caller across `FindDrawingEditorTests`, `MarkdownEditingEditorTests` (including `pasteboard.releaseGlobally()`), `FindEditorTests`, `LinkAndTaskEditorTests`, and `FindBarBannerTests`.
	- Close leaked `MainWindowController`, `NSWindow` sheets, and standalone `QuickSwitcherPanel` windows in `FindBarBannerTests`, `FindEditorTests`, `AppQuitTests`, `FileLifecycleTests`, `SlowSaveTests`, `PanelsTests`, `OraclesTests`, `ChromeTests`, `ChromePerfTests`, `InputTests`, and `WorkspaceTests`, replacing unawaited `Task { @MainActor }` teardowns with `addTeardownBlock { @MainActor in ... }`.
	- Unlink `~/Library/Preferences/<suiteName>.plist` after `removePersistentDomain(forName:)` at all four `com.galley.tests.*` sites (`ChromeTests:1026`, `PanelsTests:1293`, `InputTests:453`, `V11OraclesTests:122`).
- [ ] Bound waits and fix flaky save timing:
	- Add explicit `.timeout` (or replace WebKit HTML parsing with a bounded helper) on `NSAttributedString(html:)` in `InputTests.swift:1274`, `OraclesTests.swift:1079`, and `ClipboardLiveTests.swift:30`.
	- Add finite deadlines to the unbounded `while` loops in `FindEditorTests.swift:654`, `FindEditorTests.swift:782`, and `WorkspacePerfTests.swift:421`.
	- Update `FileLifecycleTests.testClosingAFileWithUnsavedEdits` to wait for the save and close completion via `waitUntil` instead of sleeping 100 ms.

### Result you see

- [ ] Every pull request runs CI on `macos-15` and `macos-26`, `release-please.yml` blocks tagging when tests fail, a hung test prints its last test name and `sample` stack trace and exits `124`, a full local `swift test -c release` run leaves zero leaked `NSWindow` instances and zero `com.galley.tests.*` plist files, and packaged builds require macOS 15.

### Verification

- [ ] **Unit.** Run `./scripts/run-with-watchdog.sh -- swift test -c release`. Confirm all tests pass with zero skips in `OraclesTests`, `NSApp.windows` count does not grow across test suites, and `ls ~/Library/Preferences/com.galley.tests.*` returns no files after the run.
- [ ] **Live.** Run `./scripts/test-packaging.sh` and `./scripts/test-watchdog.sh` locally, and verify the PR's GitHub Actions checks turn green on both `macos-15` and `macos-26`. Run one throwaway branch or workflow check with a deliberately failing test to confirm `release-please.yml` stops before the `release-please` job runs. Pass predicate. Packaging assertions pass with `depends_on macos: :sequoia`, watchdog self-test exits `0` after proving timeout exit `124`, and a failing test prevents tag creation.
- [ ] **Perf.** Measure total wall time and peak `phys_footprint` of `swift test -c release` (baseline on `2441655` holds up to 703 open windows and 11 GB per SPEC section 1.15). Pass predicate. Peak memory during the full suite drops dramatically below 11 GB with no monotonically growing open-window count, and `build-and-publish` remains configured at `timeout-minutes: 15`.

---

## PR-02. Delete off-screen pruning, full layout up to 100k chars, off-screen fence refresh, and `Reader`

This pull request changes scrolling and live-resize behavior and requires operator review before merge.

### Depends on

- [ ] `PR-01` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/Fixtures/v1_SPEC.md` (copy of `docs/v1/SPEC.md`)
- [ ] `Tests/Fixtures/v1.1_SPEC.md` (copy of `docs/v1.1/SPEC.md`)
- [ ] `Tests/Fixtures/README.md` (copy of `README.md`)
- [ ] `Tests/GalleyAppTests/Support/Reader.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/ScrollAndFreezeRegressionTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/EditorPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Delete off-screen layout fragment pruning completely (do not replace with a gentler variant):
	- Remove `pruneOffscreenLayoutFragmentsIfNeeded(visibleStartLine:visibleEndLine:)`, `isPruningOffscreenFragments`, and its call in `updateVisibleLines` in `GalleyEditorController.swift`.
	- Remove `GalleyLayoutManagerDelegate.offscreenActiveRanges(keepingUTF16Range:in:)` in `GalleyLayoutFragment.swift`.
- [ ] Keep shorter documents (up to `100_000` UTF-16 code units) fully laid out:
	- Add a `layout()` override in `GalleyTextView.swift` and update `GalleyEditorController.layoutVisibleViewport()` to call `galleyTextLayoutManager.ensureLayout(for: galleyContentStorage.documentRange)` whenever `galleyTextStorage.length <= 100_000` and no live resize or sidebar divider drag is active.
	- Add live-resize (`NSWindow.willStartLiveResizeNotification` and `didEndLiveResizeNotification`) and `ChromeSplitView` divider-drag start and end hooks in `MainWindowController.swift` so dragging lays out only the visible screen and runs full-document layout once when the drag ends.
	- Keep documents above `100_000` characters viewport-scoped on open.
- [ ] Keep off-screen laid-out paragraphs visually accurate after edits:
	- In `EditorDocumentState.applyCharacterEdit` (around line 379), stop clipping `editResult.changedBlockRanges` to `newPlan.viewportUTF16Range`.
	- Audit boundary paragraphs (including `BlockEdgePosition` changes and `handleWillProcessEditing`'s `directlyEditedParagraphRange` skip) so typing an opening code fence at the top of a multi-hundred-paragraph document updates every paragraph below, including the 1 pt boundary paragraph noted in SPEC section 1.1, and Undo restores every paragraph identically to a freshly opened copy.
- [ ] Add fixtures, `Reader`, and regression tests:
	- Copy `docs/v1/SPEC.md`, `docs/v1.1/SPEC.md`, and `README.md` into `Tests/Fixtures/`.
	- Create `Reader` in `Tests/GalleyAppTests/Support/Reader.swift` that opens a real file in a real `MainWindowController` window, posts real wheel `NSEvent`s, and reports which lines are on screen and their y positions without forcing layout.
	- Add wheel-scroll tests covering `v1_SPEC.md`, `v1.1_SPEC.md`, `README.md`, and an uneven document three times the 100k limit in both view modes (down to the end and back up).
	- Add the top-fence plus Undo off-screen parity test.
	- Add the six freeze-regression sessions (`60`, `84`, `92`, `130`, `143`, and `201`) under a 900 MB memory-growth process guard (confirming sessions fail on v1.1.0 before the fix and pass after).
	- Update post-scroll fragment ceiling assertions in `EditorPerfTests.swift` (keeping the initial viewport-scoping check on open for `hostile_50k.md` per SPEC section 2.2) and verify `BannerPerfTests.swift:183` and `OraclesTests.swift:518-548`.

### Result you see

- [ ] Scrolling down and back up through any real document shows every line in order with zero blank screens and reaches the final line. Opening a code fence at line 1 restyles every paragraph below, Undo restores it cleanly, and dragging a window edge or sidebar divider stays smooth even near 100,000 characters.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ScrollAndFreezeRegressionTests|EditorTests|OraclesTests/testOracle3"`. Confirm zero skipped lines, zero wrong-way line moves, zero empty screens on the three real fixtures (and at most 1 skip in 5,000 steps on the 3x-limit uneven file), exact visual parity after opening a top fence and undoing, and all six recorded sessions completing under the 900 MB guard.
- [ ] **Live.** Launch Release `Galley.app` on `docs/v1/SPEC.md`, `docs/v1.1/SPEC.md`, `README.md`, and a 300k-character uneven document in both IDE and Mono modes. Wheel-scroll to the bottom and back to the top, drag the window edge and sidebar divider on a 95k-character document, then type a triple backtick at line 1 and press `Cmd+Z`. Run 300 random editing sessions on documents below 100,000 characters under the 900 MB guard. Pass predicate. Zero blank pages, zero skipped lines, zero freezes across all 300 sessions, and zero TextKit 1 fallbacks.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|ChromePerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms), scroll step max is 10.310 ms with 0 hitches (fail any hitch above 16.67 ms), and a 2,840-line short-line document near 100k chars is accepted up to 17.6 ms p99. Verify live-drag steps stay well under the 66 to 227 ms unpaused range. Measure memory growth after scrolling 6,700 lines of `hostile_50k.md` (expected about 35 MB).
- [ ] **Operator review gate.** Operator tests scrolling, window-edge drag, and sidebar-divider drag in Release `Galley.app` on `docs/v1.1/SPEC.md` and a 95k-character file before merge.

---

## PR-03. Inline parse 50 ms CPU limit, formatting crash guards, and named pipe `O_NONBLOCK`

No operator review gate is required because this pull request adds defensive freeze, crash, and hang guards without changing normal interactions.

### Depends on

- [ ] `PR-02` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Syntax/TreeSitterSupport.swift`
- [ ] `Sources/GalleyCore/Syntax/ChunkedInlineTreeCache.swift`
- [ ] `Sources/GalleyCore/Syntax/DocumentSymbolExtractor.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownInlineSpan.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownEditPlan.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownInlineRun.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownSource.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Tests/GalleyCoreTests/Syntax/SyntaxTests.swift`
- [ ] `Tests/GalleyCoreTests/Editing/FormattingEditingTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Cap inline Tree-sitter parses at 50 ms of thread CPU time and cache timeouts:
	- Extend `ManagedTSParser` in `TreeSitterSupport.swift` with an optional `cpuTimeLimitNanoseconds: UInt64?` using `ts_parser_parse_with_options` and `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`. Call `ts_parser_reset(rawPointer)` whenever a parse returns `nil` after cancellation so the next parse starts clean.
	- Pass `50_000_000` ns (50 ms) in `ChunkedInlineTreeCache`, `DocumentSymbolExtractor.githubSlug(for:)`, and `InlineSpanParser`.
	- Store `ManagedTSTree?` in `ChunkedInlineTreeCache.CacheEntry` so a timed-out paragraph is cached as `nil` for its exact bytes and subsequent lookups fall back to plain text immediately without reparsing.
- [ ] Guard formatting commands against overlapping deletions and leading BOM crashes:
	- Validate non-overlapping ascending splices in both `MarkdownInlineRun.removal(of:from:)` (returning `nil` before `addition(of:to:)` calls `inverse.applied`) and `MarkdownEditAssistant.plan(_:selection:)`, plus a defensive check in `[TextSplice].applied(to:base:)`, so overlapping deletions such as `a ***__[` with `Cmd+B` leave the text untouched instead of trapping.
	- Replace `NSString(string: String(decoding: ..., as: UTF16.self))` with `NSString(characters:length:)` in `MarkdownInlineRun.swift:287` (`withoutOuterSpaces`) and `MarkdownSource.swift:298` (`characterRange(at:)`) so files starting with a UTF-8 or UTF-16 BOM format cleanly.
- [ ] Refuse named pipes without blocking:
	- Add `O_NONBLOCK` to `Darwin.open` in `CoordinatedDocumentIO.readSingleFD(url:readPath:)` (`CoordinatedDocumentIO.swift:473`) and `GalleyEditorController.readSingleFD(url:)` (`GalleyEditorController.swift:1135`). Existing `S_IFREG` checks then immediately reject FIFOs with `CoordinatedDocumentIOError.notRegularFile`.

### Result you see

- [ ] Opening a 64 KB paragraph of unclosed `**` and `__` renders it as plain text within one second and accepts keystrokes within 200 ms. Formatting `a ***__[` or text starting with a BOM never crashes Galley. Running `galley <named-pipe>` fails immediately with a plain message instead of hanging.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SyntaxTests|FormattingEditingTests|FileSystemTests|EditorTests"`. Confirm a 16 KB and 64 KB hostile inline paragraph time out cleanly and cache their fallback while every paragraph in the normal test corpus keeps identical AST and styling. Confirm `a ***__[` plus every recorded crashing selection and BOM-prefixed inputs never trap under bold, italic, strikethrough, or code commands. Confirm loading a `mkfifo` path returns `.notRegularFile` in under 100 ms.
- [ ] **Live.** Build Release `Galley.app`. Open a 64 KB hostile `**`/`__` file and type a character in it. Open a BOM-prefixed Markdown file and press `Cmd+B` on line 1. Create a FIFO with `mkfifo /tmp/galley-fifo.md` and run `GalleyApp --open /tmp/galley-fifo.md --smoke-exit` (or `galley`). Pass predicate. 64 KB file opens in under 1.0 s and takes a keystroke in under 0.2 s, BOM formatting succeeds without crashing, and the FIFO exits immediately with an error message.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "SyntaxPerfTests|EditingPerfTests"`. Compare against trunk baselines (`2441655`). `SyntaxPerfTests` steady-state per edit p99 is 1.777 ms (fail median above 2.5 ms or p99 above 8.33 ms), first post-stabilization keystroke max is 3.055 ms (fail above 15.0 ms), and `EditingPerfTests` inline styles p99 is 0.203 ms (fail at or above 2.0 ms).

---

## PR-03R. v1.1.1 release oracle gate and release notes check

This pull request gates tagging and shipping `v1.1.1` and requires operator review before merge.

### Depends on

- [ ] `PR-03` merged to `main`.

### Files

- [ ] `scripts/verify-oracles.sh`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V11OraclesTests.swift`
- [ ] `docs/v1.2/PLAN.md` (check off v1.1.1 progress if tracked, do not delete)

### Change

- [ ] Update `scripts/verify-oracles.sh` and `OraclesTests` for the v1.1.1 oracle changes in SPEC sections 2.2 and 3:
	- Reword v1 oracle 3 in `verify-oracles.sh` so opening a long document verifies viewport-scoped layout and wheel-scrolling proves every line is shown once in order.
	- Add v1.1.1 clauses to `verify-oracles.sh` covering real-window wheel scrolling (Oracle 1 v1.1.1 scope), 64 KB hostile paragraph, named pipe refusal, and the six freeze-regression sessions (Oracle 7 v1.1.1 scope).
- [ ] Confirm Release Please changelog notes for `v1.1.1` state that macOS 15 Sequoia is now the minimum and macOS 14 users keep `v1.1.0`.

### Result you see

- [ ] `./scripts/verify-oracles.sh` passes end to end on Release `Galley.app` and on `macos-15`, `macos-26`, and the newest macOS, clearing `v1.1.1` to tag and publish through `release-please.yml`.

### Verification

- [ ] **Unit.** Run `./scripts/run-with-watchdog.sh -- swift test -c release --filter "OraclesTests|V11OraclesTests|ScrollAndFreezeRegressionTests"`. Confirm zero failures and zero skips.
- [ ] **Live.** Run full `./scripts/verify-oracles.sh` (including `./scripts/xctrace-audit.sh`, TSan, ASan, `ax-inspect.swift`, and Light and Dark screenshots) on a Mac running the newest macOS, plus verify the 300 random editing sessions below the 100k limit finish with zero freezes. Pass predicate. `.build/oracle-report.json` reports `PASS` for every oracle, zero TSan races, zero ASan errors, and zero AppKit links in `GalleyCore`.
- [ ] **Perf.** Audit `.build/xctrace-summary.json` against trunk baselines. `edit -> parse -> layout -> frame` p99 is 9.671 ms (fail above 16.0 ms). `hostile_50k` hitches are `0` (fail above `0`). `Cmd+T` p99 is 2.697 ms (fail above 10.0 ms). `Workspace switch` max is 25.106 ms (fail above 50.0 ms). Footprint drift must stay at or below 15.0 MiB, and FD delta must stay at or below 0.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, `.build/xctrace-summary.md`, and CI checks on `macos-15` and `macos-26`, then approves merging `PR-03R` and the `v1.1.1` release PR.

---

## Release 2 (v1.2)

---

## PR-04. Single `ReadingPosition` owner for resize, sidebar, mode, bars, and unloaded Workspaces

This pull request changes scroll anchoring across resize, view-mode switches, banners, Find bar, and unloaded Workspaces, and requires operator review before merge.

### Depends on

- [ ] `PR-02` merged to `main` (branch from `main` after `PR-03R`).

### Files

- [ ] `Sources/GalleyApp/Workspace/WorkspaceScrollRestorer.swift` (delete)
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceModels.swift`
- [ ] `Sources/GalleyApp/Workspace/WarmWorkspaceCache.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromePerfTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspacePerfTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Make `GalleyEditorController.ReadingPosition` the single owner of reading position and delete legacy scroll restorers:
	- Delete `Sources/GalleyApp/Workspace/WorkspaceScrollRestorer.swift`, `MainWindowController.restoreExactScrollYIfNeeded(_:)`, `GalleyEditorController.restoreScrollYAfterFullReplacement(_:)`, all four forced `setFrameSize` height calls (`WorkspaceScrollRestorer.swift:86,102`, `GalleyEditorController.swift:1085`, `MainWindowController.swift:2270`), and saved `scrollY` variables in `setChromeMode(_:)` and `setConflictBannerState(_:)`.
	- Expose `ReadingPosition` internally across `GalleyApp`. Capture the top visible paragraph and its screen distance even when `clipView.bounds.minY == 0`. Change `restore(nil)` to leave the page where it is instead of jumping to the top. Clamp near the end of a document so the bottom of the text stays at the bottom of the viewport.
- [ ] Anchor reading position across every layout or chrome transition:
	- Capture `ReadingPosition` once when a window live-resize or `ChromeSplitView` sidebar divider drag starts, re-apply it as width changes, and clear it when the drag ends.
	- Wrap `setChromeMode(_:)`, `setConflictBannerState(_:)`, Find bar open and close (covering top lines rather than pushing text down), `handleContainerWidthDidChange(_:)`, and `applyCleanAutoReload(_:)` (interim path before `PR-09` adds `BufferDiff` mapping) in `ReadingPosition` preservation.
	- Store `ReadingPosition?` on `WorkspaceScrollSelectionState` and `DehydratedWorkspaceState` so returning to an unloaded Workspace restores the same top line within 1 pt. Keep a single non-`setFrameSize` numeric fallback on `GalleyEditorController` for v1.1 `session.json` `verticalScrollOffset` until `PR-10` adds the four new session fields.
	- Replace `WorkspaceScrollRestorer.restore` in `AppMain.swift:1670` (`--workspace-live-probe`).
- [ ] Update existing tests pinned to raw `scrollY` numbers per SPEC sections 1.2 and 2.2:
	- Update `ChromeTests.swift:669`, `ChromePerfTests.swift:150,220`, `EditorTests.swift:1058`, `FindEditorTests.swift:318-323`, `BannerTests.swift:306,324`, `BannerPerfTests.swift:148-155`, `WorkspaceTests.swift:204,233,242,731-750`, `WorkspacePerfTests.swift:159,246`, and `OraclesTests.swift:651,861,878,890,956` to assert that the top visible line stays within 1 pt (and remove direct calls to `WorkspaceScrollRestorer`).
	- Confirm Esc in Find still returns to the pre-search place, marks appearing or hiding still leave text stationary, and switching between loaded Workspaces stays untouched.

### Result you see

- [ ] Narrowing or widening the window, dragging the sidebar divider, toggling between Technical IDE and Monospace Writer modes, opening or closing the Find bar or conflict banner (including at line 1), and returning to an evicted Workspace all keep the exact top line at the exact same screen height within 1 pt, with zero blank pages.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ChromeTests|EditorTests|FindEditorTests|BannerTests|WorkspaceTests|OraclesTests"`. Confirm top-line vertical error stays within `1.0 pt` for every case above on `Tests/Fixtures/v1.1_SPEC.md`, including near document end and at `scrollY == 0`.
- [ ] **Live.** Launch Release `Galley.app` on `docs/v1.1/SPEC.md` scrolled to line 124. Drag the window narrower and wider, drag the sidebar divider, press `Cmd+Shift+M` twice, press `Cmd+F` and `Esc`, and cycle through 7 Workspaces to force eviction and return. Pass predicate. Line 124 remains at the top edge within 1 pt after every action, Find bar covers lines without moving text, and zero blank screens appear.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ChromePerfTests|WorkspacePerfTests|BannerPerfTests"`. Compare against trunk baselines (`2441655`). Mode toggle p99 is 13.225 ms (fail above 16.0 ms), conflict banner show p99 is 1.896 ms (fail above 8.33 ms), warm Workspace switch p99 is 4.551 ms (fail above 8.33 ms), dehydrated rehydration max is 27.350 ms (fail above 50.0 ms), footprint drift stays at or below 15.0 MiB, and FD delta stays at or below 0.
- [ ] **Operator review gate.** Operator resizes the window, drags the sidebar, toggles modes, and opens the Find bar at the top and bottom of `docs/v1.1/SPEC.md` in Release `Galley.app` before merge.

---

## PR-05. Unified `jump(to:placing:)`, dynamic bottom room, and marked outline row

This pull request changes jump animation, heading landing height, bottom scroll padding, `End` key behavior, and outline tracking, and requires operator review before merge.

### Depends on

- [ ] `PR-04` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Chrome/DocumentSymbolsView.swift`
- [ ] `Sources/GalleyApp/Chrome/FloatingOutlinePopoverView.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindDrawingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/JumpAndOutlineTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Replace `reveal(_:)`, `center(_:)`, `scrollY(centering:)`, and `jumpToSymbol`'s single-shot scroll with one unified `GalleyEditorController.jump(to:placing:)`:
	- Support `.top` for outline clicks and `#heading` links, placing the top of the heading's first line 24 pt below the top edge of `contentView` (below any Find bar or banner) without scrolling if the entire document fits the window. Support `.center` for Find matches, skipping scroll if the match is already comfortably visible.
	- Animate over 180 ms ease-out, pre-positioning far jumps a third of a screen away to show direction, re-resolving the target fragment on every step until settled within 1 pt, letting the latest click cancel any prior jump, and skipping animation under Reduce Motion.
	- Cancel any active jump immediately on `NSScrollView.willStartLiveScrollNotification` (closes prototype gap 1).
- [ ] Add dynamic extra room below the text for trailing headings and close the remaining three prototype gaps:
	- Reserve just enough bottom padding so the last heading can land at 24 pt from the top, and zero room when the document fits the window or when the final section is at least as tall as the viewport.
	- Recompute extra room cleanly on document edits, viewport height changes, and Find bar or banner open and close so toggling the Find bar at the end of the document moves text by `0 pt` (gap 2) and making the window taller at the end keeps the heading stationary (gap 4).
	- Override `End` key navigation in `GalleyTextView.swift` so the first press stops at the end of the text before the extra room (gap 3).
- [ ] Unify sidebar and floating outline tracking on "last thing you moved":
	- Caret moves, typing, and heading clicks mark the section containing the caret.
	- Scrolling (including Page Up, Page Down, Home, and End when the caret leaves the screen) marks the last heading whose first line starts at most 48 pt below the top edge, and clears the mark above the first heading.
	- Change the marked row once during an animated jump.
	- In `DocumentSymbolsView.swift` and `FloatingOutlinePopoverView.swift`, call `tableView.scrollRowToVisible` only when `activeSymbolIndex` changes to a different row so typing never resets the reader's own outline scroll.
	- Preserve existing caret placement at heading start, editor focus, floating outline auto-close when overlapping text, and **Copy Path and Heading Reference** caret behavior.
- [ ] Migrate test callers `FindEditorTests.swift:234,241,251` and `FindDrawingEditorTests.swift:305` from `reveal(_:)` to `jump(to:placing: .center)` and update `AppMain.swift:2010` if needed.

### Result you see

- [ ] Every outline click and `#heading` link in both sidebar and floating outline lands the top of the heading's first line 24 pt below the top edge (or below the Find bar or banner) on the first click, even in documents with tall tables or above 100,000 characters. Manual scrolling cancels an in-flight jump, and the active outline row tracks scrolling smoothly without jumping back while you type.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "JumpAndOutlineTests|FindEditorTests|ChromeTests"`. Confirm every heading in `docs/release-and-homebrew/SPEC.md`, a document with long tables, and a document above 100,000 characters lands within `1.0 pt` of `24 pt` on the first click from top, middle, bottom, and the preceding heading in both IDE and Mono modes. Confirm all four prototype gaps are covered by failing-before-fix assertions, and confirm the marked row tracks a full scroll from top to bottom.
- [ ] **Live.** Launch Release `Galley.app` on `docs/release-and-homebrew/SPEC.md` and `Tests/Fixtures/wide_pipe_table.md` in both view modes. Click headings from top, bottom, and middle, interrupt a far jump with a wheel scroll, toggle `Cmd+F` and resize the window taller at the last heading, press `End`, scroll the outline manually, and type in the editor. Pass predicate. Every click lands at `24 pt` within 1 pt, manual scroll halts the animation immediately, Find bar and resize at EOF cause 0 pt shift, first `End` stops at the text end, and typing never scrolls the outline back.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|ChromePerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms), scroll step max is 10.310 ms (fail any hitch above 16.67 ms), and `V11OraclesTests/testFarCaretMovesLeaveTheTextInBetweenAlone` fails if redraw exceeds 20,000 chars or exceeds the 750 ms freeze gate.
- [ ] **Operator review gate.** Operator tests outline clicks, jump motion, Reduce Motion, and bottom-of-document scrolling in Release `Galley.app` before merge.

---

## PR-06. `LineBox`, `textRise`, table row height stability, and shared `Shot` helper (#46)

This pull request changes text vertical centering, caret and selection height, card padding, and table row heights, and requires operator review (including visual eye comparison per issue #46) before merge.

### Depends on

- [ ] `PR-05` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Sources/GalleyApp/Editor/MatchHighlights.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+Pointer.swift`
- [ ] `Sources/GalleyApp/Chrome/LineNumberGutterView.swift`
- [ ] `Tests/GalleyAppTests/Support/Shot.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/LineMetricsAndSpacingTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/FindDrawingEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V11OraclesTests.swift`

### Change

- [ ] Introduce `LineBox(font:multiple:)` in `EditorTheme.swift` and delete `lineHeightMultiple`:
	- Compute whole-point line height, top space above capitals, bottom space below baseline, and rise in `LineBox`.
	- Set only `minimumLineHeight` on all paragraph styles and delete `lineHeightMultiple` (stored property and all 17 style assignments in `EditorTheme.swift`). Do not use `lineSpacing`.
	- Calibrate `fencedCodeVerticalPadding`, `frontmatterVerticalPadding`, `tableHeaderVerticalPadding`, and `tableCellVerticalPadding` to match the SPEC section 1.4 targets. A code block in Mono measures 16.5 and 17.0 pt top and bottom, and 17.5 and 18.0 pt at the sides. A table row with the caret measures 11.0 and 11.5 pt for header, 10.0 and 10.5 pt for body, and 12 pt at the left. Frontmatter measures 13.0 and 13.0 pt, and caret and selection measure 7.0 and 7.0 pt in body and code.
- [ ] Lift glyph drawing via `GalleyLayoutFragment.textRise` without changing layout geometry:
	- Add `textRise: CGFloat` on `GalleyLayoutFragment`, translate text drawing in `draw(at:in:)` by `-textRise`, and verify `renderingSurfaceBounds` never clips lifted ascenders when `topMargin == 0`.
	- Apply the same `-textRise` consistently to `baselineYForFirstLine`, `drawLine(_:color:at:in:)`, `boxes(ofText:at:)`, bullets, checkboxes, hanging marks, language badge (deleting the ad-hoc `+ 4` fallback at line 693), Find highlights (`MatchHighlights.swift` without double-correcting), pointer hit-testing (`GalleyTextView+Pointer.swift`), and `LineNumberGutterView.swift:175-180`.
- [ ] Keep table row height stable when the caret enters or leaves a row:
	- Compute the finished `rowHeight` in `PipeTableLayoutEngine.swift` even when `row.isActive == true` (currently returns `0` at lines 285 and 287).
	- In `GalleyLayoutFragment.topMargin` and `bottomMargin`, size an active raw row to match its finished height (unless the raw Markdown wraps onto additional lines) with balanced vertical padding instead of hardcoded `+ 4`.
- [ ] Build `Shot` and replace the four private pixel helpers:
	- Create `Tests/GalleyAppTests/Support/Shot.swift` rendering a view or window and measuring space above capitals, space below baseline, and spot colors and contrast.
	- Replace `Drawing` (`FindDrawingEditorTests.swift:7-87`), `renderFragmentsToBitmap` (`EditorTests.swift:1473-1499`), `renderFragmentsToBitmapPixels` (`EditorTests.swift:1874-1915`), and `Pixel`/`pixels(in:of:)` (`V11OraclesTests.swift:362-395`) with `Shot`.
	- Update the "0.00 pt" oracle assertions in `EditorTests.swift:868,2813`, `OraclesTests.swift:527-547`, and `V11OraclesTests.swift:260-284` to compare where the text below stands rather than raw `scrollY` (SPEC section 2.2).

### Result you see

- [ ] Carets, selection highlights, Find highlights, code blocks, frontmatter cards, and active table rows sit visually centered around capitals and baselines within 0.5 pt. Entering or leaving a single-line table row no longer shifts the text below the table, and line numbers, bullets, checkboxes, hanging `#` and `>` marks, and language badges align on the exact text baseline.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "LineMetricsAndSpacingTests|FindDrawingEditorTests|EditorTests|OraclesTests/testOracle3|V11OraclesTests/testOracle3"`. Confirm `Shot` measures top-above-capitals and bottom-below-baseline within `0.5 pt` of each other across body prose, headings, quotes, lists, tasks, fenced code, frontmatter, and raw and finished table rows in both IDE and Mono modes. Confirm a code block in Mono measures 16.5 to 18.0 pt on all four sides, an active table row measures 10.0 to 12.0 pt top, bottom, and left, and text below a table moves `0.00 pt` when the caret enters and leaves a row.
- [ ] **Live.** Capture before and after Light and Dark screenshots of Release `Galley.app` (`--screenshot`) in both Technical IDE and Monospace Writer modes showing prose, caret, selection, line numbers, code block with language badge, quote bar, frontmatter, and active table row. Pass predicate. Visual inspection confirms zero clipping, zero misaligned line numbers or quote bars, and balanced spacing matching SPEC section 1.4.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|ChromePerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms), conceal toggle median is 1.299 ms (fail above 2.0 ms), and scroll step max is 10.310 ms (fail any hitch above 16.67 ms).
- [ ] **Operator review gate.** Operator inspects before and after screenshots of line numbers, code blocks, quote bars, carets, and active table rows (as requested by issue #46) before merge.

---

## PR-07. See-through cards via `pageTint`, whole-pixel edges, and raw table pipe contrast

This pull request changes card fill compositing and selection visibility in code blocks, frontmatter, inline code, and raw table rows, and requires operator review before merge.

### Depends on

- [ ] `PR-06` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Chrome/ChromePalette.swift`
- [ ] `Sources/GalleyApp/Editor/EditorTheme.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyContentStorageDelegate.swift`
- [ ] `Tests/GalleyAppTests/Editor/SelectionVisibilityTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Convert opaque card fills to translucent `pageTint(light:dark:)` fills:
	- Add `pageTint(light:dark:)` in `ChromePalette.swift` (or `EditorTheme.swift`) computing the lowest-alpha color that composites identically over the Light (`0xFFFFFF`) and Dark (`0x16181D`) canvas grounds.
	- Apply `pageTint(light:dark:)` to `fencedCodeBackgroundColor`, `frontmatterBackgroundColor`, `tableActiveRowBackgroundColor`, and `inlineCodeBackgroundColor` in `EditorTheme.swift`, keeping unselected card colors pixel-identical and `renderingAttributes` empty.
- [ ] Eliminate translucent seam overlap on multi-line cards:
	- Remove `topBleed: 0.5` and `bottomBleed: 0.5` in `GalleyLayoutFragment.swift:673-674,708-709` and snap card boundaries to whole device pixels in both `GalleyLayoutFragment.swift` and `PipeTableLayoutEngine.drawActiveRow`.
- [ ] Keep raw table pipes visible inside dark selections:
	- Update `GalleyContentStorageDelegate.swift:781` (`.pipeTablePipe`) to use `theme.revealedDelimiterColor` instead of `theme.tablePipeColor`.
	- Update `EditorTests.swift:2075` and `EditorTests.swift:2266` to expect `theme.revealedDelimiterColor`.

### Result you see

- [ ] Selecting text inside fenced code, quoted code, frontmatter, inline code, or raw table rows shows AppKit's native accent selection highlight (and unfocused gray selection when inactive) cleanly with zero seams between lines and readable `|` delimiters, while unselected cards look unchanged.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SelectionVisibilityTests|EditorTests|FindDrawingEditorTests"`. Confirm with `Shot` that unselected card pixel colors match the pre-change RGB values, adjacent card rows show zero seam line at 1x and 2x scale, and selected spots in fenced code, quoted code, frontmatter, and raw table rows differ from unselected spots by contrast at least `1.3` in Light and Dark, both focused and unfocused, with empty `renderingAttributes`.
- [ ] **Live.** Launch Release `Galley.app` in Light and Dark appearances, select across a fenced code block, a quoted code block, YAML frontmatter, and a caret-opened table row, then switch focus away to another window and back. Pass predicate. Selection is clearly visible in every construct in both focused and unfocused states with no horizontal seam lines between code lines.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms), and scroll step max is 10.310 ms (fail any hitch above 16.67 ms).
- [ ] **Operator review gate.** Operator inspects Light and Dark screenshots (focused and unfocused) of selections across code, frontmatter, and raw table rows before merge.

---

## PR-08. `GalleySelectionNavigation`, rendered table selection, and Up and Down column memory

This pull request changes mouse dragging, double-click, triple-click, selection rendering in tables, and vertical arrow-key column tracking, and requires operator review before merge.

### Depends on

- [ ] `PR-07` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyApp/Editor/GalleySelectionNavigation.swift` (create)
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/TableSelectionAndNavigationTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/SelectionVisibilityTests.swift` (created in `PR-07`)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindDrawingEditorTests.swift`

### Change

- [ ] Open a table row only on a caret, an already-open row, or a Find step (SPEC sections 1.5 and 2.2):
	- Extend `ConcealmentPlan.build(...)` and `EditorDocumentState` to track the pre-selection open table row, mouse-down tracking state, and Find-reveal flag. Never open a finished table row because a non-empty selection enters it. Keep an already-open row open while a selection grows out of it, and let `FindController.select(_:)` open a row when stepping to a match inside it.
- [ ] Add `GalleySelectionNavigation` and delete the `mouseDown` early return:
	- Create `GalleySelectionNavigation`, a subclass of `NSTextSelectionNavigation`, installed on `galleyTextLayoutManager` in `GalleyTextView.init`. Map pointer coordinates and x offsets onto rendered table cells via `GalleyLayoutFragment` and `PipeTableLayoutEngine` (including reverse UTF-16 offset to x lookup for drags, double-clicks, triple-clicks, and Shift+clicks).
	- Delete the rendered-table early return in `GalleyTextView.mouseDown(with:)` (`GalleyTextView.swift:550-573`). Suppress insertion point drawing while `super.mouseDown(with:)` is active over a rendered row, and after `super.mouseDown(with:)` returns (mouse up), open the row only if `selectedRange().length == 0`.
- [ ] Draw selection highlights on finished table rows:
	- In `PipeTableLayoutEngine.drawRenderedRow` and `GalleyLayoutFragment`, draw selection highlights after row fill and before cell text, filling the full row height and spanning across grid lines between cells (`selectedTextBackgroundColor` when focused, `unemphasizedSelectedTextBackgroundColor` when unfocused).
	- Redraw visible rendered table fragments on selection changes and window key or first-responder transitions. Keep `renderingAttributes` empty and keep `Cmd+C` copying raw Markdown and `Cmd+Shift+C` copying a real table.
- [ ] Preserve horizontal column on Up and Down and skip folded delimiter rows:
	- Override `moveUp(_:)`, `moveDown(_:)`, `moveUpAndModifySelection(_:)`, and `moveDownAndModifySelection(_:)` in `GalleyTextView.swift` to keep the remembered x column across tables and blank lines in prose, skip folded `|---|---|` rows (Left and Right still open them), fix the wrapped-line off-by-one bug with `Shift+Up` and `Shift+Down`, and reset the remembered column on any other key, click, or edit.
- [ ] Update affected existing tests:
	- Update `ConcealmentTests.swift:1098-1114` (`testTier1PipeTables` multi-row selection no longer sets `isActive == true`), `EditorTests.swift:2218-2239` (post matching `leftMouseUp` before `mouseDown`), and verify `FindDrawingEditorTests.swift:142-155`.

### Result you see

- [ ] Dragging across a finished table selects the exact visible words character by character without popping rows into raw Markdown or changing row height. Double-click selects the word under the pointer, triple-click selects the row, clicking and releasing opens the row for editing, selection highlights are clearly visible in Light and Dark with and without focus, and pressing `Shift+Down` three times then `Shift+Up` three times returns the exact starting selection.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "TableSelectionAndNavigationTests|SelectionVisibilityTests|ConcealmentTests|EditorTests|FindDrawingEditorTests"`. Confirm selected vs unselected spots on finished table rows reach contrast at least `1.3` (at least `1.2` for unfocused header) in Light and Dark. Confirm dragging, double-clicking, and triple-clicking at every x position across a rendered table pick the exact words with `0 pt` row-height change. Confirm `Cmd+C` copies exact raw Markdown, Up and Down skip `|---|---|` while Left and Right open it, and `Shift+Down` three times then `Shift+Up` three times over wrapped lines, blank lines, and tables restores the exact starting selection.
- [ ] **Live.** Launch Release `Galley.app` on `Tests/Fixtures/wide_pipe_table.md` in Light and Dark modes. Drag across cells and rows, double-click individual words, triple-click a row, press `Cmd+C` and verify clipboard raw Markdown, click a cell to open raw Markdown on release, and move with Up, Down, `Shift+Up`, and `Shift+Down` across wrapped prose, blank lines, and the table. Pass predicate. Zero row-height jumps during drag, exact word selection under pointer, visible focused and unfocused selection, and reversible Shift vertical navigation.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConcealmentPerfTests|EditorPerfTests"`. Compare against trunk baselines (`2441655`). `ConcealmentPerfTests` per move p99 is 0.052 ms (fail median above 0.25 ms or p99 above 1.0 ms), `EditorPerfTests` typing p99 is 4.136 ms (fail above 16.0 ms), and scroll max is 10.310 ms (fail any hitch above 16.67 ms).
- [ ] **Operator review gate.** Operator drags, double-clicks, copies, and arrow-navigates a pipe table in Release `Galley.app` before merge.

---

## PR-09. Reload with `BufferDiff` place, 250 ms half-written guard, undoable reload, typing guard (#42), and filled **View Diff**

This pull request changes reload recovery, conflict banner emphasis, and external-edit handling, and requires operator review before merge.

### Depends on

- [ ] `PR-04` merged to `main` (serialize on `GalleyEditorController.swift` after `PR-08`).

### Files

- [ ] `Sources/GalleyCore/Codec/BufferDiff.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Banner/ConflictBannerView.swift`
- [ ] `Sources/GalleyApp/Banner/ConflictDiffSheet.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Tests/GalleyCoreTests/Codec/CodecTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/ReloadUndoAndPlaceTests.swift` (create)
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Diagnose and fix the 3-of-12 reload reading-position jumps first (SPEC section 1.2 "Open"):
	- Reproduce the 74, 95, and 245 pt jumps on `docs/v1.1/SPEC.md` before writing `BufferDiff` mapping, record the root cause in the PR description, and fix it at its source.
- [ ] Map reading position, caret, and selection across disk reloads through `BufferDiff`:
	- Expose a public line-correspondence mapping helper on `BufferDiff` in `BufferDiff.swift`. If the old top line survived, map to its new line. If deleted, use the next surviving line or else the last surviving line before it. When `BufferDiff` exceeds its 4,096-line edit cap, match the nearest line with identical text or else preserve the fractional share of the document.
	- Apply the same mapping on clean auto-reload, explicit **Reload from Disk**, and reload Undo and Redo.
- [ ] Guard against half-written external files:
	- In `CoordinatedDocumentIO` and `WorkspaceCoordinator.catchUp(_:)`, when a watcher-driven read returns empty text or a strict prefix of the currently open text, wait 250 ms off the main thread and re-read once before emitting auto-reload or conflict state. Never delay other reloads and never delay an explicit click on **Reload from Disk**.
- [ ] Make every reload one undo step named `"Reload from Disk"`:
	- Replace `editorUndoManager.removeAllActions()` in `GalleyEditorController.applyCleanAutoReload(_:)` with an undoable replacement keeping earlier undo steps. Each silent reload is a step of its own. Only an empty or cut-off version joins the one after it.
	- Undo restores old text, encoding, line endings, and reading position as unsaved text while keeping the freshly read disk `FileIdentity` as the known disk version (so `Cmd+S` saves cleanly unless disk changed again). Redo marks clean only if the disk still holds that version.
- [ ] Preserve text typed while a reload runs (#42) and put the safe button first:
	- In `GalleyEditorController.reloadFromDisk()`, capture `editRevision`, read with `documentIO.load(url: fileURL, track: false)` without mutating tracked state, and check `editRevision` on completion. If the user typed meanwhile, keep the buffer text and show the conflict banner again with the newly read snapshot.
	- In `ConflictBannerView.swift`, make `viewDiffActionButton` use `.primaryAmber` (filled) and `reloadActionButton` use `.secondarySlate`. In `ConflictDiffSheet.swift`, make `reloadActionButton` use `.secondarySlate` so no button is filled.
- [ ] Update `BannerTests.swift:306,308,324` (`canUndo` is now `true` after clean reload) and `OraclesTests.swift:651`.

### Result you see

- [ ] When another app inserts lines above your position or truncates a clean file, your line stays within 1 pt, half-written truncations do not flash empty, `Cmd+Z` brings back your previous text and place after any reload, typing during a slow reload is never dropped, and **View Diff** is the primary button on the conflict bar.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ReloadUndoAndPlaceTests|BannerTests|CodecTests|FileSystemTests|OraclesTests/testOracle4"`. Confirm all 12 positions on `docs/v1.1/SPEC.md` hold within `1.0 pt` when another app inserts 20 lines above. Confirm truncating then finishing a write within 200 ms never flashes empty while a real truncation displays empty within 500 ms. Confirm Undo and Redo after clicked reload and after external empty-file reload preserve place, disk identity, and subsequent `Cmd+S`. Confirm typing during an injected slow reload keeps typed text and re-shows the conflict bar, and **View Diff** is the sole filled button on the banner with none filled on the diff sheet.
- [ ] **Live.** Launch Release `Galley.app` on a temp copy of `docs/v1.1/SPEC.md` scrolled to line 122. From a shell, prepend 15 lines atomically, then truncate the file to 0 bytes, press `Cmd+Z` to recover it, edit a line, modify the file externally to trigger the conflict banner, click **Reload from Disk**, and press `Cmd+Z` again. Pass predicate. Line 122 stays within 1 pt after the external prepend, `Cmd+Z` restores the full text after both truncation and explicit reload, and **View Diff** is the filled button.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "BannerPerfTests|FileSystemPerfTests"`. Compare against trunk baselines (`2441655`). `BannerPerfTests` clean auto-reload median is 538.585 ms (fail if above 25% regression over base), conflict banner show p99 is 1.896 ms (fail above 8.33 ms), `FileSystemPerfTests` external detection p99 is 24.231 ms (fail above 40.0 ms), and 400-file checkout main-thread stall max is 0.514 ms (fail above 5.0 ms).
- [ ] **Operator review gate.** Operator inspects the updated conflict banner, diff sheet, and Undo after reload in Release `Galley.app` before merge.

---

## PR-10. Relaunch place and caret, per-file places, async session writes, and sidebar highlight after open

This pull request changes relaunch restoration, file switching within a Workspace, session persistence timing, and sidebar highlight timing, and requires operator review before merge.

### Depends on

- [ ] `PR-09` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Session/SessionSnapshot.swift`
- [ ] `Sources/GalleyCore/Session/SessionStore.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceModels.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/SessionTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/FileLifecycleTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SessionPersistenceAndPlaceTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`

### Change

- [ ] Extend `PersistedActiveFile` with four optional fields while keeping bidirectional v1.1 compatibility:
	- Add optional top-paragraph offset, paragraph SHA-256 or FNV hash (keeping user text out of `session.json`), distance from top (`Double`), and caret or selection range to `PersistedActiveFile` in `SessionSnapshot.swift`, continuing to write `verticalScrollOffset`.
	- On relaunch, if the paragraph at the stored offset has a different hash, pick the nearest paragraph with the matching hash. If none matches, clamp the stored offset to document length. Fall back to `verticalScrollOffset` when the new fields are absent. Restore the caret or selection so typing after restart lands where the caret was.
	- Add a compatibility test confirming v1.1 drops unknown keys cleanly so an older `verticalScrollOffset` never overrides newer fields after round-tripping.
- [ ] Remember per-file places inside each Workspace and guard re-opening the active file:
	- Store per-file `ReadingPosition` and selection keyed by `CanonicalFilePath` on `WorkspaceSession`. Restore them when switching back to a file, unless a `#heading` link was clicked (link wins).
	- Make opening the already-open file a no-op (preserving Undo and scroll) unless a `#heading` link jumps within it.
	- Update `WorktreeSidebarView.swift:425,525` so the sidebar highlights a file only after open succeeds (leaving highlight on the current file if open fails).
- [ ] Write the session continuously and stop wiping the Workspace list on file launch:
	- In `AppMain.swift:439`, always restore the saved session first, then open any launch path on top.
	- Persist `session.json` off the main thread (serial background queue, last write wins) on every Workspace open, close, active switch, active file change, and `NSApplication.didResignActiveNotification`. Disable writes during smoke and probe runs.
	- Require `--session-file` whenever `--workspace-live-probe` is passed (exit non-zero if omitted so the real user session is never overwritten).
- [ ] Update schema tests in `DomainModelsTests.swift:244`, `SessionTests.swift:246,293`, `OraclesTests.swift:921-929`, `AppMain.swift:1833` (`runWorkspaceRelaunchProbe`), and `FileLifecycleTests.swift:823`.

### Result you see

- [ ] Quitting (or crashing via `kill -9`) and restarting Galley restores all open Workspaces, puts the exact top line back within 1 pt (even if another app prepended 10 lines while Galley was closed), and places the caret where you left it so typing lands there instead of line 1. Opening a file from Finder or `galley` adds it on top of your existing Workspaces instead of replacing them, switching files inside a folder remembers each file's place, and clicking an unreadable file leaves the sidebar highlight on the open document.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SessionPersistenceAndPlaceTests|SessionTests|DomainModelsTests|WorkspaceTests|ChromeTests|OraclesTests/testOracle5"`. Confirm relaunch restores line 122 and line 180 of `docs/v1.1/SPEC.md` within `1.0 pt` with zero blank pages, and typing after relaunch lands at the restored caret even after 10 lines are prepended externally. Confirm `session.json` contains no raw document text and round-trips with v1.1 JSON. Confirm re-opening the active file keeps Undo intact, failing to open a sidebar item keeps the prior highlight, and `--workspace-live-probe` without `--session-file` exits non-zero.
- [ ] **Live.** Launch Release `Galley.app` with `--session-file /tmp/galley-pr10.json` on two folders, scroll `docs/v1.1/SPEC.md` to line 180, place the caret on line 185, open a third file, terminate with `kill -9`, prepend 10 lines to the file from a shell, then launch Galley again with a fourth path and the same `--session-file`. Pass predicate. All four Workspaces are present, line 180 (now line 190) stands at the top within 1 pt, and typing immediately inserts at the restored caret on line 195.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConfigSessionPerfTests|WorkspacePerfTests"`. Compare against trunk baselines (`2441655`). `ConfigSessionPerfTests` cold load p99 is 0.191 ms (fail above 1.0 ms), `WorkspacePerfTests` warm switch p99 is 4.551 ms (fail above 8.33 ms), rehydration max is 27.350 ms (fail above 50.0 ms), and async session writes add `0 ms` of synchronous disk work on the main thread.
- [ ] **Operator review gate.** Operator tests quit-and-relaunch, opening a file while closed, and switching files back and forth in Release `Galley.app` before merge.

---

## PR-11. Missing Workspaces, missing file states (#45), and named **Workspace** menu

This pull request adds missing-Workspace and missing-file views, changes `Cmd+W` fallback and launch error handling, and replaces generic Workspace menu items with real names, and requires operator review before merge.

### Depends on

- [ ] `PR-10` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Chrome/MissingWorkspaceView.swift` (create)
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceModels.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/Workspace/MissingWorkspaceTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`

### Change

- [ ] Make missing a first-class Workspace and file state (#45):
	- Create `MissingWorkspaceView` showing `"<name>" can't be found`, the full path, a plain-language reason, and **Try Again** plus **Close Workspace** (for missing folder or missing standalone file), or **Try Again** only (when the folder exists and only its open file is missing, keeping the sidebar tree visible instead of silently switching to another file).
	- Stop dropping missing Workspaces during `WorkspaceCoordinator.restoreSession` (`resolveExistingWorkspaceKind`). Keep them in the session list until the user closes them, retry loading whenever the user selects one or clicks **Try Again**, and allow `Cmd+Shift+]` and `Cmd+Shift+[` to step through missing Workspaces normally.
	- Track most-recently-used Workspace order so `Cmd+W` switches to the last-used readable Workspace, else displays the first missing Workspace's page, else shows the empty editor. Never leave a blank window.
	- In `AppMain.swift:450-469`, when launched with an unreadable path, open a normal window showing the message instead of calling `exit(1)` silently.
- [ ] Populate the **Workspace** menu with real names, dirty marks, and active checkmarks:
	- Update `MainMenuBuilder.swift:234-245` and `GalleyInputCoordinator.swift` (using `NSMenuDelegate.menuNeedsUpdate(_:)` or coordinator menu refresh) so each open Workspace shows its real folder or file name, an unsaved-edits indicator when dirty, a `.on` checkmark on the active Workspace, and `Cmd+1` through `Cmd+9` shortcuts on slots 1 through 9. Preserve 100% menu and Command Palette command parity.
- [ ] Update `WorkspaceTests.testSessionStorePersistenceFilteringLazyRestoreAndUntouchedScrollPreservation` (`WorkspaceTests.swift:690-697`), which previously asserted that missing Workspaces are dropped on restore.

### Result you see

- [ ] Opening the **Workspace** menu shows real folder and file names with dirty marks and a checkmark on the active one. Deleting a folder or standalone file before start or while Galley runs never leaves a blank window or silently drops your Workspace. You see a clear recovery view with **Try Again** and **Close Workspace**, can cycle through every Workspace, and `Cmd+W` lands cleanly on the last readable Workspace or the empty editor.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "MissingWorkspaceTests|WorkspaceTests|ChromeTests|InputTests|PanelsTests|OraclesTests/testOracle6"`. Confirm deleting a background Workspace's folder while Galley runs and pressing `Cmd+W` (#45 exact repro) never shows a blank window. Confirm that with one missing Workspace among three, every Workspace is reachable via `Cmd+Shift+]` and `Cmd+Shift+[` and `Cmd+1..3` and closable. Confirm a missing file inside an existing folder keeps the sidebar tree and shows only **Try Again**, an unreadable launch path opens a window with a message, and **Workspace** menu items display names, dirty marks, and active checkmark while keeping 100% command parity.
- [ ] **Live.** Launch Release `Galley.app` with three temp Workspaces (one folder, two standalone files), edit one, inspect the **Workspace** menu, delete the second standalone file from disk while Galley is running, cycle across all three with `Cmd+Shift+]`, press `Cmd+W` on the active Workspace, restore the deleted file, and click **Try Again**. Pass predicate. Menu displays exact names and marks, missing view shows full path and buttons, window is never blank, and **Try Again** reloads the restored file immediately.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "WorkspacePerfTests|InputPerfTests"`. Compare against trunk baselines (`2441655`). Warm switch p99 is 4.551 ms (fail above 8.33 ms), key dispatch and validate p99 is 0.002 ms (fail above 0.25 ms), footprint drift stays at or below 15.0 MiB, and FD delta stays at or below 0.
- [ ] **Operator review gate.** Operator inspects the missing-Workspace view, missing-file view, and named **Workspace** menu in Light and Dark appearances in Release `Galley.app` before merge.

---

## PR-12. Crash recovery (`RecoveryStore`), two-crash safe start, and stuck save (#48)

This pull request adds crash recovery banners, two-crash safe start, **Save a Copy...**, and **Quit Anyway** on stuck saves, and requires operator review before merge.

### Depends on

- [ ] `PR-11` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Session/RecoveryStore.swift` (create)
- [ ] `Sources/GalleyApp/Banner/RecoveryBannerView.swift` (create)
- [ ] `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`
- [ ] `Sources/GalleyApp/Workspace/SavePrompts.swift`
- [ ] `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Session/RecoveryStoreTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Workspace/CrashRecoveryAndStuckSaveTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Workspace/SlowSaveTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/AppQuitTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerTests.swift`

### Change

- [ ] Build pure `RecoveryStore` in `GalleyCore` (zero AppKit links):
	- Store one user-only (`0o600`) file per unsaved document in `~/Library/Application Support/Galley/Recovery/` (overridable via `--recovery-dir` flag for tests, probes, and smoke runs so they never touch the real folder).
	- Record buffer text, original path (or `nil` for an untitled note), base SHA-256, `TextEncoding`, `LineEndingProfile`, Workspace root and ID, and writer `pid_t`, written atomically off the main thread via temp file plus rename.
	- Ignore recovery files owned by a still-running peer process (`kill(pid, 0)`) so two concurrent instances of Galley never interfere.
	- Track non-clean exits occurring within 30 seconds of launch so two consecutive crashes within 30 seconds trigger safe empty start on the third launch without deleting session or recovery files.
- [ ] Wire recovery lifecycle and banners in `GalleyApp`:
	- Schedule background recovery writes 2 seconds after the last edit, at least every 10 seconds during continuous typing, and on `NSApplication.didResignActiveNotification`.
	- Delete a document's recovery file on successful save, **Don't Save**, **Reload from Disk**, and Undo returning to the saved text (re-write it on Undo of a reload). Leave the folder empty on normal quit (except after **Quit Anyway**).
	- Load all recovery entries eagerly at startup, even for unvisited Workspaces, so `Cmd+Q` always asks about them. Re-add a missing Workspace to the list if needed, and open untitled notes as untitled notes.
	- Show `RecoveryBannerView` ("Galley closed unexpectedly. This text was not saved." with **Keep** and **Discard**, where **Discard** reverts to disk or empties the note as one undo step). If disk changed since base SHA-256, show the normal conflict bar instead.
	- On two-crash safe start, open an empty editor with the bar "Galley did not start properly. Your documents and unsaved text are kept." and **Open Them Again**.
- [ ] Unblock stuck saves (#48):
	- Update `SavePrompts.showSlowSaveSheet` (appearing after 1 second) to offer **Stop Waiting**, **Save a Copy...**, and when quitting **Quit Anyway** (keeping recovery files intact and terminating cleanly).
	- In `FileLifecycleCoordinator.swift`, stop queuing `Save As` or **Save a Copy...** behind `document.lastSave` when the destination `CanonicalFilePath` differs from the stuck path.
	- Ensure **Save a Copy...** writes the buffer atomically to the chosen destination without rebinding the stuck document's path.

### Result you see

- [ ] After `kill -9` or a power cut, restarting Galley restores unsaved edits in both saved files and untitled notes without ever touching the user's file on disk, showing **Keep** and **Discard**. After two crashes within 30 seconds of launch, the third start opens a safe empty editor with **Open Them Again**. When a save hangs on a slow disk, you can save a copy elsewhere immediately, use **Save As** to another folder without waiting, or choose **Quit Anyway** and recover the text on next launch.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "RecoveryStoreTests|CrashRecoveryAndStuckSaveTests|SlowSaveTests|AppQuitTests|BannerTests"`. Confirm `GalleyCore` remains AppKit-free and `0o600` permissions, atomic write, and live-PID isolation work. Confirm recovery writes on 2 s idle, 10 s sustained typing, and backgrounding, and removes on save, Don't Save, Reload, and clean Undo. Confirm **Discard** is one undo step, unvisited recovered Workspaces trigger quit prompts, two crash markers within 30 s trigger the safe empty editor without deleting files, and simulated stuck saves allow **Save a Copy...**, non-blocking `Save As` to another path, and **Quit Anyway** with recovery on relaunch.
- [ ] **Live.** Run an end-to-end shell script against Release `Galley.app` using `--session-file` and `--recovery-dir` in `/tmp`. Type into a saved file and a new untitled note, wait 5 seconds, terminate with `kill -9`, and relaunch. Also simulate two rapid crashes within 30 seconds and verify the third launch shows the empty editor and **Open Them Again**. Pass predicate. Both unsaved texts reopen with the recovery banner, the saved file on disk keeps its original bytes, and the third crash launch opens safely without looping.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests|WorkspacePerfTests"` with recovery enabled on a 50k-line document. Compare against trunk baselines (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms), 200 cycles of New, Save As, and Close keep FD delta at `0` and footprint drift at or below 15.0 MiB, and recovery disk writes add `0 ms` of synchronous work on the main thread.
- [ ] **Operator review gate.** Operator inspects the recovery banner, two-crash safe-start banner, and slow-save sheet (**Save a Copy...** and **Quit Anyway**) in Release `Galley.app` before merge.

---

## PR-13. Save through symbolic links (#41), external link confirmation, and targeted watcher

This pull request changes symlink saving, title display, first-save confirmation for links leaving a folder, and external symlink watching, and requires operator review before merge.

### Depends on

- [ ] `PR-03` merged to `main` (branch from `main` after `PR-03R`, and serialize `MainWindowController.swift` and `GalleyEditorController.swift` edits with active editor PRs).

### Files

- [ ] `Sources/GalleyCore/Codec/AtomicFileWriter.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/SaveFailure.swift`
- [ ] `Sources/GalleyApp/Workspace/SavePrompts.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Chrome/ChromeModels.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyCoreTests/Codec/CodecTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SaveTargetTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SymlinkSaveTests.swift` (create)

### Change

- [ ] Resolve symbolic links before file coordination and atomic writes (#41):
	- Add `AtomicFileWriter.followingLinks(_ destinationURL: URL) throws -> URL` in `AtomicFileWriter.swift`. Follow chained symlinks to the final target path, allow creating a missing target file where the final link points, and throw a dedicated error on symlink loops (`ELOOP`) or missing target parent directories without changing anything on disk.
	- Call `AtomicFileWriter.followingLinks(_:)` before `NSFileCoordinator.coordinate(writingItemAt:...)` in `CoordinatedDocumentIO.saveSync` (`CoordinatedDocumentIO.swift:307`) and replace `FileLifecycleCoordinator.resolvingLink(at:)` (`FileLifecycleCoordinator.swift:409`) so both `Cmd+S` and `Save As` use the same path.
	- Map symlink-loop and missing-parent errors to plain messages in `SaveFailure.swift`.
- [ ] Warn and watch when a symlink inside an open folder points outside that folder:
	- Detect when an open document inside a folder Workspace resolves outside `workspaceRootURL`.
	- Update `BreadcrumbModel.make` (`ChromeModels.swift:364`) and `MainWindowController.swift` so the window title shows the real resolved path.
	- On the first save of such a document, prompt once per document with `"This is a link to <path>. Save there?"` before writing.
	- Attach one extra targeted file watcher for the external target file (watching only that document without walking its parent directory) and tear it down cleanly on close or file change.

### Result you see

- [ ] Saving a file opened through a symlink (or chain of symlinks) writes to the real target file and keeps every link a symlink, giving a one-line diff on the real file. Opening a symlink inside a folder that leads outside shows the real path in the title, asks once before the first save, and detects external changes to that real file.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SymlinkSaveTests|SaveTargetTests|CodecTests|FileSystemTests"`. Confirm single and chained symlinks stay symlinks while target updates, and a dangling link whose parent directory exists creates the target file. Confirm a symlink loop or missing parent directory fails with a clear message and leaves links untouched. Confirm an in-folder link escaping the folder shows the real path, asks once on first save (and does not ask on second save), and receives external change events without walking the target's parent directory. Confirm `CodecTests.testAPathThatCouldNotBeReadIsNotFree` stays green.
- [ ] **Live.** In a temp Git repo, create `real.md`, symlink `link.md` to `real.md`, and symlink `outside.md` to a file outside the repo. Open both in Release `Galley.app`, change one word in `link.md` and press `Cmd+S`, then edit `outside.md` and press `Cmd+S`. Pass predicate. `test -L link.md` succeeds, `git diff real.md` shows exactly one changed line, `outside.md` displays its real path and prompts once before saving, and externally modifying the outside target triggers reload or conflict banner.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "CodecPerfTests|FileSystemPerfTests"` plus TSan and ASan on `FileSystemTests|SaveTargetTests|SymlinkSaveTests`. Compare against trunk baselines (`2441655`). `CodecPerfTests` p99 is 3.921 ms (fail above 45.0 ms), `FileSystemPerfTests` external detection p99 is 24.231 ms (fail above 40.0 ms), TSan reports zero races, ASan reports zero errors, and FD delta stays at or below 0 after opening and closing 50 symlinked documents.
- [ ] **Operator review gate.** Operator inspects the external-symlink title path and first-save confirmation prompt in Release `Galley.app` before merge.

---

## PR-14. Mixed line endings via `LineEndingBase` and `BufferDiff` (#43)

No operator review gate is required because this pull request preserves exact byte-level line endings on save without changing UI interactions.

### Depends on

- [ ] `PR-09` and `PR-13` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Codec/LineEndingBase.swift` (create)
- [ ] `Sources/GalleyCore/Codec/FileCodec.swift`
- [ ] `Sources/GalleyApp/FileSystem/FileSystemTypes.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Tests/GalleyCoreTests/Codec/LineEndingBaseTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Codec/CodecTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/ReloadUndoAndPlaceTests.swift` (created in `PR-09`)

### Change

- [ ] Add pure `LineEndingBase` in `GalleyCore/Codec/`:
	- Store the last read or saved text alongside `LineEndingProfile` (zero extra allocation or diff work when the file uses a single uniform ending).
	- At save time, run `BufferDiff` between base text and current text on the file queue. Untouched lines keep their original ending, changed lines keep the ending of the line they replaced, and inserted lines inherit the ending of the line above (or the line below when inserted at line 1). If a diff hunk exceeds 4,096 changed lines, fall back to positional matching inside that block.
- [ ] Wire `LineEndingBase` through `FileCodec`, `CoordinatedDocumentIO`, and `GalleyEditorController`:
	- Pass `LineEndingBase?` into `FileCodec.encode(_:metadata:lineEndingBase:)` on the IO queue.
	- Carry `LineEndingBase` on `DocumentSnapshot` and `EditorDocumentState`, updating it on load, save, reload, and reload Undo and Redo so the base for line endings always belongs to the text on screen (SPEC section 1.7).

### Result you see

- [ ] Inserting, deleting, or editing lines anywhere in a file with mixed LF and CRLF endings leaves every untouched line byte-identical on disk, producing a minimal one-line `git diff` while keeping Undo intact.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "LineEndingBaseTests|CodecTests|FileSystemTests|ReloadUndoAndPlaceTests"`. Confirm inserting a line at top, middle, and bottom of a mixed-EOL file preserves every untouched line's ending, and deleting a line does not shift later endings. Confirm editing one word produces a one-line diff, diffs above 4,096 lines fall back cleanly, uniform-EOL files skip `BufferDiff` entirely, and Undo across a reload restores the matching `LineEndingBase`.
- [ ] **Live.** In a temp Git repo containing `.build/test-corpus/markdown/hostile_mixed_eol.md`, open the file in Release `Galley.app`, insert one line near the top, edit one word near the middle, save with `Cmd+S`, undo both edits, and save again. Pass predicate. First save shows only the two touched lines in `git diff --raw` and `git diff -U0`, and second save returns `git diff --exit-code` exit `0` with identical SHA-256.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "CodecPerfTests"`. Compare against trunk baseline (`2441655`). `CodecRoundTrip.hostile_50k` median is 3.573 ms and p99 is 3.921 ms (fail median above 25.0 ms or p99 above 45.0 ms). Also benchmark saving a 50k-line uniform-EOL file (fail if any measurable diff overhead appears) and a 50k-line mixed-EOL file with 10 edited lines (verify under 25 ms on the file queue).

---

## PR-15. Creation dates, ACLs, live permissions, `F_FULLFSYNC`, read-only refusal, and in-place writes

No operator review gate is required because this pull request hardens atomic and in-place save durability and metadata preservation without adding new interactive flows.

### Depends on

- [ ] `PR-12` and `PR-14` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Codec/AtomicFileWriter.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Workspace/SaveFailure.swift`
- [ ] `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`
- [ ] `Tests/GalleyCoreTests/Codec/SaveDurabilityTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Codec/CodecTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/SaveTargetTests.swift`

### Change

- [ ] Preserve live permissions, creation date, and ACLs, and refuse read-only files cleanly:
	- Stop passing stale open-time `metadata.posixPermissions` from `CoordinatedDocumentIO.saveSync` into `AtomicFileWriter.write`, and read live permissions from `existingStat` at save time instead.
	- Refuse to save a read-only file (`access(targetPath, W_OK) != 0` or non-writable mode) with a clear read-only error message in `SaveFailure.swift`.
	- Preserve file creation date (`ATTR_CMN_CRTIME` via `getattrlist` and `setattrlist`) and POSIX ACLs (`acl_get_file` and `acl_set_fd_np` or `copyfile(COPYFILE_ACL)`).
- [ ] Flush to disk after rename with `F_FULLFSYNC`:
	- Call `Darwin.fcntl(fd, F_FULLFSYNC)` after `rename()` (and before reporting save completion) on the file queue, with a testable hook verifying call ordering after rename and before save completion.
	- Ignore unsupported-filesystem errors (`ENOTSUP`, `EINVAL`, `EPERM`) from creation dates, ACLs, and `F_FULLFSYNC` so saves on USB drives and network shares never fail after text is written.
- [ ] Write in place for hard links and read-only parent directories after durable recovery write:
	- When `existingStat.st_nlink > 1` (hard link) or the parent directory is not writable (`access(dirPath, W_OK) != 0`), require `RecoveryStore` to flush the buffer text durably first, then write in place (`O_WRONLY | O_TRUNC`) plus `F_FULLFSYNC`.
	- If an in-place write fails partway through, keep the text in `RecoveryStore` and report clearly in `SaveFailure.swift` that the text is preserved in recovery.

### Result you see

- [ ] Saving preserves creation dates, ACLs, live permissions changed externally after open, and hard links without splitting them. Saving in a read-only folder writes in place safely with crash recovery backing it, saving a read-only file is refused cleanly, saving on an FAT or ExFAT disk image succeeds without metadata errors, and `F_FULLFSYNC` runs after rename before Galley reports the save done.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SaveDurabilityTests|CodecTests|FileSystemTests|SaveTargetTests"`. Confirm creation date (`birthtime`), ACL entries, and externally chmod'd permissions survive `Cmd+S`, and read-only files fail with a read-only message and stay intact. Confirm the `F_FULLFSYNC` hook fires strictly after `rename()` and before save completion. Confirm hard-linked files keep the same inode across both paths, and a read-only parent directory writes in place after verifying the recovery file exists. Confirm a simulated in-place write failure leaves full text in `RecoveryStore` and surfaces a recovery notice, and a failed normal save leaves the original file whole with zero temp files left behind.
- [ ] **Live.** Create a small FAT32 or ExFAT disk image with `hdiutil create -size 8m -fs ExFAT -volname GalleyNoACL /tmp/galley-exfat.dmg`, mount it, open and save a file on it in Release `Galley.app`, and also open and save a hard-linked file and an ACL-tagged file on APFS (`chmod +a "everyone deny delete"`). Pass predicate. ExFAT save succeeds with zero warnings, APFS ACL and creation date survive, and both hard-link paths show the new text with identical inode number.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "CodecPerfTests|FileSystemPerfTests"`. Compare against trunk baselines (`2441655`). `CodecRoundTrip.hostile_50k` median is 3.573 ms and p99 is 3.921 ms (SPEC section 1.8 measured `F_FULLFSYNC` median 3.7 ms for 200 KB). Fail if median exceeds 25.0 ms, p99 exceeds 45.0 ms, or `mainThreadIOBlockCount` is non-zero.

---

## PR-16. Moved, renamed, and deleted file tracking with 500 ms backup-rename guard

This pull request adds moved-file following and the deleted-file banner, and requires operator review before merge.

### Depends on

- [ ] `PR-11` and `PR-13` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/Banner/FileDeletedBannerView.swift` (create)
- [ ] `Sources/GalleyApp/Banner/GalleyEditorScrollView.swift`
- [ ] `Sources/GalleyApp/FileSystem/WorktreeFSEventsWatcher.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator+SaveAs.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/MovedAndDeletedFileTests.swift` (create)
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/BannerTests.swift`

### Change

- [ ] Track open files with minimal URL bookmarks and handle `.documentMissing`:
	- Create and store a minimal URL bookmark (`URL.bookmarkData(options: .minimalBookmark)`) for `currentFileURL` on every load and after every save.
	- Replace the no-op `.documentMissing(url:)` handler in `GalleyEditorController.swift:582` with a 500 ms settle wait. If a file exists at the original path after 500 ms (such as an editor saving via backup rename `a.md` to `a.md~` and creating a new `a.md`), evaluate the file at the original path and never follow the backup.
- [ ] Follow moves and renames silently inside scope:
	- If the original path is still absent after 500 ms, resolve the bookmark. When the resolved target exists, is not in the Trash (`FileManager.default.getRelationship`), and is either inside the open folder Workspace or anywhere for a standalone file, rebind the document exactly like Save As (updating `activeFileURL`, sidebar highlight, window title, watcher, and session) while keeping unsaved edits, Undo history, and caret intact.
- [ ] Show the deleted banner and guard unsaved text when a file is deleted, trashed, or moved out of the folder:
	- Create `FileDeletedBannerView` saying `"<name>" was moved or deleted` with **Save Again** and **Close**.
	- Mark the document dirty (`isDirty == true`) while deleted so `Cmd+W` and `Cmd+Q` ask instead of dropping the last copy of the text. Keep `Cmd+S` recreating the file at its path.
	- If the file reappears at its original path later (such as switching Git branches back), dismiss the banner and mark clean if the disk SHA-256 matches the buffer. Otherwise apply normal changed-file auto-reload or conflict rules.

### Result you see

- [ ] Renaming a file in Finder or moving it inside the open folder updates Galley seamlessly without losing edits, Undo, or caret. Backup-rename saves (`a.md` to `a.md~` plus new `a.md`) leave Galley on `a.md`. Deleting a file or switching to a branch without it shows the deleted banner and treats the buffer as unsaved until you save again, close it, or switch back.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "MovedAndDeletedFileTests|FileSystemTests|WorkspaceTests|BannerTests"`. Confirm a rename inside a folder follows with edits, Undo, and caret intact, and a standalone rename anywhere follows. Confirm moving to Trash or outside the open folder shows the deleted banner and sets `isDirty == true` so `Cmd+W` and `Cmd+Q` prompt. Confirm the backup-rename pattern (`a.md` to `a.md~`, new `a.md` within 500 ms) keeps Galley on `a.md`, and recreating the file with identical or changed bytes dismisses the banner or applies changed-file rules.
- [ ] **Live.** Launch Release `Galley.app` on a file inside a temp Git repo. From a shell, test four sequences in order. Run a backup-rename save (`mv a.md a.md~ && cp a.md~ a.md`), run `mv a.md b.md`, check out a branch without `b.md` and press `Cmd+W` (confirm unsaved prompt appears, click Cancel), then check out the original branch. Pass predicate. Backup save stays on `a.md`, rename updates title and sidebar to `b.md` with Undo preserved, missing branch shows `"b.md" was moved or deleted`, and switching back clears the banner automatically.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "FileSystemPerfTests"` plus TSan and ASan on `FileSystemTests|MovedAndDeletedFileTests`. Compare against trunk baselines (`2441655`). External detection p99 is 24.231 ms (fail above 40.0 ms), 400-file checkout main-thread stall max is 0.514 ms (fail above 5.0 ms), TSan reports zero races, and ASan reports zero errors.
- [ ] **Operator review gate.** Operator inspects the moved-or-deleted banner (**Save Again** and **Close**) and tests a live rename and branch switch in Release `Galley.app` before merge.

---

## PR-17. Typing undo step boundaries and Undo or Redo caret reveal

This pull request changes how `Cmd+Z` groups typed text and moves the caret and viewport on Undo and Redo, and requires operator review before merge.

### Depends on

- [ ] `PR-09` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Editing/TypingUndoCoalescer.swift` (create)
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Tests/GalleyCoreTests/Editing/TypingUndoCoalescerTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/TypingUndoEditorTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Add pure `TypingUndoCoalescer` in `GalleyCore/Editing/` with injectable timestamps:
	- Break typing undo coalescing on a pause of 1 second or longer since the last typing edit, after a line break, between inserting and deleting, when a letter follows `.`, `!`, or `?` and a space, and on any caret move outside the edit, paste, command, or save.
	- Keep an active IME composition (`hasMarkedText()`) as one undo step, keep every formatting or editing command as one step, and keep opening another file starting with an empty undo history.
- [ ] Wire coalescing breaks and post-Undo caret reveal in `GalleyEditorController.swift` and `GalleyTextView.swift`:
	- Call `textView.breakUndoCoalescing()` at each boundary reported by `TypingUndoCoalescer`.
	- In `handleUndoPerformed()` and `handleRedoPerformed()`, ensure the caret lands at the undone or redone change and scrolls the change onto screen if it is outside the viewport.

### Result you see

- [ ] Typing two sentences separated by a pause or period-space undoes one logical step at a time instead of wiping an entire session on one `Cmd+Z`. After scrolling away and pressing `Cmd+Z` or `Cmd+Shift+Z`, the caret jumps to the change and brings it onto the screen.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "TypingUndoCoalescerTests|TypingUndoEditorTests|EditorTests|InputTests"`. Confirm every rule (1 s pause, line break, insert-to-delete and delete-to-insert switch, letter after `.`/`!`/`?` plus space, caret move, paste, command, save), confirm dead-key and CJK IME compositions stay one step, and confirm Undo and Redo scroll an off-screen change back into view with the caret on the change.
- [ ] **Live.** Launch Release `Galley.app` on a multi-screen document. Type `"First sentence. Second sentence"`, pause 1.2 seconds, type `" third"`, delete two characters, scroll down two screens, and press `Cmd+Z` repeatedly then `Cmd+Shift+Z`. Pass predicate. Each step undoes in the exact expected chunks, viewport jumps back to show the change on screen, and Redo restores each chunk cleanly.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditorPerfTests"`. Compare against trunk baseline (`2441655`). `hostile_50k` typing p99 is 4.136 ms (fail above 16.0 ms).
- [ ] **Operator review gate.** Operator tests typing, pausing, punctuation, deleting, and undoing in Release `Galley.app` before merge.

---

## PR-18. Whole-item Tab and Shift+Tab list shifting (#44)

This pull request changes Tab and Shift+Tab list behavior (including doing nothing on a first item and moving full subtrees), and requires operator review before merge.

### Depends on

- [ ] `PR-01` merged to `main` (independent of `PR-02` through `PR-17`, and can branch from `main` right after `PR-01`).

### Files

- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Lists.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownListItem.swift`
- [ ] `Tests/GalleyCoreTests/Editing/ListShiftEditingTests.swift`
- [ ] `Tests/GalleyCoreTests/Editing/ListStructureOracleTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`

### Change

- [ ] Create one canonical item-extent function on `MarkdownEditAssistant` (SPEC section 2.1) and delete the ad-hoc line list in `shiftListItems`:
	- Define an item as its marker line plus its wrapped lines, later paragraphs, code blocks, tables, quotes, and child items.
- [ ] Rewrite `shiftListItems(_:selection:)` and `MarkdownListItem.swift` to satisfy all eight rules in SPEC section 1.9:
	- **Rule 1.** A caret on a marker line moves that whole item, while a caret in a later paragraph or code inside an item returns `.notAList` (normal Tab). A selection moves every item whose marker line it touches, excluding a line where selection ends at column 0.
	- **Rule 2.** `Tab` makes the item the last child of the previous same-level sibling, or returns `.atLimit` (no change) when no such sibling exists above. Selected siblings stay siblings, and if the first selected item cannot move, none moves.
	- **Rule 3.** `Shift+Tab` aligns the item with its parent and adopts siblings that followed it inside the old parent after its existing children. Top-level selected items stay while deeper ones outdent one level.
	- **Rule 4.** Move every line of the item by the same column count using the list's spaces or tabs. Leave blank lines, unindented wrapped lines (`lazy`), and code line content (including tabs inside code) untouched.
	- **Rule 5.** Give a moved item the next number of the target list (or `1` if starting a list), close the gap in the source list, preserve children's numbers, and keep `1. 1. 1.` lists numbered `1. 1. 1.`.
	- **Rule 6.** When a number widens (such as `9.` to `10.`), shift lines inside that item right by the width delta. Shift adopted lines right just far enough to stay inside their new parent.
	- **Rule 7.** Count columns after quote `>` markers.
	- **Rule 8.** A selection spanning list items and prose moves only the list items in one undo step restoring text and selection.
- [ ] Update the existing first-item Tab tests flagged in SPEC section 1.9:
	- Update `ListShiftEditingTests.swift:62,101,128,132,141` and `MarkdownEditingEditorTests.swift:289-296,523-581`.
- [ ] Add `ListStructureOracleTests.swift` encoding all 10 cases from the SPEC section 1.9 table plus a seeded generator running Tab and Shift+Tab on 3,000 random nested lists, verified by a second Markdown reader (Foundation's CommonMark parser `AttributedString(markdown:)`, plus optional local `cmark` CLI cross-check) confirming every unmoved item keeps its parent.

### Result you see

- [ ] Pressing Tab or Shift+Tab on a list item moves the entire item along with its child items, continuation paragraphs, quotes, tables, and code blocks as one undoable step, keeps numbering and indentation valid, and does nothing on a first item instead of detaching its children.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "ListShiftEditingTests|ListStructureOracleTests|MarkdownEditingEditorTests|InvariantEditingTests"`. Confirm all 10 table cases in SPEC section 1.9 pass verbatim, all 3,000 random lists preserve parent-child relationships under the second Markdown reader with `0` mismatches (compared to 1,553 failures on v1.1.0), and lines outside moved items stay byte-identical except renumbering and rule 6.
- [ ] **Live.** Launch Release `Galley.app` on a test Markdown document containing nested numbered lists (`8.`, `9.`, `10.`), mixed bullet and numbered children, multi-paragraph items, quoted lists, and code blocks inside items. Press `Tab`, `Shift+Tab`, and `Cmd+Z` across each case. Pass predicate. Subtrees move intact, Tab on a first item makes zero edits, and one `Cmd+Z` restores text and selection exactly.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditingPerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` Tab p99 is 0.012 ms (fail at or above 0.5 ms), Enter p99 is 0.005 ms (fail at or above 0.5 ms), and 50k-item list Shift+Tab p99 is 0.020 ms. Verify Tab on a 50k-item list does not regress above trunk p99 95.163 ms.
- [ ] **Operator review gate.** Operator tests nested Tab, Shift+Tab, and Undo on real Markdown lists in Release `Galley.app` before merge.

---

## PR-19. Shared container continuation, Return (#49), multi-line Tab in code, and Ctrl+Return

This pull request changes Return behavior in lists, inline styles, and code blocks, changes multi-line Tab in code and prose, and fixes Ctrl+Return, and requires operator review before merge.

### Depends on

- [ ] `PR-17` and `PR-18` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Containers.swift` (create)
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Newline.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Lists.swift`
- [ ] `Sources/GalleyCore/Editing/MarkdownEditPlan.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`
- [ ] `Tests/GalleyCoreTests/Editing/NewlineEditingTests.swift`
- [ ] `Tests/GalleyCoreTests/Editing/ListShiftEditingTests.swift`
- [ ] `Tests/GalleyCoreTests/Editing/ListStructureOracleTests.swift` (created in `PR-18`)
- [ ] `Tests/GalleyCoreTests/Editing/LiteralBlockEditingTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`

### Change

- [ ] Add one canonical container-continuation function in `MarkdownEditAssistant` (SPEC sections 1.9 and 2.1):
	- Compute the prefix that keeps a new line inside its active list item, quote, or code block, shared by Return, Tab, and Paste (`PR-20`).
- [ ] Update Return in `MarkdownEditAssistant+Newline.swift`:
	- At the end of a list item that has children, insert a new first child (reusing `PR-18`'s item-extent logic) instead of stranding children under a new sibling, and renumber following ordered items up to the first gap.
	- On an empty item without children, top-level ends the list with a blank line, and nested moves out one level (matching `Shift+Tab`). A nested empty item with siblings below deletes the empty line and places the caret at the end of the line above so siblings are not adopted as children.
	- Right before closing inline markers (#49), place the line break after the closing markers (`- **one|` becomes `- **one**` then `- |` without active style) for bold, italic, strikethrough, and inline code.
	- Inside fenced code, indented code, or frontmatter, start the new line with the spaces and tabs of the current line so code inside a list item stays inside the item instead of closing the block.
- [ ] Handle multi-line selections on Tab and Shift+Tab:
	- For multi-line selections inside fenced code, indented code, or frontmatter, indent or outdent every selected line using `\t` if the block uses tabs, else the smallest positive indent in the block, else 4 spaces. Never outdent left of the opening fence.
	- For multi-line selections in prose, table rows, or code mixed with other text, return `.atLimit` (no-op) so pressing Tab never deletes selected lines. Keep single-line selection and caret Tab in code typing a literal `\t`.
- [ ] Fix `Ctrl+Return` (SPEC section 1.8):
	- Override `insertLineBreak(_ sender: Any?)` in `GalleyTextView+MarkdownEditing.swift` to commit marked text and insert a normal `\n` (`super.insertNewline(sender)`) instead of AppKit's default U+2028 invisible separator.
- [ ] Update affected tests (`NewlineEditingTests.swift:70,71,72,97,108-123,203,205` and `ListShiftEditingTests.swift:175`) and expand `ListStructureOracleTests.swift` so the 3,000-list second-reader suite also exercises Return on random items.

### Result you see

- [ ] Pressing Return at the end of a parent item creates a first child, on a nested empty item outdents cleanly, before closing `**`/`*`/`~~`/`` ` `` finishes the style cleanly on the old line, and inside code keeps indentation (keeping fenced code inside list items intact). Selecting multiple lines of code and pressing Tab or Shift+Tab indents or outdents them without deleting text, selecting multiple lines of prose and pressing Tab does nothing, and `Ctrl+Return` inserts a normal newline with zero U+2028 bytes.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "NewlineEditingTests|ListShiftEditingTests|ListStructureOracleTests|LiteralBlockEditingTests|MarkdownEditingEditorTests|InputTests"`. Confirm all 3,000 random lists pass Return under the second Markdown reader, and typing three lines inside a fenced code block of a numbered step leaves the following step a valid numbered list item. Confirm `- **one|` plus Return produces `- **one**\n- |` across all four inline styles. Confirm multi-line Tab indents code and frontmatter, respects the opening fence floor on Shift+Tab, and is a no-op on prose and tables while single-caret Tab in code inserts `\t`. Confirm IME composition stays safe and `Ctrl+Return` writes `\n` with zero U+2028.
- [ ] **Live.** Launch Release `Galley.app` on a temp Markdown file. Test `- **one**` Return before closing `**`, Return on a parent with children, Return on a nested empty item with and without following siblings, typing three lines into a code block inside step `1.` before step `2.`, selecting 4 lines of code and pressing `Tab` then `Shift+Tab`, selecting 3 lines of prose and pressing `Tab`, pressing `Ctrl+Return`, and saving (`Cmd+S`). Pass predicate. Inspect saved file with `python3 -c 'assert "\u2028" not in open(path).read()'`, prose selection stays intact on Tab, and step `2.` remains a rendered list item.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditingPerfTests"`. Compare against trunk baselines (`2441655`). `hostile_50k` Enter p99 is 0.005 ms (fail at or above 0.5 ms), Tab p99 is 0.012 ms (fail at or above 0.5 ms), and 50k-item list Enter p99 is 0.004 ms (fail at or above 0.5 ms).
- [ ] **Operator review gate.** Operator tests Return, multi-line code Tab, and Ctrl+Return interactively in Release `Galley.app` before merge.

---

## PR-20. Container-preserving Paste and drop, and **Paste as Is** (`CommandId.pasteAsIs`)

This pull request changes paste and drag-drop insertion and adds the **Paste as Is** command with full menu and Command Palette parity, and requires operator review before merge.

### Depends on

- [ ] `PR-19` merged to `main`.

### Files

- [ ] `Sources/GalleyCore/Editing/MarkdownEditAssistant+Paste.swift` (create)
- [ ] `Sources/GalleyCore/Domain/CommandId.swift`
- [ ] `Sources/GalleyCore/Commands/CommandRegistry.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+MarkdownEditing.swift`
- [ ] `Sources/GalleyApp/Input/MainMenuBuilder.swift`
- [ ] `Sources/GalleyApp/Input/GalleyInputCoordinator.swift`
- [ ] `Sources/GalleyApp/Panels/CommandPaletteValidationEngine.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Editing/PasteEditingTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Editing/ListStructureOracleTests.swift` (created in `PR-18`)
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Commands/CommandsTests.swift`
- [ ] `Tests/GalleyCoreTests/Session/ConfigSessionPerfTests.swift`
- [ ] `Tests/GalleyAppTests/Input/InputTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/MarkdownEditingEditorTests.swift`

### Change

- [ ] Build pure `MarkdownEditAssistant.paste(_:selection:asIs:)` in `GalleyCore/Editing/` using `PR-19`'s shared container-continuation helper:
	- Normalize `\r\n` and bare `\r` endings in pasted text to `\n` (save writes the file's endings).
	- When `asIs == false` and the caret stands inside the text of a line, prefix every pasted line after the first to stay inside the current list item, quote, or code block. Leave blank pasted lines empty, except inside a quote where they get `>`.
	- When the caret stands at or before the marker (or outside lists, quotes, and code), leave pasted lines without an added prefix (normalizing line endings only).
	- When pasting a list into an empty list item, replace the empty marker.
	- When `asIs == true`, normalize line endings to `\n` and add no container prefix.
- [ ] Route editor paste, drag-drop, and **Paste as Is** through `MarkdownEditAssistant.paste`:
	- Update `GalleyTextView.paste(_:)` (`GalleyTextView.swift:219`) to read `pasteboard.string(forType: .string)`. If `nil` (for example a web image or non-text clipboard), return without deleting the current selection. Otherwise apply the edit plan as one undo step `"Paste"`.
	- Route text drops (`readSelection(from:type:)` and `performDragOperation(_:)`) through the exact same path.
	- Add `@objc public func pasteAsIs(_ sender: Any?)` applying `asIs: true` as `"Paste as Is"`, and validate `#selector(pasteAsIs(_:))` with `canFormat` (never reading `pasteboard` inside `validateUserInterfaceItem`).
- [ ] Wire `CommandId.pasteAsIs` (`Cmd+Shift+Option+V`, **Paste as Is**) across all 10 parity files:
	- `CommandId.swift`, `CommandRegistry.swift`, `MainMenuBuilder.swift` (Edit menu after Paste), `GalleyPaletteCommandGate` in `GalleyInputCoordinator.swift`, `CommandPaletteValidationEngine.swift`, `AppMain.swift` (`editingCommands` and IME guard), `DomainModelsTests.swift:143-186`, `CommandsTests.swift:263-358`, `ConfigSessionPerfTests.swift:44-87`, and `InputTests.swift` (`SpyMenuTarget`).
- [ ] Extend `ListStructureOracleTests.swift` so the 3,000-list second-reader suite also pastes two list lines into a random item on every list.

### Result you see

- [ ] Pasting or dropping multi-line text inside a list item, quote, or code block inside a list keeps every line inside that container, pasting bare-CR text no longer creates broken cards or empty table rows, pasting a non-text clipboard leaves your selection untouched, and **Paste as Is** (`Cmd+Shift+Option+V`) inserts plain text without prefixes from both the Edit menu and Command Palette.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "PasteEditingTests|ListStructureOracleTests|DomainModelsTests|CommandsTests|ConfigSessionPerfTests|InputTests|PanelsTests|MarkdownEditingEditorTests|OraclesTests/testOracle6"`. Confirm all 3,000 random lists keep parent-child structure after two-line list paste, and pasting three lines into a code block of a numbered step keeps the next step a list item. Confirm bare `\r` paste normalizes to `\n`, an image-only clipboard leaves selection unchanged, drag-drop uses the same path, and `100%` menu and Command Palette validation parity passes across all `CommandId.allCases` in every focus state.
- [ ] **Live.** Launch Release `Galley.app` (`--input-live-probe` plus interactive run). Copy multi-line text and paste inside a numbered list item, inside a blockquote, inside a fenced code block inside step `1.`, at column 0 before a list marker, and using `Cmd+Shift+Option+V` (**Paste as Is**). Copy a PNG image to the clipboard, select prose, and press `Cmd+V`. Pass predicate. Container indentation holds on normal paste, **Paste as Is** inserts verbatim, image paste leaves selection intact, and `input_live_probe_summary` prints `ok=true` with full `focus_parity`.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "EditingPerfTests|InputPerfTests|ConfigSessionPerfTests"`. Compare against trunk baselines (`2441655`). Key dispatch and validate p99 is 0.002 ms (fail above 0.25 ms), cold keymap and session load p99 is 0.191 ms (fail above 1.0 ms), and Enter and Tab p99 stay at or below 0.012 ms (fail at or above 0.5 ms).
- [ ] **Operator review gate.** Operator tests Paste, Paste as Is, and non-text clipboard protection in Release `Galley.app` before merge.

---

## PR-21. Table parser patches, closed code block end in lists, and HTML comments and indented code in rich copy

No operator review gate is required because this pull request fixes parser bugs, code-block boundary clipping, and rich-copy fidelity against deterministic CommonMark and `cmark-gfm` expectations.

### Depends on

- [ ] `PR-08` merged to `main`.

### Files

- [ ] `Sources/CTreeSitterMarkdown/src/scanner.c`
- [ ] `Sources/CTreeSitterMarkdown/src/parser.c`
- [ ] `patches/tree-sitter-markdown-41ff24a.patch` (create)
- [ ] `scripts/regenerate-markdown-parser.sh` (create, executable)
- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyCore/Clipboard/MarkdownRichTextExtractor.swift`
- [ ] `Tests/Fixtures/trial_tables_cmark_gfm.json` (create)
- [ ] `Tests/GalleyCoreTests/Syntax/SyntaxTests.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Apply both `CTreeSitterMarkdown` table parser patches and keep them reproducible in the repository:
	- Patch `Sources/CTreeSitterMarkdown/src/scanner.c` (`parse_pipe_table`, lines 1252 to 1378) so every delimiter cell requires at least one `-` (typing `|  |  |` under a table no longer breaks the table or text below).
	- Patch `tree-sitter-markdown` `41ff24a` `grammar.js` so `pipe_table_cell` between pipes is optional (`||Ann|May|` and `|Build|||` keep empty cells and following rows intact), regenerate `Sources/CTreeSitterMarkdown/src/parser.c` with ABI 15 (`npx tree-sitter-cli generate --abi 15`), and commit both `patches/tree-sitter-markdown-41ff24a.patch` and `scripts/regenerate-markdown-parser.sh`.
	- Add a guard test in `SyntaxTests.swift` that fails if either patch is lost on a future grammar update.
	- Pad short table body rows up to header column width (and cap extra cells to match `cmark-gfm`) in `MarkdownRichTextExtractor.extractPipeTable` (`MarkdownRichTextExtractor.swift:587-651`).
	- Preserve escaped pipes, pipes in inline code, and `Cmd+C` raw Markdown untouched.
- [ ] End closed fenced code blocks inside list items at their closing fence:
	- In `ConcealmentPlan.handleFencedCodeBlock` (`ConcealmentPlan.swift:892-896`), compute `closingDelimiterNode` first and cap `fullEnd` to its trimmed end byte when present so text immediately following a fenced code block inside a list item renders as prose, not code. Keep unclosed fences running to the end of their container.
- [ ] Fix **Copy Rendered Rich Text** (`Cmd+Shift+C`) for HTML blocks and indented code:
	- In `MarkdownRichTextExtractor.extractHTMLBlock(_:)` (`MarkdownRichTextExtractor.swift:653-668`), drop HTML comments (`<!-- ... -->`, single-line and multi-line), strip other HTML tags while preserving the text between them, and return `nil` if empty.
	- In `MarkdownRichTextExtractor.extractIndentedCodeBlock(_:)` (`MarkdownRichTextExtractor.swift:307-339,418-437`), stop double-stripping 4 columns on lines whose `block_continuation` already consumed the 4-column `INDENTED_CODE_BLOCK` indent so nested code indentation survives rich copy.

### Result you see

- [ ] Typing `|  |  |` below a table or creating empty cells like `||Ann|May|` and `|Build|||` keeps the table and following paragraphs intact, matching `cmark-gfm` across all 29 trial tables. Text after a closed fenced code block inside a list renders as prose, and **Copy Rendered Rich Text** omits HTML comments, strips HTML tags while keeping inner text, and keeps indented code indentation.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "SyntaxTests|SyntaxLiveTests|ConcealmentTests|ClipboardTests|ClipboardLiveTests|EditorTests"`. Confirm all 300+ `GalleyCore` tests pass, all 29 trial tables in `Tests/Fixtures/trial_tables_cmark_gfm.json` produce exact `cmark-gfm` cells in rich copy and leave the next row and paragraph intact in the editor, and the parser-patch regression test catches dropping either patch. Confirm 10,000 incremental CST edits match cold parses with `0` mismatches. Confirm closed fenced code inside a list stops at its closing fence while unclosed fences stay open to container end, and rich copy omits `<!-- internal -->`, strips tags keeping inner text, and keeps indented code leading spaces.
- [ ] **Live.** Launch Release `Galley.app` on a file containing `||Ann|May|`, `|Build|||`, a table followed by `|  |  |`, a list item with a fenced code block followed by a paragraph, an indented code block with 4-space and 8-space lines, and `<!-- internal --><div>visible</div>`. Press `Cmd+Shift+C` and inspect HTML, RTF, and plain-text pasteboard representations. Pass predicate. Zero broken paragraphs in the editor, text after the code block renders as prose, and pasteboard contains `visible` and preserved indentation with zero `internal` and zero `<div>`.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "SyntaxPerfTests|ClipboardPerfTests|InputPerfTests"`. Compare against trunk baselines (`2441655`). `SyntaxPerfTests` per edit p99 is 1.777 ms (fail above 8.33 ms), `ClipboardPerfTests` 1,000-line rich text p99 is 1.712 ms (fail above 12.0 ms), and `InputPerfTests` live `Cmd+Shift+C` p99 is 1.805 ms (fail above 15.0 ms).

---

## PR-21R. v1.2 release oracle gate

This pull request gates tagging and shipping `v1.2.0` and requires operator review before merge.

### Depends on

- [ ] `PR-15`, `PR-16`, `PR-20`, and `PR-21` merged to `main` (all v1.2 PRs `PR-04` through `PR-21`).

### Files

- [ ] `scripts/verify-oracles.sh`
- [ ] `scripts/xctrace-audit.sh`
- [ ] `Tests/GalleyAppTests/Oracles/V12OraclesTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Oracles/OraclesTests.swift`
- [ ] `Tests/GalleyAppTests/Oracles/V11OraclesTests.swift`
- [ ] `docs/v1.2/PLAN.md` (keep until `PR-27R` completes v1.2.1)

### Change

- [ ] Add `Tests/GalleyAppTests/Oracles/V12OraclesTests.swift` and wire v1.2 clauses into `scripts/verify-oracles.sh` covering every v1.2 acceptance oracle in SPEC section 3:
	- **Oracle 1 (Reading).** Open, scroll, jump, resize, toggle, reload, and relaunch across the three real documents (`v1_SPEC.md`, `v1.1_SPEC.md`, `README.md`) with zero skipped lines, zero blank screens, and top line within 1 pt.
	- **Oracle 2 (Even space).** Run `Shot` checks across every text kind in both view modes proving space above capitals and below baseline differs by at most 0.5 pt for caret, selection, cards, and Find highlights.
	- **Oracle 3 (Visible selection).** Confirm every selected character on screen has contrast at least 1.3 (1.2 for unfocused table header) and `Cmd+C` copies exact raw Markdown including hidden marks.
	- **Oracle 4 (No lost text).** Run a randomized chaos test typing, saving, reloading, killing, and restarting while an external actor writes, renames, empties, and deletes the file, asserting every typed character exists in the file, on screen, in Undo, or in `RecoveryStore` unless explicitly discarded.
	- **Oracle 5 (Lossless files, v1.2 scope).** Confirm a one-line diff on a symlinked file and a mixed-EOL file, and confirm creation dates, ACLs, and hard links survive.
	- **Oracle 6 (Structure).** Run 3,000 random lists with Tab, Shift+Tab, Return, and two-line list paste judged by the second Markdown reader.
	- **Oracle 7 (Never stuck, v1.2 scope).** Confirm a missing file, missing folder, simulated stuck save, and crash-on-open document never block the main thread for more than 1 second, quit unexpectedly, or leave a blank window.
	- **Oracle 8 (Release).** Confirm the full suite plus TSan and ASan passes on `macos-15`, `macos-26`, and newest macOS.
- [x] Re-measure mark-reveal latency in `EditorPerfTests` to investigate and record (or eliminate) the 0.6 ms mark-reveal delta noted in SPEC section 2.3.
	- **Result.** The delta is now about 0.2 ms, not 0.6 ms. `2441655` and the v1.2 stack ran in turns, three rounds each, on a quiet Mac (macOS 27.2.0). Medians in ms:

		| Marks | Build | Select | Viewport | Display | Flush | Total |
		| --- | --- | --- | --- | --- | --- | --- |
		| appear | `2441655` | 0.287 | 0.288 | 0.349 | 0.566 | 1.489 |
		| appear | v1.2 | 0.290 | 0.245 | 0.360 | 0.787 | 1.683 |
		| hide | `2441655` | 0.283 | 0.283 | 0.359 | 0.422 | 1.354 |
		| hide | v1.2 | 0.285 | 0.243 | 0.371 | 0.465 | 1.366 |

	- **Where it goes.** Into `CATransaction.flush()` when marks appear, where Core Animation redraws the changed layers. Samples of both builds show more time in filling rectangles there, compared with the time for glyphs. Which rectangles these are was not measured.
	- **Decision.** Nothing changes in the product. The p99 is 1.8 ms, far below the 8.33 ms of a frame.

### Result you see

- [ ] `./scripts/verify-oracles.sh` proves all v1, v1.1, and v1.2 acceptance oracles on Release `Galley.app` and clears `v1.2.0` to release.

### Verification

- [ ] **Unit.** Run `./scripts/run-with-watchdog.sh -- swift test -c release --filter "OraclesTests|V11OraclesTests|V12OraclesTests"`. Confirm zero failures and zero skips.
- [ ] **Live.** Run full `./scripts/verify-oracles.sh` (including `./scripts/xctrace-audit.sh`, TSan, ASan, `ax-inspect.swift`, and Light and Dark screenshots) on a quiet Mac running the newest macOS, and verify green CI on `macos-15` and `macos-26`. Pass predicate. `.build/oracle-report.json` reports `PASS` for every v1, v1.1, and v1.2 oracle, zero TSan races, zero ASan errors, and zero AppKit links in `GalleyCore`.
- [ ] **Perf.** Audit `.build/xctrace-summary.json` and `EditorPerfTests` against trunk baselines (`2441655` and `774971d`). Typing p99 stays at or below 16.0 ms (target 8.33 ms), scroll hitches over 16.67 ms stay at `0`, text-below jump stays at `0.00 pt`, Quick Switcher 35k p99 stays at or below 10.0 ms, Find 50k p99 stays at or below 10.0 ms, Workspace switch max stays at or below 50.0 ms, footprint drift stays at or below 15.0 MiB, FD delta stays at or below 0, and the mark-reveal delta is documented.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, `.build/xctrace-summary.md`, and Light and Dark screenshots before approving `PR-21R` and tagging `v1.2.0`.

---

## Release 3 (v1.2.1)

---

## PR-22. Unreadable folders, closed internal folder symlinks, single-file watch, and background walk

This pull request changes how folders open asynchronously and how clicking a symlinked folder behaves in the sidebar, and requires operator review before merge.

### Depends on

- [ ] `PR-16` merged to `main` (branch from `main` after `PR-21R`).

### Files

- [ ] `Sources/GalleyCore/Worktree/WorktreeTypes.swift`
- [ ] `Sources/GalleyCore/Worktree/WorktreeWalker.swift`
- [ ] `Sources/GalleyCore/Worktree/WorktreeSnapshot.swift`
- [ ] `Sources/GalleyApp/FileSystem/WorktreeFSEventsWatcher.swift`
- [ ] `Sources/GalleyApp/Workspace/WorkspaceCoordinator.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/Chrome/WorktreeSidebarView.swift`
- [ ] `Tests/GalleyCoreTests/Worktree/WorktreeTests.swift`
- [ ] `Tests/GalleyCoreTests/Worktree/WorktreeLiveTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/BackgroundWalkAndSymlinkTreeTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Land unreadable-subfolder skipping and single-file watching together (required by SPEC section 1.13 so opening a single file in `$HOME` never walks `$HOME`):
	- In `WorktreeWalker.swift`, skip unreadable child directories (`EACCES` or `EPERM` when `relativePath != ""`) and list the rest of the tree. Still throw `WorktreeError.unreadableDirectory` naming the root folder when the root itself is unreadable.
	- Add a dedicated single-file watch mode to `WorktreeFSEventsWatcher.swift` (used for standalone files and `PR-13`'s external symlink targets) that watches the file without calling `WorktreeWalker.walk` on its parent directory.
- [ ] Handle folder symlinks without exponential DAG walks:
	- Add `WorktreeNodeKind.directorySymlink(targetRelativePath: String)` in `WorktreeTypes.swift`.
	- In `WorktreeWalker.swift`, check whether a directory symlink resolves inside `canonicalRoot`. If inside and not hidden by ignore rules, emit a closed `directorySymlink` entry and do not recurse. If inside and hidden by ignore rules, walk it once. If outside `canonicalRoot`, walk it once using a globally visited directory-identity set so an 18-level diamond symlink graph lists each real file once instead of freezing for 34 seconds.
	- Update `WorktreeSidebarView.swift` so `directorySymlink` entries render closed and clicking one expands and selects the real target folder in the tree.
- [ ] Move the folder walk to a cancellable background queue:
	- Add a cancellation hook (`isCancelled: () -> Bool`) to `WorktreeWalker.walk`.
	- In `WorkspaceCoordinator.swift` and `MainWindowController.swift`, show the window immediately on folder open, probe top-level `README.md` (case-insensitive) and open it right away if present, populate the sidebar when the background walk finishes, open the first file only if the user did not already open one, and cancel the walk immediately if the Workspace closes.
- [ ] Update `WorktreeTests.swift:299-371` (`testWalkerSymlinkLoopsBrokenSymlinksAndNonCyclicSymlinks`) where internal folder symlinks `a/to_b` and `b/to_a` now appear as closed entries instead of recursing.

### Result you see

- [ ] Opening a folder shows the window immediately with `README.md` ready to read while the tree populates in the background. Unreadable subfolders are skipped without blocking the folder, standalone files never scan `$HOME`, a repository with 20 files and 18 levels of folder symlinks opens in under 0.5 seconds listing 20 files, and clicking an internal folder symlink jumps to the real folder in the tree.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "WorktreeTests|WorktreeLiveTests|BackgroundWalkAndSymlinkTreeTests|FileSystemTests|ChromeTests"`. Confirm an 18-level symlink DAG with 20 files and 36 links walks in under `0.5 s` listing exactly 20 files, an ignored target folder linked internally is walked once, and an external folder symlink still lists its files once. Confirm a folder with one `chmod 000` subfolder lists all other files while a `chmod 000` root fails with a message naming the root. Confirm opening a standalone file invokes zero `WorktreeWalker.walk` calls, closing a Workspace cancels an in-flight walk, and clicking a `directorySymlink` row selects the real folder.
- [ ] **Live.** Create a temp directory with 20 Markdown files, 18 levels of diamond folder symlinks (36 links), an unreadable `000` subfolder, and a top-level `README.md`. Open it in Release `Galley.app` and also open a standalone file in `$HOME`. Pass predicate. Window displays `README.md` immediately without stalling, sidebar settles in under 0.5 s listing 20 files, clicking an internal link selects the real folder, and opening the standalone file completes immediately without scanning `$HOME`.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "WorktreePerfTests|FileSystemPerfTests"` plus TSan and ASan on `WorktreeTests|FileSystemTests|BackgroundWalkAndSymlinkTreeTests`. Compare against trunk baselines (`2441655`). `WorktreeWalker.git_torture` median is 1.123 ms and p99 is 1.163 ms (fail median above 35.0 ms or p99 above 55.0 ms). The 18-level link graph walk stays under `500 ms` (trunk 34,000 ms), TSan reports zero races, and ASan reports zero errors.
- [ ] **Operator review gate.** Operator tests opening a large folder with `README.md` and clicking an internal folder symlink in the sidebar in Release `Galley.app` before merge.

---

## PR-23. Stable 128-row table column widths

No operator review gate is required because this pull request eliminates scroll-dependent column jitter deterministically without changing interactions.

### Depends on

- [ ] `PR-08` and `PR-21` merged to `main` (branch from `main` after `PR-21R`).

### Files

- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/PipeTableLayoutEngine.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/TableColumnStabilityTests.swift` (create)
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`

### Change

- [ ] Measure table column widths once from the first 128 rows with hidden marks stripped regardless of scroll position:
	- Ensure inline concealed and semantic spans are available for rows `0..<128` of a pipe table during column-width measurement even when those rows are scrolled off screen (today `ConcealmentPlan.swift:1674` skips inline parsing for off-screen rows).
	- Split column-width calculation (`measureColumnWidths` over rows `0..<128` only) from per-row rendering in `PipeTableLayoutEngine.swift` so rows beyond index 128 wrap inside the fixed column widths instead of widening columns as they scroll in.
	- Treat the active (caret) row as if its marks were hidden when measuring widths so opening a row never shifts any column.
- [ ] Cache column widths per table across scroll and selection changes and honor the `PR-08` contract:
	- Store `tableColumnWidthsCache` in `EditorDocumentState.swift` separately from viewport-scoped `pipeTableLayoutCache`, keeping cached widths across scroll and selection updates and invalidating a table only on an edit inside that table, a container width change, a chrome mode change, or full document replacement (marking every row of that table dirty to re-layout when widths change).
	- Pass `PR-08`'s pre-selection caret and open-table-row state into the second `ConcealmentPlan.build` call in `EditorDocumentState` so the measurement plan and viewport plan never disagree about which row is open (resolving the Git-invisible conflict noted in SPEC section 4).
- [ ] Update `ConcealmentTests.swift:1130-1155` if the table descriptor row list changes.

### Result you see

- [ ] Scrolling from row 1 to row 300 of a long table with bold, inline code, and links keeps every column edge aligned to the exact same x coordinate, and clicking into a row to edit its Markdown moves zero columns.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "TableColumnStabilityTests|ConcealmentTests|EditorTests"`. Confirm every row of a 300-row table with bold, code, and links after the first screen reports identical column x coordinates (`0.0 pt` shift) across top, middle, and bottom scroll positions. Confirm entering a row with the caret moves zero column widths, dragging a selection over rows preserves `PR-08` open-row state without plan disagreement, and editing a cell inside the table invalidates and re-layouts all rows of that table.
- [ ] **Live.** Launch Release `Galley.app` on a 300-row pipe table fixture with bold, code, and links throughout rows 1 to 300. Scroll slowly from top to bottom and back, click into a row, and resize the window. Pass predicate. Column borders remain stationary while scrolling and when opening a row, and re-align uniformly across all rows after window resize.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "ConcealmentPerfTests|EditorPerfTests"`. Compare against trunk baselines (`2441655`). `ConcealmentPerfTests` per move p99 is 0.052 ms (fail median above 0.25 ms or p99 above 1.0 ms), `EditorPerfTests` scroll step max is 10.310 ms (fail any hitch above 16.67 ms), and scrolling a 300-row table hits `tableColumnWidthsCache` with zero recomputation per scroll step.

---

## PR-24. Damaged UTF-8 sentinel preservation, Windows-1252 fallback, and **Convert to UTF-8**

This pull request changes how files with damaged bytes or legacy 8-bit encodings open, render, copy, and prompt to convert on save, and requires operator review before merge.

### Depends on

- [ ] `PR-15` merged to `main` (branch from `main` after `PR-21R`).

### Files

- [ ] `Sources/GalleyCore/Domain/TextEncoding.swift`
- [ ] `Sources/GalleyCore/Codec/FileCodec.swift`
- [ ] `Sources/GalleyCore/Clipboard/ClipboardFormatter.swift`
- [ ] `Sources/GalleyApp/Input/GalleyPasteboardWriter.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyLayoutFragment.swift`
- [ ] `Sources/GalleyApp/Workspace/SaveFailure.swift`
- [ ] `Sources/GalleyApp/Workspace/FileLifecycleCoordinator.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyCoreTests/Domain/DomainModelsTests.swift`
- [ ] `Tests/GalleyCoreTests/Codec/DamagedBytesAndEncodingTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Codec/CodecTests.swift`
- [ ] `Tests/GalleyCoreTests/Clipboard/ClipboardTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/EditorTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/FileLifecycleTests.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Chrome/ChromeTests.swift`

### Change

- [ ] Preserve damaged bytes inside mostly-UTF-8 files losslessly:
	- In `FileCodec.swift`, when strict UTF-8 fails, scan for valid multi-byte UTF-8 sequences vs invalid bytes and verify the input contains no scalar already in `U+10FF80...U+10FFFF`.
	- When valid multi-byte characters outnumber bad bytes (and no sentinel exists in the file), keep `.utf8` and map each bad byte `b` (`0x80...0xFF`) to private scalar `U+10FF00 + b` (`U+10FF80...U+10FFFF`). On encode, write each sentinel back as the original raw byte `b` unchanged.
	- Draw sentinel scalars `U+10FF80...U+10FFFF` as replacement character `U+FFFD` in `GalleyLayoutFragment.swift` while keeping `NSTextStorage` backing length unchanged (same-length TextKit 2 invariant), and sanitize sentinels to `U+FFFD` when copying (`Cmd+C`, `Cmd+Shift+C`, cut) in `ClipboardFormatter.swift`, `GalleyPasteboardWriter.swift`, and `GalleyTextView.swift`.
- [ ] Switch legacy 8-bit fallback from Latin-1 to Windows-1252 and add **Convert to UTF-8**:
	- Add `.windows1252` to `TextEncoding.swift` (display `"Windows-1252"`), decoding remaining non-UTF-8 files as Windows-1252 with its five unused bytes (`0x81`, `0x8D`, `0x8F`, `0x90`, `0x9D`) mapped to themselves for lossless round-trip.
	- When saving fails with `FileCodecError.unrepresentableScalar`, present **Convert to UTF-8** in the save failure alert (`SaveFailure.swift`, `FileLifecycleCoordinator.swift`, `AppMain.swift`). Clicking **Convert to UTF-8** updates document encoding to `.utf8` and retries the save. Galley never converts unasked.
- [ ] Update existing `.isoLatin1` test expectations in `CodecTests.swift:110-155`, `DomainModelsTests.swift:49`, `ChromeTests.swift:187`, `FileSystemTests.swift:399`, and `FileLifecycleTests.swift:786`.

### Result you see

- [ ] A UTF-8 file containing `# Rīga` plus one stray bad byte opens as `# Rīga` with `U+FFFD` at the bad byte instead of mojibake `# RÄ«ga`, copies the bad byte as `U+FFFD`, and changing one word and saving produces a one-line `git diff` that keeps the original bad byte untouched. Legacy Windows-1252 files show smart quotes and dashes accurately, and typing an emoji into a Windows-1252 file offers **Convert to UTF-8** on save instead of forcing a dead end or silently rewriting encoding.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "DamagedBytesAndEncodingTests|CodecTests|ClipboardTests|DomainModelsTests|EditorTests|FileLifecycleTests|FileSystemTests|ChromeTests"`. Confirm UTF-8 with `# Rīga` and one bad byte (`0x80` through `0xFF`) decodes as `.utf8`, renders and copies as `U+FFFD`, and saves one-word edits with a one-line diff keeping the exact bad byte. Confirm a file already containing `U+10FF80` skips sentinel decoding. Confirm Windows-1252 files round-trip all 256 byte values including the 5 unused slots, and saving an unrepresentable character refuses automatically and converts only when **Convert to UTF-8** is chosen.
- [ ] **Live.** In a temp Git repo, create a UTF-8 file with `# Rīga\n` plus one bad `0xFF` byte on line 2 and prose on line 5, plus a second Windows-1252 file with `0x93` and `0x94` smart quotes. Open both in Release `Galley.app`. Edit one word on line 5 of the first file and press `Cmd+S`. Copy line 2 and verify pasteboard contains `U+FFFD`. Type an emoji into the Windows-1252 file, press `Cmd+S`, cancel once (verify bytes unchanged), then press `Cmd+S` and click **Convert to UTF-8**. Pass predicate. First file shows a 1-line `git diff` with `0xFF` intact on line 2, and second file converts to valid UTF-8 only on explicit confirmation.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "CodecPerfTests|ClipboardPerfTests|EditorPerfTests"`. Compare against trunk baselines (`2441655`). `CodecPerfTests` p99 is 3.921 ms (fail above 45.0 ms), `ClipboardPerfTests` p99 is 1.712 ms (fail above 12.0 ms), and `EditorPerfTests` typing p99 is 4.136 ms (fail above 16.0 ms).
- [ ] **Operator review gate.** Operator inspects `U+FFFD` rendering on a damaged UTF-8 file and the **Convert to UTF-8** save alert in Release `Galley.app` before merge.

---

## PR-25. Hidden-match count and two-step Replace All

This pull request changes the Find bar match status and Replace All confirmation buttons when matches fall inside hidden link destinations or titles, and requires operator review before merge.

### Depends on

- [ ] `PR-08` merged to `main` (branch from `main` after `PR-21R`).

### Files

- [ ] `Sources/GalleyCore/Search/DocumentSearchEngine.swift`
- [ ] `Sources/GalleyCore/Search/HiddenMatchClassifier.swift` (create)
- [ ] `Sources/GalleyApp/Banner/FindBarView.swift`
- [ ] `Sources/GalleyApp/Banner/ConflictBannerView.swift`
- [ ] `Sources/GalleyApp/Editor/FindController.swift`
- [ ] `Tests/GalleyCoreTests/Search/HiddenMatchClassifierTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Search/DocumentSearchTests.swift`
- [ ] `Tests/GalleyAppTests/Banner/FindBarBannerTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/FindEditorTests.swift`

### Change

- [ ] Classify hidden Find matches in pure `GalleyCore/Search/`:
	- Create `HiddenMatchClassifier` in `GalleyCore/Search/` that checks each `DocumentSearchMatch` against `DualGrammarEngine`. A match is hidden when it overlaps a `link_destination` or `link_title` child of an inline link or inline image. Reference-link labels and definitions count as visible text so labels and definitions change together.
- [ ] Show hidden counts and implement two-step Replace All in `FindBarView` and `FindController`:
	- Extend `FindBarStatus.matches` with `hidden: Int` so status reads `"1 of 65, 57 hidden"` (or `"65 matches, 57 hidden"`) when `hidden > 0`. Keep Find stepping to hidden addresses and opening them as today.
	- When all matches are visible or all matches are hidden, pressing **Replace All** runs immediately in one undo step.
	- When matches are mixed (both visible and hidden), the first press of **Replace All** changes nothing and switches the two buttons to **Replace N in Text** (default filled button) and **Replace All M**.
	- Reset the buttons back to **Replace** and **Replace All** on any change of the query field, any change of the replacement field (hook `replacementField` in `FindBarView.controlTextDidChange`), any option toggle, any document edit, or Esc.
	- Execute either **Replace N in Text** (visible subset only) or **Replace All M** (all matches) as a single undo step and recompute caret position cleanly.
	- Verify `FindBarView.layout()` fits the wider button labels cleanly at every width down to 320 pt.

### Result you see

- [ ] Searching for `galley` in `CHANGELOG.md` displays `"1 of 65, 57 hidden"`. Pressing **Replace All** once asks before breaking 57 links by turning the buttons into **Replace 8 in Text** (default) and **Replace All 65**, keeping all 57 links intact with the default button and replacing all 65 with the second button, both in one undo step.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "HiddenMatchClassifierTests|DocumentSearchTests|FindBarBannerTests|FindEditorTests"`. Confirm `CHANGELOG.md` `galley` search counts visible vs hidden matches accurately (excluding reference-link labels from hidden) and the first click on mixed matches changes `0` bytes. Confirm **Replace N in Text** preserves every inline link destination and title in 1 undo step, and **Replace All M** updates all matches in 1 undo step. Confirm editing query, editing replacement, toggling options, editing document text, or pressing Esc resets the two buttons, homogeneous matches execute on the first click, and `FindBarBannerTests.testEveryControlFitsAtEveryWidth` passes with the widened button titles across 320 to 1,400 pt.
- [ ] **Live.** Launch Release `Galley.app` on a temp copy of `CHANGELOG.md`. Press `Cmd+Opt+F`, type `galley` and replacement `GALLEY`, press **Replace All**, verify text is untouched and buttons read **Replace 8 in Text** and **Replace All 65**, click **Replace 8 in Text**, verify all 57 link URLs remain valid, press `Cmd+Z`, then repeat and click **Replace All 65** followed by `Cmd+Z`. Pass predicate. Status readout matches exact counts, default button leaves every link unbroken, second button replaces all 65, and each is undone in one `Cmd+Z`.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "DocumentSearchPerfTests|EditorPerfTests/testHostile50kReplaceAllPerformance"`. Compare against trunk baselines (`2441655`). Plain 50k search worst p99 is 3.206 ms (fail above 10.0 ms), and `Find.refresh.221881_matches` max is 5.830 ms (fail above 750.0 ms freeze gate). Verify hidden-match classification stays fast on 50k lines.
- [ ] **Operator review gate.** Operator inspects the hidden-match status text and two-button Replace All layout in Light and Dark at narrow and wide window widths in Release `Galley.app` before merge.

---

## PR-26. `LinkOpenPolicy`, Cmd-hover link tooltip, and `matrix[i][j]` reference-checked concealment

This pull request adds external-link scheme and spoofed-host confirmation, Cmd-hover tooltips, and reference-checked link concealment, and requires operator review before merge.

### Depends on

- [ ] `PR-22` merged to `main` (and `PR-23` merged to `main` before editing `ConcealmentPlan.swift` and `EditorDocumentState.swift`).

### Files

- [ ] `Sources/GalleyCore/Links/LinkOpenPolicy.swift` (create)
- [ ] `Sources/GalleyCore/Links/LinkTargetResolver.swift`
- [ ] `Sources/GalleyCore/Concealment/ConcealmentPlan.swift`
- [ ] `Sources/GalleyApp/Editor/EditorDocumentState.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyTextView+Pointer.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Tests/GalleyCoreTests/Links/LinkOpenPolicyTests.swift` (create)
- [ ] `Tests/GalleyCoreTests/Links/LinksTests.swift`
- [ ] `Tests/GalleyCoreTests/Concealment/ConcealmentTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkAndTaskEditorTests.swift`
- [ ] `Tests/GalleyAppTests/Editor/LinkNavigationEditorTests.swift`

### Change

- [ ] Add pure `LinkOpenPolicy` in `GalleyCore/Links/` next to `LinkTargetResolver` (SPEC sections 1.13 and 2.2):
	- Extend `ResolvedLink` with visible `displayText: String`.
	- Allow `http`, `https`, and `mailto` directly, unless the link text itself is a web address (`http://`, `https://`, `www.`, or a bare hostname) whose host differs from the target host (case-insensitive, stripping leading `www.`), in which case require confirmation showing the real address.
	- Require confirmation for every other external scheme (such as `smb`, `ssh`, `shortcuts`), naming the scheme URL and target app (for example `"Open \"smb://host/share\" in Finder?"` using `NSWorkspace.shared.urlForApplication(toOpen:)`), with **Open** and **Cancel**. Keep `file:` and relative Markdown links opening inside the editor.
- [ ] Add Cmd-hover tooltips and injectable confirmation dialog in `GalleyApp`:
	- While `Cmd` is held over a link in `GalleyTextView+Pointer.swift`, display a tooltip with the link's full address or resolved path and clear it on pointer exit, `Cmd` release, or key-window loss.
	- Update `MainWindowController.followLink(to:)` to consult `LinkOpenPolicy` and present an injectable confirmation dialog (**Open** and **Cancel**). Cancel opens nothing.
- [ ] Fix `matrix[i][j]` concealment (SPEC section 1.14):
	- Pass `LinkReferenceDefinitionIndex` into `ConcealmentPlan.build(...)` (from `EditorDocumentState.linkReferences`, with lazy fallback when `nil`).
	- In `ConcealmentPlan.visitInlineNode`, conceal and style `fullReferenceLink`, `collapsedReferenceLink`, and `shortcutLink` (and reference images) only when a matching normalized definition exists. Otherwise keep brackets visible so `matrix[i][j]` renders as `matrix[i][j]` instead of `matrixi`.
- [ ] Update affected tests in `ConcealmentTests.swift:29-31` (add reference definitions for `[collapsed]` and `[colimg]`) and `LinkNavigationEditorTests.swift:139` (`nobody:thing` now passes through `LinkOpenPolicy` confirmation).

### Result you see

- [ ] Holding `Cmd` over any link reveals its full address or path in a tooltip. `https` and `mailto` links open immediately unless the visible link text looks like a different website, `smb`, `ssh`, and `shortcuts` links ask before opening and open nothing on Cancel, and `matrix[i][j]` displays every character unless `[j]` is a real reference link definition.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "LinkOpenPolicyTests|LinksTests|ConcealmentTests|LinkAndTaskEditorTests|LinkNavigationEditorTests"`. Confirm `LinkOpenPolicy` allows `http`, `https`, and `mailto`, prompts on `smb`, `ssh`, and `shortcuts`, prompts on spoofed host text (ignoring case and `www.`), and ignores non-URL text, with Cancel opening nothing. Confirm `matrix[i][j]` and undefined `[text]` render all brackets with zero concealed spans while defined `[text]` conceals normally and updates live when a definition is added or deleted.
- [ ] **Live.** Launch Release `Galley.app` on a file containing `[safe](https://example.com)`, `[https://apple.com](https://evil.example)`, `[share](smb://host/share)`, `[run](shortcuts://run-shortcut?name=x)`, and `matrix[i][j]`. Hold `Cmd` and hover each link, then `Cmd+Click` each link (clicking Cancel on the prompted links). Pass predicate. Hover tooltip shows the real destination for every link, `https://example.com` opens directly, the spoofed host, `smb`, and `shortcuts` links show confirmation dialogs and open nothing on Cancel, and `matrix[i][j]` renders all 12 characters.
- [ ] **Perf.** Run `GALLEY_BENCH=1 swift test -c release --filter "LinksPerfTests|ConcealmentPerfTests"`. Compare against trunk baselines (`2441655`). `LinksPerfTests` lookups and index update p99 stay at or below 0.054 ms (fail any above 0.5 ms), and `ConcealmentPerfTests` per move p99 is 0.052 ms (fail median above 0.25 ms or p99 above 1.0 ms).
- [ ] **Operator review gate.** Operator inspects the `Cmd`-hover tooltip and external-link confirmation alert in Release `Galley.app` before merge.

---

## PR-27. Binary file refusal and 5 MB non-Markdown prompt in `loadFile`

This pull request adds binary-file refusal and huge non-Markdown confirmation across every file-open path, and requires operator review before merge.

### Depends on

- [ ] `PR-22` merged to `main`.

### Files

- [ ] `Sources/GalleyApp/FileSystem/FileSystemTypes.swift`
- [ ] `Sources/GalleyApp/FileSystem/CoordinatedDocumentIO.swift`
- [ ] `Sources/GalleyApp/Editor/GalleyEditorController.swift`
- [ ] `Sources/GalleyApp/Workspace/SavePrompts.swift`
- [ ] `Sources/GalleyApp/Chrome/MainWindowController.swift`
- [ ] `Sources/GalleyApp/AppMain.swift`
- [ ] `Tests/GalleyAppTests/FileSystem/BinaryAndLargeFileGuardTests.swift` (create)
- [ ] `Tests/GalleyAppTests/FileSystem/FileSystemTests.swift`
- [ ] `Tests/GalleyAppTests/Workspace/WorkspaceTests.swift`

### Change

- [ ] Add one unified pre-load guard in `CoordinatedDocumentIO.readSingleFD` and `GalleyEditorController.loadFile` covering the sidebar tree, Quick Switcher, relative links, and Finder launches:
	- **Binary check.** Inspect up to the first 8 KB of the opened file descriptor before reading the full file. If it contains a `0x00` byte and does not start with a UTF-16 BOM (`FF FE` or `FE FF`) or UTF-8 BOM (`EF BB BF`), throw `CoordinatedDocumentIOError.binaryFile(path:)`.
	- **Large non-Markdown check.** If `st_size > 5 * 1024 * 1024` (5 MB) and the file extension is not Markdown (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`, `.mdx`) and the caller has not confirmed, throw `CoordinatedDocumentIOError.largeNonMarkdownFile(path:, byteCount:)` before reading the bytes into memory.
- [ ] Present non-blocking user actions in `SavePrompts.swift`, `MainWindowController.swift`, and `AppMain.swift`:
	- On `.binaryFile`, keep the current document and sidebar highlight untouched, and show a message offering **Show in Finder** (`NSWorkspace.shared.activateFileViewerSelecting([url])`) and **OK**.
	- On `.largeNonMarkdownFile`, keep the current document untouched, and show a message offering **Open** (re-invoking `loadFile` with confirmation enabled) and **Cancel**.

### Result you see

- [ ] Clicking or opening a compiled binary or image from the sidebar, Quick Switcher, a Markdown link, or Finder refuses it immediately without freezing and offers **Show in Finder**. Selecting a 20 MB `.log` or `.json` file asks before loading and keeps the window responsive on Cancel, while UTF-16 text files and large `.md` files continue opening directly.

### Verification

- [ ] **Unit.** Run `swift test -c release --filter "BinaryAndLargeFileGuardTests|FileSystemTests|WorkspaceTests"`. Confirm a binary with NUL in the first 8 KB is refused across tree, Quick Switcher, link click, and Finder open without loading the whole file, while UTF-16 LE and UTF-16 BE files with BOMs still open normally. Confirm 6 MB `.log` and 20 MB `.json` prompt and leave the current document untouched on Cancel, load cleanly when confirmed, and keep 6 MB `.md` opening without prompting. Confirm sidebar highlight stays on the previous open file on refusal or Cancel.
- [ ] **Live.** In a temp folder, copy `/bin/ls` (Mach-O binary), create a 20 MB `.log` file, and open the folder in Release `Galley.app`. Click both in the sidebar, select both via `Cmd+T`, follow relative links to both, and pass both to `galley`. Pass predicate. Neither blocks the main thread (response under 100 ms), `/bin/ls` offers **Show in Finder**, 20 MB `.log` asks and leaves the window responsive on Cancel, and the previously open file remains visible and highlighted.
- [ ] **Perf.** Measure main-thread elapsed time when refusing `/bin/ls` and a 20 MB `.log` file. Baseline on v1.1.0 freezes 2 to 6 s for a 5 MB log and up to 30 s for a 20 MB JSON per SPEC section 1.13. Fail if refusal or prompt exceeds `50 ms` on the main thread. Also run `GALLEY_BENCH=1 swift test -c release --filter "FileSystemPerfTests"` (trunk external detection p99 24.231 ms, fail above 40.0 ms).
- [ ] **Operator review gate.** Operator inspects the binary refusal alert (**Show in Finder**) and large-file prompt (**Open** and **Cancel**) in Release `Galley.app` before merge.

---

## PR-27R. v1.2.1 release oracle gate and plan cleanup

This pull request gates final `v1.2.1` sign-off, deletes `docs/v1.2/PLAN.md` once all three releases are verified, and requires operator review before merge.

### Depends on

- [ ] `PR-21R`, `PR-23`, `PR-24`, `PR-25`, `PR-26`, and `PR-27` merged to `main`.

### Files

- [ ] `scripts/verify-oracles.sh`
- [ ] `Tests/GalleyAppTests/Oracles/V12OraclesTests.swift` (created in `PR-21R`)
- [ ] `docs/v1.2/SPEC.md` (keep permanently)
- [ ] `docs/v1.2/PLAN.md` (delete once every v1, v1.1, and v1.2 oracle passes)

### Change

- [ ] Extend `Tests/GalleyAppTests/Oracles/V12OraclesTests.swift` and `scripts/verify-oracles.sh` with every v1.2.1 clause from SPEC section 3:
	- **Oracle 5 (v1.2.1 scope).** Changing one word in a file containing a damaged UTF-8 byte gives a one-line `git diff`.
	- **Oracle 7 (v1.2.1 scope).** The 18-level folder-link repo, an unreadable subfolder, a binary program, and a 20 MB log never block the main thread for more than 1 second, crash, or leave a blank window.
	- **Section 1.14 checks.** Verify 300-row table column stability across scroll positions, `matrix[i][j]` rendering, and `CHANGELOG.md` Replace All preserving all 57 hidden links with the default button and replacing all 65 with the second button in one undo step.
- [ ] Delete `docs/v1.2/PLAN.md` once every v1, v1.1, and v1.2 acceptance oracle passes, keeping `docs/v1.2/SPEC.md` permanently.

### Result you see

- [ ] Running `./scripts/verify-oracles.sh` proves every acceptance oracle across v1, v1.1, v1.1.1, v1.2, and v1.2.1 against Release `Galley.app` with TSan, ASan, `xctrace`, and Light and Dark screenshots, leaving `docs/v1.2/` with the permanent specification and evidence files only.

### Verification

- [ ] **Unit.** Run `./scripts/run-with-watchdog.sh -- swift test -c release --filter "OraclesTests|V11OraclesTests|V12OraclesTests"`. Confirm zero failures and zero skips.
- [ ] **Live.** Run full `./scripts/verify-oracles.sh` (including `./scripts/xctrace-audit.sh`, TSan, ASan, `ax-inspect.swift`, and screenshots) on a quiet Mac running the newest macOS, and verify green CI on `macos-15` and `macos-26`. Pass predicate. `.build/oracle-report.json` reports `PASS` for every oracle across v1, v1.1, and v1.2, zero TSan races, zero ASan errors, and zero AppKit links in `GalleyCore`.
- [ ] **Perf.** Verify all four `OSSignposter` intervals in `.build/xctrace-summary.json` and all `*PerfTests` release budgets against trunk baselines (`2441655` and `774971d`). Typing p99 stays at or below 16.0 ms (target 8.33 ms), scroll hitches over 16.67 ms stay at `0`, text-below jump stays at `0.00 pt`, Quick Switcher 35k p99 stays at or below 10.0 ms, Find 50k p99 stays at or below 10.0 ms, Workspace switch max stays at or below 50.0 ms, footprint drift stays at or below 15.0 MiB, and FD delta stays at or below 0.
- [ ] **Operator review gate.** Operator audits `.build/oracle-report.json`, `.build/xctrace-summary.md`, and Light and Dark screenshots before approving `PR-27R` and tagging `v1.2.1`.

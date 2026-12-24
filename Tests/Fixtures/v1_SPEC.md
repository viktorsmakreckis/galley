# Galley specification

Locked specification ready for architecture and implementation.

Galley is a native macOS live-preview plain-text Markdown editor built on AppKit and TextKit 2. It keeps raw Markdown untouched on disk while rendering clean live prose on screen, backed by incremental dual-grammar parsing, a `.gitignore`-aware Worktree engine, a sub-10 ms quick switcher, and native AppKit responder-chain keymaps.

Every architecture decision below rests on throwaway empirical spikes verified on macOS 27.2.1 (Build 26B131, Apple M5, Swift 6.4 Release `-O`). The spike code is throwaway and stays out of this repository; the visual target screenshots live under [docs/v1/evidence/](evidence/).

---

## 1. Locked product decisions

### 1.1 Concealment trigger and scope

- **Reveal trigger.** Active inline node only. Moving the caret into an inline syntax node (or extending a selection that intersects that node) reveals its raw Markdown delimiters. Moving out conceals them again.
- **Construct scope (Option 2).**
	- **Hanging left-margin markers.** Heading prefixes (`#` through `######`) and blockquote prefixes (`>`) stay visible at low contrast in the left margin gutter at all times so document structure remains scannable without shifting prose.
	- **Concealed inline markers.** Emphasis (`*`, `_`, `**`, `__`), strikethrough (`~~`), inline code ticks (`` ` ``), link punctuation and destinations (`[`, `](url)`, reference suffixes `[ref]`) collapse visually when inactive and reveal on active inline node entry.
	- **Raw fenced code blocks.** Fenced code delimiters render muted with literal code contents preserved. Delimiters hang in the left margin in Monospace Writer mode and appear inside styled block chrome in Technical IDE mode.
- **Automatic substitutions disabled.** Every `NSTextView` disables smart quotes, smart dashes, smart insert-delete, automatic text replacement, spelling correction, and quote-period substitution by default.

### 1.2 Typography, chrome, and switchable view modes

Galley provides two switchable chrome and typography modes modeled as one domain state (`EditorChromeMode`), toggleable live at any time via Command Palette, **View** menu, and keyboard shortcut without losing scroll position, selection, or undo history.

- **Technical IDE mode (default when opening a Workspace folder).**
	- SF Pro UI and prose paired with SF Mono code spans and fenced blocks.
	- Persistent compact `NSSplitView` left sidebar containing the Worktree file tree and Document Symbols outline.
	- Top path breadcrumb bar and narrow line-and-marker gutter.
	- Quiet bottom status strip displaying encoding, line ending style, syntax mode, cursor line and column, word count, and dirty indicator.
- **Monospace Writer mode (default when opening a standalone single Markdown file).**
	- SF Mono prose column with `#`, `>`, and code fences hanging in the left margin gutter.
	- Minimal borderless titlebar chrome with no persistent sidebar and no bottom status strip.
	- Toggleable floating translucent `NSVisualEffectView` outline popover (`Cmd+Shift+\`).
- **Mode switching.** Opening a directory starts in Technical IDE mode. Opening a single standalone file starts in Monospace Writer mode. Running **Toggle View Mode** switches the active window between both modes immediately while preserving exact editor state.

### 1.3 Save, window, and persistence model

- **Save model.** Explicit `Cmd+S` save with a dirty indicator in the titlebar and status strip. Galley never performs silent background auto-save.
- **Lossless file preservation.** On save, Galley preserves original character encoding, UTF-8 BOM (`EF BB BF`) presence, exact line endings (`LF`, `CRLF`, `CR`, or mixed per-line endings), trailing newline presence, POSIX file permissions, and extended attributes (`xattr`). Writes use atomic temporary-file creation in the target directory, `fstat` inode capture, and `rename()` inside `NSFileCoordinator`.
- **Window model.** Single window switching cleanly between open Workspaces (plus standalone single-file buffers treated as lightweight single-file sessions).
- **Cross-launch persistence.** Across app restarts, Galley persists only:
	1. Open Workspaces (and which Workspace was active).
	2. Active file per Workspace.
	3. Exact vertical scroll offset for each persisted active file.
- Frecency scores and transient UI overlays start fresh per session unless later extended.

### 1.4 Dirty-buffer external-edit UX (Variant A)

When an open file changes on disk while the in-memory buffer has unsaved edits:

- Galley never overwrites in-memory edits silently and never blocks typing with a modal alert.
- A non-blocking inline banner appears pinned at the top of the editor showing **File changed on disk** with three actions: **Reload from Disk**, **Keep My Edits**, and **View Diff**.
- Clean (undirty) buffers reload automatically and silently on external disk change while preserving scroll position and clamping selection safely.

### 1.5 Clipboard variants

All three copy commands are registered in the unified `CommandRegistry` and validated through `NSUserInterfaceValidations`.

| Shortcut | Action | Pasteboard payload |
| --- | --- | --- |
| `Cmd+C` | **Copy Markdown** | Raw Markdown source as `public.utf8-plain-text`. |
| `Cmd+Shift+C` | **Copy Rendered Rich Text** | Rendered `public.html`, rendered `public.rtf`, and stripped prose fallback as `public.utf8-plain-text`. |
| `Cmd+Shift+Opt+C` | **Copy Path and Heading Reference** | Repo-relative path and GitHub-style heading anchor (`docs/arch.md#layout`), or repo-relative path alone when above all headings, or filename with anchor when outside a Worktree. |

### 1.6 Keymap conventions and user overrides

- **Core defaults.**
	- `Cmd+T` opens **Quick Switcher**.
	- `Cmd+Shift+P` opens **Command Palette**.
	- `Cmd+S` saves the active buffer.
	- `Cmd+C`, `Cmd+Shift+C`, and `Cmd+Shift+Opt+C` execute the three clipboard actions above.
	- `Cmd+Shift+\` toggles the document outline (sidebar section in Technical IDE mode, floating popover in Monospace Writer mode).
	- `Cmd+Shift+M` toggles between Technical IDE mode and Monospace Writer mode.
	- `Cmd+1` through `Cmd+9` or `Cmd+Shift+[` and `Cmd+Shift+]` switch open Workspaces.
- **User override format (default assumption, reversible before build).** JSON at `~/.config/galley/keymap.json`, parsed at startup with Foundation `JSONDecoder` and zero third-party parser dependencies.

---

## 2. Locked platform architecture (settled by empirical spikes)

### 2.1 Module boundary (`GalleyCore` and `GalleyApp`)

Business logic lives in a pure, headless Swift package (`GalleyCore`) with zero AppKit dependencies. AppKit and TextKit 2 views live in a thin shell (`GalleyApp`).

```swift
// Core domain boundaries (pure Swift in GalleyCore)
enum EditorChromeMode: Sendable {
	case technicalIDE
	case monospaceWriter
}

enum BufferSyncState: Sendable {
	case clean(inode: UInt64, sha256: Data)
	case dirty(baseInode: UInt64, baseSHA256: Data)
	case conflict(baseInode: UInt64, diskInode: UInt64, diskSHA256: Data)
}

struct DocumentMetadata: Sendable {
	var hasUTF8BOM: Bool
	var lineEndingProfile: LineEndingProfile
	var hasTrailingNewline: Bool
	var posixPermissions: UInt16?
}
```

`GalleyCore` owns:

- Lossless encoding, BOM, line-ending, and trailing-newline codec (`DocumentMetadata`).
- `UTF8GapBuffer` and two-level 256-line UTF-8 to UTF-16 and `TSPoint` index bridge.
- Dual-grammar `tree-sitter-markdown` (block) and `tree-sitter-markdown-inline` incremental engine with Document Symbols extraction.
- Concealment span and atomic-range model (active inline node reveal and hanging gutter classification).
- `.gitignore` rule matcher (root, nested `.gitignore`, `.git/info/exclude`, `!` negation, `/` anchor, `**` glob, trailing `/` directory rules) and `(st_dev, st_ino)` symlink-loop safe Worktree walker.
- Two-stage fuzzy matcher and 72-hour exponential-decay frecency ranker.
- `CommandRegistry` metadata, keymap override parser, and focus-context routing rules.

`GalleyApp` owns:

- TextKit 2 editor stack (`NSTextContentStorage`, `NSTextLayoutManager`, `NSTextContainer`, custom `NSTextContentStorageDelegate`, custom `NSTextLayoutFragment`, atomic `NSTextSelectionNavigation` wrapper, and `NSAccessibility` prose text overrides).
- `FSEventStreamCreate` directory watcher and background `NSFileCoordinator` file loader and atomic writer.
- Single-window Workspace coordinator with warm TextKit 2 LRU pool and explicit teardown.
- Native `NSMenu`, responder-chain `NSUserInterfaceValidations`, Quick Switcher panel, Command Palette panel, and Dirty-Buffer inline banner view.

### 2.2 TextKit 2 concealment and accessibility invariants (Spike 1)

Visual evidence: [spike1_conceal_comparison.png](evidence/spike1_conceal_comparison.png), [spike1_unicode_hit_test.png](evidence/spike1_unicode_hit_test.png), and [ui_concealment_modes.png](evidence/ui_concealment_modes.png).

- **Mechanism.** Same-length `NSTextContentStorageDelegate.textContentStorage(_:textParagraphWith:)` keeping raw Markdown 1:1 in `NSTextStorage`. Concealed delimiter ranges receive `font: 0.01pt` and `foregroundColor: .clear` inside the returned same-length `NSTextParagraph` (`0.0102 pt` rendered width, `8/8` Showcase and `6/6` Unicode hit-tests with `0` trapped clicks, `0.573 ms` median toggle and `0.757 ms` median typing on 50,000 lines).
- **Rejected mechanisms.**
	- `NSTextLayoutManager.setRenderingAttributes` cannot shrink glyph advance widths on macOS 27.2.1 (`12.91 pt` blank holes) and slows typing by 1.6x when non-empty.
	- Length-changing `textParagraphWith:` silently corrupts UTF-16 offsets (`1/8` hit-tests, `.word` jumps 536 characters).
	- `CTRunDelegate` zero-width traps clicks before ZWJ emoji (`1/48` sweep hits at offset 74) and shifts `accessibilityFrame` Y by `+17 pt`.
	- `NSTextAttachment` binds only to `U+FFFC` and leaves raw Markdown characters at full width.
- **Required companions.**
	- Keep `NSTextLayoutManager`'s rendering-attributes map empty. Apply all paragraph and inline styling inside same-length `textParagraphWith:`.
	- Wrap `NSTextSelectionNavigation` with `GalleyAtomicNavigator` so character arrow stepping enters or skips collapsed delimiters cleanly instead of stepping invisibly across individual `*` bytes.
	- Override `NSTextView` accessibility methods (`accessibilityValue()`, `accessibilityString(for:)`, `accessibilityAttributedString(for:)`) to expose rendered prose without raw Markdown delimiters, because AppKit AX reads raw `NSTextStorage` by default.
	- Assert `NSTextView.willSwitchToNSLayoutManagerNotification` and `NSTextContentStorage.unsupportedAttributeAddedNotification` never fire. Never access `textView.layoutManager`.

### 2.3 UTF-8 and UTF-16 bridge plus dual-grammar Tree-sitter sync (Spike 2)

Measured during throwaway Spike 2 on `hostile_50k.md` (50,000 lines, 3.37 MB, Swift 6.4 Release `-O`).

- **Bridge.** `UTF8GapBuffer` paired with a 256-line two-level block prefix-sum index matching `tree-sitter`'s `\n`-only row increment (`lexer.c:201`) and fast-pathing ASCII lines where `utf8Len == utf16Len`. Strip UTF-8 BOM into `DocumentMetadata` before parsing and restore exact bytes on save.
- **Inline sync architecture.** Per-inline-node 0-based `ChunkedInlineTreeCache` (using `ts_tree_root_node_with_offset` for O(1) document-absolute queries and zero `ts_tree_edit` shifts on untouched blocks) combined with viewport-first lazy materialization on bulk structural flips.
	- Measured steady-state 50k-line typing runs in `1.746 ms` median and `5.308 ms` p99, with `0/1,000` fuzz mismatches across 10,000 random edits and zero cross-paragraph delimiter leaks.
	- Monolithic `ts_parser_set_included_ranges` across all 21,861 inline nodes is rejected. It measured `6,453 ms` per keystroke (`O(R^2)` scan in `lexer.c:147` with zero GLR reuse), `107/1,000` fuzz mismatches, and cross-paragraph delimiter leaks.
- **Required upstream workarounds.**
	- Add a linear sibling-scan fallback whenever `ts_tree_cursor_goto_first_child_for_byte` returns `-1` (works around the upstream `tree-sitter` v0.27.3 bug on trailing hidden blank lines in `tree_cursor.c:291-314`).
	- After cold background block parse on file open, run one zero-edit stabilization pass off the main thread before interactive typing so fragile `_section2` subtrees do not cause a `~205 ms` first-keystroke stall.
	- Document and account for `tree-sitter-markdown` `EXTENSION_MINUS_METADATA` on YAML frontmatter (the single CommonMark Example 96 divergence out of 652).

### 2.4 Worktree `FSEvents` and `NSFileCoordinator` safe reload (Spike 3)

Measured during throwaway Spike 3 on macOS 27.2.1 APFS (`git_torture`, 400-file `git checkout`, and 50-save echo storm).

- **Watcher.** One Worktree-level `FSEventStreamCreate` per open Workspace configured with `latency = 0.15s` and `kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents` (`13.74 ms` median and `15.03 ms` p99 on atomic saves, `0.9` to `1.4 ms` lag after a 400-file `git checkout`, `O(1)` file descriptors at `7` FDs regardless of open buffer count).
- **Storm control.** Because macOS 27.2.1 `fseventsd` chunks file-level bursts into ~30-path IPC batches regardless of `latency`, coalesce and deduplicate dirty paths in-flight on a bounded background queue before issuing coordinated reads.
- **Safe reload and echo suppression.** Pre-record temporary file `(st_ino, sha256)` via `fstat()` before `rename()` inside `NSFileCoordinator`. Background coordinated reads compare `(st_ino, sha256)` against `BufferSyncState` to drop self-save echoes (`0` spurious reload loops), auto-reload clean buffers, and transition dirty buffers to `.conflict` without overwriting memory.
- **Rejected alternatives.** Per-buffer `NSFilePresenter` suffers a `1.07 s` `filecoordinationd` floor on external uncoordinated writes and `git checkout`. Per-buffer `kqueue` burns `O(N)` file descriptors (`+200` FDs at 200 buffers) and requires re-arming on every atomic rename.

### 2.5 Workspace switching state retention (Spike 4)

Measured during throwaway Spike 4 across 50 rapid switches on 6 Workspaces holding 50,000-line documents.

- **Retention policy.** Keep live TextKit 2 stacks warm in an LRU pool capped at 6 to 8 Workspaces (`0.66 ms` p50, `1.02 ms` p99 switch latency, `~6.8 MiB` per warm 50k-line stack, well inside an `8.33 ms` 120 Hz frame budget).
- **Dehydration safety valve.** Above the warm LRU cap, dehydrate older Workspaces to hot `UTF8GapBuffer`, symbol snapshot, workspace-owned `UndoManager` controller, and `(scrollY, selectionUTF16Range)`.
- **Required macOS 27.2.1 teardown hygiene.** Never drop a TextKit 2 `NSTextView` passively (measured `+926 MiB` leak over 50 switches). Explicitly clear `textStorage`, call `removeTextLayoutManager`, nil `textContainer` and `documentView`, and pool empty `NSTextView` shells to avoid AppKit's `rc=3` shell retention. Restore deep-line scroll positions via `window.layoutIfNeeded()`, `ensureLayout`, `scrollRangeToVisible`, and exact `savedScrollY` pinning.

### 2.6 Fuzzy search and frecency ranker (Spike 5)

Measured during throwaway Spike 5 across 80 labeled queries over 35,000 repository paths.

- **Algorithm.** Two-stage index and ranker over precomputed flat `rawBytes`, `lowerBytes`, 64-bit ASCII presence bitmasks, and basename byte offsets:
	1. Stage 1 rejects non-matching paths via bitwise mask and fast subsequence scan (`93.83%` rejection rate, `39.7x` fewer DP cells).
	2. Stage 2 scores surviving paths using affine-gap DP with path-separator, word-separator, camelCase, consecutive, and basename bonuses plus 72-hour half-life exponential-decay frecency (`90.0%` Top-3 accuracy across 80 labeled queries over 35,000 paths).
- **Concurrency.** Run single-core below ~2,000 survivors (`0.384 ms` median) and fan out across 4 performance cores via `DispatchQueue.concurrentPerform` above that threshold (`0.132 ms` p50, `2.530 ms` p99).

### 2.7 AppKit keyboard dispatch and Command Palette truth (Spike 6)

Measured during throwaway Spike 6 across 15 international, dead-key, and CJK IME cases plus 35 menu-to-palette validation checks.

- **Hybrid dispatch (Option C, `15/15` pass).**
	- Dynamic `NSMenu` items own all `Cmd`-modified chords bound to `@objc` responder actions, producing native menu-bar flashing and automatic `validateUserInterfaceItem(_:)` gating.
	- The Command Palette queries the exact same `CommandRegistry` via `NSApp.target(forAction:to:from:)` and `validateUserInterfaceItem(_:)` (`35/35`, 100% validation parity across editor, outline, palette, and empty workspace focus states).
	- Non-`Cmd` key events (UK and German Option-key combinations, dead keys, and Escape, Return, and arrows during active CJK IME `hasMarkedText()`) pass unaltered through `NSTextInputContext` first. `Cmd` shortcuts that mutate or copy editor text check `!hasMarkedText()` before executing.

### 2.8 Instrumentation

Wire `OSSignposter` intervals on four hot paths (disabled or low-overhead when no trace is attached):

1. `edit -> parse -> layout -> frame`
2. `FSEvents -> Worktree diff -> coordinated reload`
3. `Cmd+T query -> filter -> rank`
4. `Workspace switch -> first interactive frame`

---

## 3. Non-negotiable acceptance oracles

Implementation is complete only when every oracle below passes on the real application binary and test suites.

1. **Lossless Git oracle.** Opening, concealing and revealing, editing and undoing, switching Workspaces, toggling view modes, and saving across the hostile corpus (`hostile_crlf.md`, `hostile_mixed_eol.md`, `hostile_bom_no_trailing_nl.md`, `hostile_unicode.md`, `gfm_edge_cases.md`) yields byte-identical SHA-256 hashes (`git diff --exit-code`). A 1-character edit yields a 1-line minimal `git diff`. Permissions and `xattr` survive atomic save.
2. **Incremental CST and Document Symbols oracle.** 10,000 randomized UTF-8, IME, fence, and undo edits produce S-expression-identical block and per-node inline `TSTree` outputs compared to cold parses (`0` mismatches). Heading extraction matches CommonMark 0.31.2 fixtures (excluding documented `EXTENSION_MINUS_METADATA` YAML frontmatter behavior) and `7/7` GFM edge cases.
3. **TextKit 2 and Instruments (`xctrace`) oracle.** Zero `willSwitchToNSLayoutManagerNotification` and zero `unsupportedAttributeAddedNotification` deliveries. On `hostile_50k.md`, p99 keystroke-to-display latency stays under `16 ms` (target under `8.33 ms`), zero scroll hitches exceed `16.67 ms`, `NSTextLayoutFragment` instantiation stays strictly viewport-scoped, and vertical scroll jump is `0.00 pt` when entering or leaving concealed spans whose reveal does not change line wrap count.
4. **Worktree and filesystem oracle.** Reach `100%` parity with `git check-ignore` across nested `.gitignore` files, `!` negations, and `.git/info/exclude`. Terminate symlink loops cleanly. Pass the 400-file `git checkout`, atomic-rename, 50-save echo storm, and concurrent dirty-buffer torture suite with zero main-thread I/O blocks, zero TSan races, zero ASan errors, zero reload loops, and zero lost edits.
5. **Switcher and Workspace oracle.** Stay under `10 ms` p99 for fuzzy and frecency search over 35,000 paths while beating baseline Top-3 accuracy (`>= 85%` Top-3). Complete 50 rapid switches across 6 Workspaces in under `50 ms` each (target under `8.33 ms` on warm hits) with exact scroll, selection, and undo restoration and flat `phys_footprint` and `lsof` FD counts.
6. **Native AppKit and Accessibility oracle.** Keep UK and German Option keys, dead keys, and CJK IME composition unbroken. Expose concealed prose cleanly to VoiceOver and Accessibility Inspector without raw Markdown markers. Share 100% responder-chain `validateUserInterfaceItem` truth across keyboard shortcuts, native `NSMenu`, and Command Palette in every focus state.

---

## 4. Out of scope

- Rich-text or AST-serialized storage formats (Markdown remains plain text on disk).
- Side-by-side HTML preview panes or WebKit views.
- Multi-window Workspaces or split-pane multi-editor grids in v1.
- Silent auto-save or cloud synchronization.
- Third-party plugin or scripting runtimes.
- Full Git client UI (staging, committing, diffing repositories outside external-edit conflict diff).

---

## 5. Visual evidence index

Throwaway spike code, `.build/` caches, and raw benchmark dumps stay outside this repository. These seven screenshots capture the verified TextKit 2 invariants and locked UI targets:

- **TextKit 2 concealment comparison.** [spike1_conceal_comparison.png](evidence/spike1_conceal_comparison.png)
- **TextKit 2 Unicode and ZWJ emoji hit-test.** [spike1_unicode_hit_test.png](evidence/spike1_unicode_hit_test.png)
- **Concealment construct scope (Option 2).** [ui_concealment_modes.png](evidence/ui_concealment_modes.png)
- **Technical IDE chrome mode.** [ui_chrome_ide.png](evidence/ui_chrome_ide.png)
- **Monospace Writer chrome mode.** [ui_chrome_mono.png](evidence/ui_chrome_mono.png)
- **Dirty-buffer external-edit banner (Variant A).** [ui_dirty_buffer_variants.png](evidence/ui_dirty_buffer_variants.png)
- **Quick Switcher and Command Palette.** [ui_switcher_palette.png](evidence/ui_switcher_palette.png)

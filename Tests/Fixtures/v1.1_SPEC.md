# Galley v1.1 specification

Locked v1.1 specification extending [docs/v1/SPEC.md](../v1/SPEC.md).

Galley v1.1 builds directly on the v1.0 release (`PR-01` through `PR-16`). All v1.0 architecture boundaries, TextKit 2 invariants, lossless file guarantees, performance budgets, and six non-negotiable acceptance oracles in [docs/v1/SPEC.md](../v1/SPEC.md) remain in full force unless explicitly extended below.

---

## 1. Locked v1.1 product decisions

### 1.1 Chrome, badge, and panel copy cleanup

Remove spike- and benchmark-era chrome badges and implementation-leaking copy so the UI reads like a shipping macOS editor while retaining useful live status signals.

- **Technical IDE titlebar (`PathBreadcrumbBar`).**
	- Remove the static `TextKit 2` pill (`engineBadgeView` / `StaticPillBadgeView`).
	- Keep the clickable chrome mode toggle button (`Technical IDE` / `Monospace Writer`), breadcrumb path segments, and dirty indicator.
- **Floating Outline popover (`FloatingOutlinePopoverView`).**
	- Remove the redundant `⌘ ⇧ \` shortcut keycap group from the popover header.
- **Quick Switcher (`QuickSwitcherPanel`).**
	- Remove the `⌘T Quick Switcher` pill from the search header.
	- **Keep** the header telemetry readout (`0.00 ms · 35k`) right-aligned in the search header.
	- Clean up row pills: remove the `Unvisited`, `★ Exact · #1`, and `★ Match · #1` pill capsules. Unvisited rows display no right-side pill or badge; previously visited rows display a quiet, borderless muted recency label (for example `2m ago` or `3× · 2m ago`) without a bordered capsule.
	- Keep the left footer keyboard legend (`↑↓ Navigate   ↵ Open   ⎋ Dismiss`).
	- Replace the right footer algorithm text (`2-Stage DP · 72h Frecency` / `4-Core DP · 72h Frecency`) with a plain match summary (for example `12 matches` when filtering, or blank when the query is empty).
- **Command Palette (`CommandPalettePanel`).**
	- Remove the `⇧⌘P Command Palette` pill, the green `Focus: …` diagnostic pill, and the entire `RESPONDER-VALIDATED ACTIONS` subheader bar so the search bar flows directly into the command list.
	- Replace the left footer text (`Validated via NSUserInterfaceValidations · 100% NSMenu parity`) with keyboard hints mirroring Quick Switcher: `↑↓ Navigate   ↵ Run   ⎋ Dismiss`.
	- Simplify the right footer count (`0/0 Enabled`) to a plain command count (for example `14 commands` reflecting visible enabled commands, or `0 matches` when empty).
	- Clean up command subtitle copy in `CommandPaletteValidationEngine` (for example `Search and run commands` instead of `Search and run responder-validated commands`).

### 1.2 System, Light, and Dark appearance

Galley v1.1 supports macOS System, Light, and Dark appearances across every window, panel, sheet, sidebar, status strip, and editor canvas.

- **Appearance preference (`AppearancePreference`).**
	- Pure enum in `GalleyCore`: `.system` (default), `.light`, and `.dark`.
	- Persisted via `UserDefaults` under a dedicated key (`com.galley.appearancePreference`). `session.json` (`SessionStore`) remains strictly scoped to open Workspaces, active file per Workspace, and exact vertical scroll offset as locked in v1.0 section 1.3.
- **Adaptive palettes.**
	- Remove hardcoded `NSAppearance(named: .darkAqua)` overrides on `MainWindowController`, `FloatingPanelWindow`, `PanelBackdropView`, and `ConflictDiffSheetController`; apply `NSApp.appearance` (`nil` for `.system`, `.aqua` for `.light`, `.darkAqua` for `.dark`).
	- Define paired Light and Dark color tokens across `ChromePalette`, `PanelPalette`, `BannerPalette`, and `GalleyEditorTheme`, using dynamic `NSColor(name:dynamicProvider:)` (or appearance-resolved themes) with accessible contrast in both modes.
	- Update `CALayer`-backed fills and borders (`cgColor`), `NSVisualEffectView` tint overlays, and visible TextKit 2 paragraphs immediately inside `viewDidChangeEffectiveAppearance()` without populating `NSTextLayoutManager.renderingAttributes`.
- **User controls.**
	- Expose **View → Appearance** submenu (`System`, `Light`, `Dark` with active checkmark state) and corresponding Command Palette commands (`Appearance: System`, `Appearance: Light`, `Appearance: Dark`).

### 1.3 Expanded Markdown support (Tier 1)

Extend live concealment, layout fragment decoration, atomic navigation, and Accessibility prose projection to cover six everyday Markdown constructs already parsed by the vendored `tree-sitter-markdown` and `tree-sitter-markdown-inline` grammars (zero grammar changes required).

All six constructs preserve v1.0's same-length `textParagraphWith:` invariant, `0.01pt` + `.clear` delimiter concealment, empty `NSTextLayoutManager.renderingAttributes`, active-node reveal on caret entry, and clean `StrippedProseProjection` output.

1. **Unordered and ordered lists (`list`, `list_item`, `list_marker_minus`, `list_marker_plus`, `list_marker_star`, `list_marker_dot`, `list_marker_parenthesis`).**
	- Apply depth-scaled hanging paragraph indentation (`firstLineHeadIndent` and `headIndent`) so wrapped lines align with item content instead of beneath the list marker.
	- Unordered bullets (`-`, `*`, `+`) conceal the raw ASCII marker when inactive and draw a crisp bullet glyph in `GalleyLayoutFragment`, revealing the raw character when the caret or selection enters that marker.
	- Ordered markers (`1.`, `2)`, etc.) render in muted tabular monospace aligned cleanly with the item's hanging indent.
2. **GFM task lists (`task_list_marker_unchecked`, `task_list_marker_checked`).**
	- Conceal raw `[ ]` / `[x]` (and leading unordered marker when inactive) and draw a rounded checkbox glyph in `GalleyLayoutFragment` (subtle outline when unchecked, accent-filled with checkmark when checked). Moving the caret into the marker reveals raw `- [ ]` / `- [x]`.
	- Completed task item prose (`[x]` / `[X]`) renders dimmed with single strikethrough.
	- Clicking a drawn checkbox or invoking **Toggle Task Checkbox** (`Cmd+L`) flips `[ ]` ↔ `[x]` directly in `NSTextStorage` as one undoable edit without shifting scroll position.
3. **Thematic breaks / horizontal rules (`thematic_break`).**
	- When the caret/selection is outside the thematic break line, conceal raw `---` / `***` / `___` markers and draw a crisp `1 pt` horizontal rule across the prose column in `GalleyLayoutFragment`.
	- Entering the line reveals the raw delimiter text in muted delimiter styling for direct editing.
4. **GFM pipe tables (`pipe_table`, `pipe_table_header`, `pipe_table_delimiter_row`, `pipe_table_row`, `pipe_table_cell`).**
	- Render pipe table lines in monospace (`fencedCodeFont` / `inlineCodeFont`) so pipe columns stay legible and aligned.
	- Render `pipe_table_header` in semibold/bold with subtle header background shading, mute `|` pipe delimiters and the `pipe_table_delimiter_row` (`|---|---|`), and draw a subtle rounded table card border in `GalleyLayoutFragment` reusing `.single` / `.first` / `.middle` / `.last` fragment edges.
	- Continue running inline concealment (`**bold**`, `*italic*`, `` `code` ``, `[link](url)`) inside `pipe_table_cell`.
5. **YAML and TOML frontmatter (`minus_metadata`, `plus_metadata`).**
	- Render leading frontmatter blocks in a quiet monospace card in `GalleyLayoutFragment` with dimmed `---` / `+++` fence lines and subtly differentiated key styling.
	- Never run inline Markdown concealment inside frontmatter so keys, colons, and URLs remain literal.
6. **Autolinks (`uri_autolink`, `email_autolink`) and backslash escapes (`backslash_escape`).**
	- Autolinks style the address in link color with underline and conceal `<` and `>` when inactive, revealing them on caret entry.
	- Backslash escapes (`\*`, `\[`, `\_`, etc.) conceal the leading `\` when inactive and reveal it when the caret enters the escape sequence; `StrippedProseProjection` omits the hidden `\`.

### 1.4 `Cmd+Click` link following and clickable task checkboxes

- **Normal click stays unchanged.** Plain clicking inside a link still places the caret and reveals raw `[text](url)` delimiters per v1.0 section 1.1.
- **`Cmd+Click` link following.**
	- Holding `Cmd` and clicking a link (`inline_link`, `full_reference_link`, `collapsed_reference_link`, `shortcut_link`, `uri_autolink`, or `email_autolink`) resolves the destination via a shared pure `LinkTargetResolver` in `GalleyCore` (sharing `link_reference_definition` resolution with `MarkdownRichTextExtractor`).
	- **Routing rules:**
		- External URLs (`http://`, `https://`, `mailto:`, and other explicit schemes) open via `NSWorkspace.shared.open(_:)`.
		- Same-file heading anchors (`#github-slug`) jump the caret and scroll cleanly to the matching `DocumentSymbol` in the active buffer.
		- Relative file links (`./guide.md`, `docs/arch.md`, `docs/arch.md#layout`) resolve relative to the active file's directory (rejecting non-existent paths gracefully without crashing), open the file in the active Workspace (or as a standalone file outside a Workspace), and jump to `#anchor` if present.
	- **Hover affordance.** Moving the pointer over a resolvable link while holding `Cmd` (or pressing/releasing `Cmd` over a link) switches to `NSCursor.pointingHand`.
	- **Keyboard parity.** Add **Follow Link** (`Cmd+Return`) to `CommandRegistry` to trigger the same resolution for the link under the caret.
- **Task checkbox click.** Plain clicking the drawn checkbox hit-rect on a task list line toggles `[ ]` ↔ `[x]` without requiring `Cmd`, keeping focus in the editor and registering an undoable edit.

### 1.5 Markdown editing helpers

Pure edit-plan transforms live in `GalleyCore` (`MarkdownEditAssistant`), respecting `DocumentMetadata.lineEndingProfile` and branded `UTF16Range` offsets, and run through `NSTextView`'s undoable text-replacement path.

- **Smart `Enter` continuation.**
	- Pressing `Return` (when `!hasMarkedText()`) on an unordered list item (`- `, `* `, `+ `), ordered list item (`1. ` → `2. `, `1) ` → `2) `), task list item (`- [ ] ` / `- [x] ` → `- [ ] `), or blockquote (`> `, `> > `) automatically inserts the matching continuation prefix with the buffer's active line ending.
	- Pressing `Return` on a list or blockquote line whose content after the prefix is empty clears that line's prefix instead of repeating it and leaves a blank line below the list or quote, so that the text typed next is not part of it.
- **List indentation (`Tab` and `Shift+Tab`).**
	- On list items (single line or multi-line selection of list lines, when `!hasMarkedText()`), `Tab` indents by 2 spaces (or the item's existing indent unit) and `Shift+Tab` outdents by one level without disturbing cursor affinity.
	- Outside list lines, `Tab` keeps standard text insertion behavior.
- **Formatting wrap/unwrap commands.**
	- Registered in `CommandRegistry`, exposed under **Edit → Format**, overridable via `~/.config/galley/keymap.json`, and strictly gated by `!hasMarkedText()`:
		- `Cmd+B` — **Bold** (`**…**`)
		- `Cmd+I` — **Italic** (`*…*`)
		- `Cmd+E` — **Inline Code** (`` `…` ``)
		- `Cmd+K` — **Insert Link** (`[selection](url)`, auto-filling URL if pasteboard holds an `http(s)` URL or placing caret inside `()`)
		- `Cmd+Shift+X` — **Strikethrough** (`~~…~~`)
		- `Cmd+L` — **Toggle Task Checkbox** (`- [ ]` ↔ `- [x]`, or converts a plain list item `- item` to `- [ ] item`)
	- Wrapping toggles cleanly (invoking **Bold** on already-bold text unwraps `**` delimiters) and preserves a single undo step.

### 1.6 In-document Find & Replace

- **Pure search engine (`DocumentSearchEngine` in `GalleyCore`).**
	- Searches `UTF8GapBuffer` directly, returning sorted `UTF16Range` matches with optional **Case Sensitive**, **Whole Word**, and **Regular Expression** modes.
	- Invalid regular expressions return a typed error state for inline bar feedback without throwing or crashing.
- **Inline Find bar (`FindBarView`).**
	- Pinned non-blockingly at the top of `GalleyEditorScrollView`, stacking cleanly with `ConflictBannerView` inside `tile()`.
	- Contains search field, live match readout (`3 of 18`, `No matches`, or regex error indicator), Previous (`Shift+Return` / `Cmd+Shift+G`) and Next (`Return` / `Cmd+G`) buttons, `Aa` (case), `\b` (whole word), and `.*` (regex) toggles, expandable Replace row (**Replace** and **Replace All** as one `UndoManager` group), and close (`Esc`, restoring exact prior editor focus).
	- Pre-fills the search query with the current single-line editor selection when opened via `Cmd+F` or `Cmd+Opt+F`.
- **TextKit 2 highlight rendering (Oracle 3 compliant).**
	- Never call `NSTextLayoutManager.setRenderingAttributes`. Draw subtle translucent highlight rects for **visible matches only** (distinguishing the active match from secondary matches) directly inside `GalleyTextView` background drawing via `enumerateTextSegments` so `hasEmptyRenderingAttributes()` stays `true` at all times.
	- Stepping onto a match scrolls it smoothly into view and reveals any concealed Markdown span containing the match.

### 1.7 File creation, Save As, and unsaved-changes confirmation

- **`New File` (`Cmd+N`).**
	- Creates a fresh untitled scratch buffer (`Untitled.md` default save suggestion).
	- When a Workspace folder is currently open, the new untitled buffer opens cleanly and remembers that Workspace folder as its default directory when saving via `Cmd+S` / `Save As…`.
- **`Save` (`Cmd+S`) on untitled buffers & `Save As…` (`Cmd+Shift+S`).**
	- `Save` (`Cmd+S`) is enabled for untitled buffers and routes directly to `Save As…` (`NSSavePanel`).
	- `Save As…` (`Cmd+Shift+S`) presents `NSSavePanel` pre-populated with the current file's directory (or active Workspace root when untitled) and suggested filename, writes atomically via `CoordinatedDocumentIO` preserving `DocumentMetadata`, rebinds the active editor and Workspace session to the new URL, refreshes breadcrumb/titlebar/Worktree sidebar/FSEvents tracking, and transitions `BufferSyncState` to `.clean`.
- **Unsaved-changes confirmation.**
	- Closing a dirty buffer/Workspace (`Cmd+W`) or terminating Galley (`Cmd+Q`) while any open buffer has unsaved edits presents a native **Save / Don't Save / Cancel** confirmation sheet (`NSAlert` sheet modal on the main window).
	- Choosing **Save** saves (prompting `NSSavePanel` if untitled) before completing the close/quit; choosing **Cancel** aborts the close/quit cleanly. Automated CLI probe/smoke flags (`--smoke-exit`, `--*-live-probe`, `--hold-seconds`) bypass interactive prompts.

### 1.8 v1.1 keymap additions

All new commands register in `CommandRegistry`, follow Option C `Cmd`-chord routing, obey `~/.config/galley/keymap.json` overrides, and validate identically across `NSMenu`, keyboard shortcuts, and Command Palette.

| Shortcut | Command (`CommandId`) | Category | Menu location |
| --- | --- | --- | --- |
| `Cmd+N` | `newFile` (**New File**) | `.file` | **File** |
| `Cmd+Shift+S` | `saveDocumentAs` (**Save As…**) | `.file` | **File** |
| `Cmd+F` | `findInDocument` (**Find…**) | `.navigation` | **Edit → Find** |
| `Cmd+Opt+F` | `findAndReplaceInDocument` (**Find and Replace…**) | `.navigation` | **Edit → Find** |
| `Cmd+G` | `findNextMatch` (**Find Next**) | `.navigation` | **Edit → Find** |
| `Cmd+Shift+G` | `findPreviousMatch` (**Find Previous**) | `.navigation` | **Edit → Find** |
| `Cmd+B` | `toggleBold` (**Bold**) | `.editing` | **Edit → Format** |
| `Cmd+I` | `toggleItalic` (**Italic**) | `.editing` | **Edit → Format** |
| `Cmd+E` | `toggleInlineCode` (**Inline Code**) | `.editing` | **Edit → Format** |
| `Cmd+K` | `insertLink` (**Insert Link**) | `.editing` | **Edit → Format** |
| `Cmd+Shift+X` | `toggleStrikethrough` (**Strikethrough**) | `.editing` | **Edit → Format** |
| `Cmd+L` | `toggleTaskCheckbox` (**Toggle Task Checkbox**) | `.editing` | **Edit → Format** |
| `Cmd+Return` | `followLink` (**Follow Link**) | `.navigation` | **Navigate** |
| *(none)* | `setAppearanceSystem` (**Appearance: System**) | `.view` | **View → Appearance** |
| *(none)* | `setAppearanceLight` (**Appearance: Light**) | `.view` | **View → Appearance** |
| *(none)* | `setAppearanceDark` (**Appearance: Dark**) | `.view` | **View → Appearance** |

---

## 2. Architecture and invariant extensions

### 2.1 Module boundary (`GalleyCore` vs `GalleyApp`)

`GalleyCore` remains strictly pure Swift with zero `AppKit` or `Cocoa` imports:

- `Sources/GalleyCore/Domain/`: `AppearancePreference`, new `CommandId` cases, `.editing` `CommandCategory`.
- `Sources/GalleyCore/Concealment/`: extended `ConcealedDelimiterKind`, `SemanticSpanKind`, `ListItemDescriptor`, `TaskCheckboxDescriptor`, `PipeTableDescriptor`, `FrontmatterDescriptor`, and `ThematicBreakDescriptor` inside `ConcealmentPlan` and `StrippedProseProjection`.
- `Sources/GalleyCore/Links/`: pure `LinkTargetResolver` and shared `LinkReferenceDefinitionIndex` (reused by `MarkdownRichTextExtractor` so reference-link parsing has one source of truth).
- `Sources/GalleyCore/Editing/`: pure `MarkdownEditAssistant` (smart Enter, list indent/outdent, wrap/unwrap transforms, task checkbox toggle).
- `Sources/GalleyCore/Search/`: pure `DocumentSearchEngine` (`DocumentSearchOptions`, `DocumentSearchMatch`, `DocumentSearchResult`).

`GalleyApp` owns the AppKit and TextKit 2 presentation and interaction shell:

- Adaptive palettes (`ChromePalette`, `PanelPalette`, `BannerPalette`, `GalleyEditorTheme`) and `AppearanceController`.
- Extended `GalleyContentStorageDelegate` and `GalleyLayoutFragment` for Tier 1 Markdown rendering.
- `GalleyTextView` `Cmd+Click` link following, `Cmd`-hover cursor tracking, clickable task checkboxes, smart Enter/Tab delegation, formatting responder actions, and visible-only Find match highlight drawing.
- `FindBarView` stacked with `ConflictBannerView` inside `GalleyEditorScrollView`.
- `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, `MainMenuBuilder`, and `MainWindowController` responder validation for every new `CommandId` plus `NSSavePanel` and unsaved-changes sheet coordination.

### 2.2 Preserved v1.0 invariants

- **TextKit 2 strictness.** Zero `willSwitchToNSLayoutManagerNotification`, zero `unsupportedAttributeAddedNotification`, never access `textView.layoutManager`, and keep `NSTextLayoutManager.renderingAttributes` strictly empty even when Find highlights, pipe tables, frontmatter, lists, and checkboxes are active.
- **Same-length concealment.** Every new Tier 1 construct (`thematic_break`, list/task markers, autolink `<`/`>`, backslash `\`) keeps raw Markdown 1:1 in `NSTextStorage` and collapses inactive tokens via `0.01pt` + `.clear` inside `textParagraphWith:`.
- **IME and international keyboard safety.** Option C routing remains untouched; smart Enter, Tab/Shift+Tab list indent, formatting wrap chords, Find/Replace mutations, and Save all verify `!hasMarkedText()`.
- **Responder-chain command parity.** Every new `CommandId` is wired into `CommandRegistry`, `MainMenuBuilder`, `GalleyPaletteCommandGate`, `GalleyInputCoordinator`, and `CommandPaletteValidationEngine`, maintaining `100%` parity across all focus contexts (`CommandId.allCases.count * 6` checks in `OraclesTests`).

---

## 3. v1.1 Acceptance Oracles

v1.1 is ready to ship only when all six v1.0 acceptance oracles in [docs/v1/SPEC.md](../v1/SPEC.md) continue to pass **plus** the v1.1 additions below:

1. **Chrome & Copy Oracle.** `TextKit 2`, `⌘T Quick Switcher`, `⇧⌘P Command Palette`, `Focus: …`, `RESPONDER-VALIDATED ACTIONS`, `Validated via NSUserInterfaceValidations`, `2-Stage DP` / `4-Core DP`, `Unvisited`, and Floating Outline `⌘ ⇧ \` keycaps are absent from the live UI; Quick Switcher retains `0.00 ms · 35k` header telemetry and clean visited-only recency labels; Command Palette footer displays `↑↓ Navigate   ↵ Run   ⎋ Dismiss`.
2. **Appearance Oracle.** Switching between System, Light, and Dark updates window chrome, editor canvas, panels, conflict banner, and diff sheet live with zero stale `CALayer` colors, zero TextKit 1 fallbacks, and empty `renderingAttributes`.
3. **Tier 1 Markdown Oracle.** Lists (nested unordered/ordered), GFM task lists, thematic breaks, pipe tables, YAML/TOML frontmatter, autolinks, and backslash escapes conceal/reveal cleanly with `0` invariant violations, clean Accessibility prose (`StrippedProseProjection`), `0.00 pt` same-wrap toggle scroll jump, and `<= 16.0 ms` p99 typing latency on `hostile_50k.md` (target `<= 8.33 ms`).
4. **Navigation, Editing & Find Oracle.** `Cmd+Click` and `Cmd+Return` resolve external URLs, `#heading` anchors, and relative `.md` links accurately; clicking checkboxes and `Cmd+L` toggle `[ ]` ↔ `[x]` with 1-line minimal `git diff`; smart Enter, Tab/Shift+Tab, and formatting chords pass all international/IME safety tests; Find & Replace completes search on `hostile_50k.md` under `10 ms` p99 with empty `renderingAttributes` and single-undo `Replace All`.
5. **File Lifecycle Oracle.** `Cmd+N` creates an untitled buffer defaulting `Cmd+S` to the open Workspace folder; `Cmd+Shift+S` writes atomically preserving `DocumentMetadata` and rebinds watcher/sidebar state; `Cmd+W` and `Cmd+Q` prompt **Save / Don't Save / Cancel** for dirty buffers without losing edits.
6. **Full Command Parity & Sanitizer Oracle.** `100%` `NSMenu` ↔ `CommandPalettePanel` validation parity across all v1.0 + v1.1 `CommandId` cases in every focus context, `0` TSan races, `0` ASan errors, and clean `scripts/verify-oracles.sh` + `scripts/xctrace-audit.sh` pass.

---

## 4. Out of scope for v1.1

All v1.0 section 4 exclusions remain out of scope (rich-text storage formats, WebKit preview panes, multi-window or split-pane grids, silent auto-save, plugins, full Git client UI), plus the following Tier 2 Markdown features explicitly deferred beyond v1.1:

- Indented code block special styling and link reference definition concealment/styling.
- GFM Callouts / Alerts (`> [!NOTE]`, `> [!WARNING]`, etc.).
- Inline HTML tag / HTML block styling and HTML entity rendering (`&mdash;`).
- LaTeX math span rendering (`$...$`, `$$...$$`).
- Syntax highlighting inside fenced code blocks.

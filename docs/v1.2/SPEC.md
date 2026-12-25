# Galley v1.2 specification

Extends [docs/v1/SPEC.md](../v1/SPEC.md) and [docs/v1.1/SPEC.md](../v1.1/SPEC.md).

**Goal.** You can open, scroll, select, edit and save a document, and Galley never loses your place or your text.

v1.2 repairs. It adds one feature, crash recovery (1.6), and three small commands, **Save a Copy…**, **Paste as Is** and **Convert to UTF-8**. Everything else makes something that already exists work the way it looks like it should. New features start in [v1.3](../v1.3/SPEC.md).

**Decided by the operator on 2026-12-22**

1. macOS 15 becomes the minimum, starting with v1.1.1 (1.15).
2. This ships as three releases. Each one goes out as soon as it is ready.

| Release | What it brings | Sections |
| --- | --- | --- |
| v1.1.1 | No skipped text, no freeze or crash from a document, tests before every release | 1.1, 1.12, 1.15 |
| v1.2 | The operator's other points, issues #41 to #49 except #47, and everything that loses text | 1.2 to 1.11 |
| v1.2.1 | Folders and links from strangers, damaged bytes, Replace All, table columns | 1.13, 1.14 |

An item is in this document for one of these reasons.

1. The operator reported it, or it is one of the open issues #41 to #49.
2. It loses or damages text.
3. It freezes or crashes Galley, or keeps a file or folder from opening.
4. It shows, copies or opens something other than what the file says.
5. The other work can't land safely without it.

Line numbers are v1.1.0 (`f2b6f69`). Measurements are from macOS 27.2.1 on an Apple M5. "Prototype" means that throwaway code did what is described here. As in v1, prototype code stays outside this repository. All decisions of v1 and v1.1 stay in force, except those listed in section 2.2.

---

## 1. Locked v1.2 product decisions

### 1.1 Scrolling shows every line, and typing never freezes (v1.1.1)

**What happens today.** Scroll down a document you just opened. About halfway the page goes blank, and then the text continues more than a screen further down. Less often, Galley freezes for good while you type, undo or jump. Memory then grows by about half a gigabyte per second, and all unsaved text is lost. In a random editing test 5 of 160 sessions froze, all in documents of 85 to 210 paragraphs.

**Cause.** `pruneOffscreenLayoutFragmentsIfNeeded` (`GalleyEditorController.swift:2120`) throws away finished layout on every scroll step. Real heights turn back into guesses, and the text moves under the reader. The freeze is a TextKit 2 bug in `_estimatedTextLocationForVerticalOffset`. Other apps report it too. The pruning makes it more likely.

- **Delete the pruning.** Remove `pruneOffscreenLayoutFragmentsIfNeeded`, `isPruningOffscreenFragments` and `offscreenActiveRanges`. Do not replace them with a gentler version. Any version takes layout away from text the reader is about to see.
- **Keep shorter documents fully laid out.** Up to 100,000 characters, about 1,000 lines of normal text, `GalleyTextView` keeps the layout of the whole document. It asks for it before each viewport layout, in a `layout()` override and in `layoutVisibleViewport`. Longer documents still lay out only what is near the screen.
	- Both parts are needed. Without the pruning, 1 of 160 sessions still froze. With both, none of 320 did.
	- Short documents also get an exact scroll bar and exact jumps from this.
	- At the limit, normal text opens about 80 ms later and a key press takes about 1 ms longer. A document of many short lines pays about 5 ms for each key. One such document, with 2,840 lines, had a p99 of 17.6 ms, just over the 16 ms of v1. That is accepted.
	- While a window edge or the sidebar divider is dragged, lay out only the screen, and the whole document once when the drag ends. At the limit, each step would otherwise take 66 to 227 ms. This pause was not tried.
- **Kept layout must stay true.** An edit can change how text far below looks, for example when you type an opening code fence at the top. `EditorDocumentState` refreshes only the lines around the screen, and nothing refreshes the others when they scroll into view. v1.1.0 has this fault already. With the whole document laid out, one case gets worse. `EditorDocumentState.applyCharacterEdit` (line 379) clips the changed blocks to the lines near the screen. Do not clip them. In a prototype, a fence typed at the top of a 663 paragraph document left 591 paragraphs with the wrong look before, and one after, whose height was 1 pt off. Fix that one too. The key press that opens the fence takes 60 ms instead of 15 in a 59,000 character document.
- **Memory.** Deleting the pruning costs about 35 MB after scrolling through 6,700 lines of `hostile_50k.md`, and nothing in a normal document.
- **The smaller skip at the very end** of a document you already scrolled probably comes from `offscreenActiveRanges`, which can join two ranges across the text on screen. That link is inferred. The function goes away with the pruning.
- **Accepted.** In a 50,000 line file, 1 of 5,000 wheel steps on the way back up can still skip, and the screen can stay blank after a jump until the next scroll step. The freeze stays possible in documents above the limit. It hit 3 of 640 random sessions there. Crash recovery (1.6) covers that case.

**Done when**
- A test sends real wheel events to a real window, down to the end and back up. It uses `docs/v1/SPEC.md`, `docs/v1.1/SPEC.md`, `README.md` and one uneven document three times as long as the limit, in both view modes. In the first three no line is skipped, no line moves the wrong way, and no step shows an empty screen. The long one may skip once in 5,000 steps. The very end is reached in all four.
- Scroll through a document, go back to the top and type an opening code fence. Every line below looks as in a freshly opened copy. It does again after Undo.
- Six recorded sessions (60, 84, 92, 130, 143 and 201) finish. Five of them freeze on v1.1.0. Session 143 freezes only when the pruning alone is removed. They run in the test suite under a guard that ends the process after 900 MB of growth. Before the release, 300 random sessions in documents below the limit finish without a freeze.

### 1.2 Galley keeps your place

**What happens today.** Galley remembers a place as a number of points from the top. Heights above the screen are guesses, so the same number is other text a moment later.

| You do this in `docs/v1.1/SPEC.md` | Line at the top before | After |
| --- | --- | --- |
| Another app saves the open file | 122 | 80 |
| Make the window narrower | 124 | 76 |
| Toggle the view mode and back | 124 | 82 |
| Quit and start again | 122 | 172 |
| Quit and start again, further down | 180 | an empty page |

- **The rule.** The line at the top stays at the top, at the same height. This holds for a reload from disk, a new window or sidebar width, a view mode change, a relaunch, and a return to an unloaded Workspace.
	- When a banner or the Find bar opens or closes, the text does not move. The bar covers the lines under it.
	- Near the end there can be too little text below to keep the line at its height. Then the end of the text stays at the bottom.
	- Esc in Find still returns to the place before the search, until v1.3 changes it.
- **One way to remember a place.** `ReadingPosition` (`GalleyEditorController.swift:1402`) already stores a paragraph and its distance from the top. Only Find uses it. It becomes the only way to remember a place, and `GalleyEditorController` becomes the only owner of the scroll position.
	- For a drag of the window edge or the sidebar divider, take the position once at the start and use it until the drag ends.
	- Today a missing position sends the reader to the top. In v1.2 it leaves the page where it is.
- **Reload from disk.** Map the position, the caret and the selection through `BufferDiff`, so that text added above does not move the reader.
	- If the line is gone, use the next line that survived, or else the last one before it.
	- When `BufferDiff` gives up because the texts differ too much, use the line with the same text that is nearest to the old place. If there is none, keep the same share of the document.
	- **Open.** A prototype held the place in 9 of 12 spots. The other three moved by 74, 95 and 245 pt, and the cause is unknown. Find it first. Mapping through `BufferDiff` has not been tried.
- **Don't show a half-written file.** When the new text is empty, or is only the beginning of the old text, wait about 250 ms and read again before showing it or the conflict bar. A file that was really emptied shows as empty within half a second. Other reloads are not delayed, and a click on **Reload from Disk** never waits. A gap of half a second or more can still show a half-written file. Then the reader's place comes back with the text.
- **Relaunch.** `PersistedActiveFile` gets four optional fields. They are the text offset of the top paragraph, a hash of that paragraph, its distance from the top, and the caret or selection. Today you type on line 1 after a restart, although you see another place.
	- An agent may have changed the file in the meantime. If the paragraph at the offset has another hash, use the nearest paragraph with the right one. If there is none, use the offset, limited to the length of the text. A hash keeps your text out of `session.json`.
	- Keep writing `verticalScrollOffset`, so that v1.1 and v1.2 can read each other's session files. When the new fields are missing, use it. A test confirms that v1.1 drops fields it does not know, because an old offset must not win over a newer number.
- **Going back to a file.** While Galley runs, a Workspace remembers caret and place for each file you had open in it. A link to a heading wins over the remembered place. Opening the file that is already open changes nothing, except that such a link still jumps. Today it reloads the file and clears Undo.
- **The sidebar highlights a file only once it is open.** If it can't be opened, the highlight stays on the file on screen.
- **Delete what this replaces.** `WorkspaceScrollRestorer`, `restoreExactScrollYIfNeeded`, `restoreScrollYAfterFullReplacement`, and every `setFrameSize` that forces a page height. Those forced heights are where the empty page comes from.

**Must not change.** Text stays still when Markdown marks appear or hide. Switching between loaded Workspaces is right already.

**Done when.** For each row of the table and each case in the rule, the same line is at the top within 1 pt. After a restart, typing lands where the caret was, also when ten lines were added above it in between. Existing tests that compare the scroll number change to compare the text (`BannerTests:306` and `:324`, `ChromeTests:669`, `OraclesTests:651`). `DomainModelsTests:244` and `SessionTests:246` check the exact fields of the session file and must allow the new ones.

### 1.3 Outline clicks and heading links land in one place

![Where the same heading lands today, and in v1.2](evidence/outline_landing.png)

**What happens today.** In `docs/release-and-homebrew/SPEC.md` a heading lands anywhere between 24 and 799 pt from the top, depending on where you were. In a document with long tables a click can stop several screens short, 6,944 pt in the worst case. In 252 first clicks, 15 landed at the height of a document's first line.

**Cause.** `jumpToSymbol` (`MainWindowController.swift:1400`) decides once where the heading is, while that is still a guess, and scrolls once. `scrollRangeToVisible` also promises only that the text is somewhere on screen.

- **Where a heading lands.** The top of its first line, not of its letters, stands 24 pt below the top edge of the text, or below the Find bar or banner. This holds for every click, also when the heading was already visible. It is the height at which the first line of a document stands. In a document that fits the window, nothing scrolls.
- **One function for every jump.** `GalleyEditorController.jump(to:placing:)`, with `.top` for outline clicks and `#heading` links and `.center` for Find. It looks the target up again on each step and corrects itself until the text stands still. Find still leaves the page alone when the match is easy to see.
- **Motion.** 180 ms, slowing down. A far jump starts a third of a screen away, so you see the direction. With Reduce Motion there is no motion and the same landing place. The last click wins. Scrolling by hand stops the jump (`willStartLiveScrollNotification`).
- **The last headings.** Leave just enough room below the text for the last heading to reach the top, and no more. A document that fits the window gets no room. A last section taller than the window gets none either.
- **The marked row.** The last thing you moved decides.
	- Move the caret, type or click a heading, and the section with the caret is marked.
	- Scroll, and the marked section is the one of the last heading whose line starts at most 48 pt below the top edge. Above the first heading no row is marked. Page Up, Page Down, Home and End count as scrolling when the caret leaves the screen.
	- During a jump the mark changes once.
	- The outline scrolls to the marked row only when another row becomes marked. Typing never undoes your own scrolling in the outline.
- **Sidebar and floating outline** behave the same. The floating outline still closes after a click when it covers the text.
- **Caret and focus** stay as today. The caret goes to the start of the heading text and the focus goes to the editor. **Copy Path and Heading Reference** still uses the caret.

**Four gaps in the prototype.** Scrolling by hand does not stop a jump yet. Opening and closing the Find bar at the very end moves the text by 70 pt. The first press of End stops at the end of the text, before the extra room. Making the window taller at the end moves the heading until the next click. All four must be closed.

**Done when.** Every heading of `docs/release-and-homebrew/SPEC.md`, of a document with long tables and of one above the layout limit (1.1) lands within 1 pt of 24, on the first click, from the top, the middle, the bottom and the previous heading, in both view modes. A build with all editor changes of this document did this in 288 of 288 clicks. Documents above the limit were not tried. The marked row follows a scroll through the whole document.

### 1.4 Text sits in the middle of its line

Covers the uneven space in code blocks and table rows, and issue #46.

![Space around a code block in Monospace Writer, v1.1.0 and prototype](evidence/space_code_block.png)

![Space in a table row that holds the caret, v1.1.0 and prototype](evidence/space_table_row.png)

**Cause.** TextKit puts all the extra height of a tall line above the letters. Galley pads its cards as if the letters were in the middle. AppKit draws the caret and the selection over the whole line, so they stick out above the letters.

- **How space is measured.** From the top of a capital letter to the edge above, and from the baseline to the edge below. Find highlights already use this rule.
- **Targets**, in points above and below the text.

| Where | v1.1.0 | v1.2 |
| --- | --- | --- |
| Code block, Monospace Writer | 19.5 and 11.5 | 16.5 and 17.0, with 17.5 and 18.0 at the sides |
| Table row with the caret, header | 13.5 and 5.5 | 11.0 and 11.5, with 12 at the left |
| Table row with the caret, body | 13.5 and 5.5 | 10.0 and 10.5, with 12 at the left |
| Frontmatter card (calculated) | 17.0 and 10.0 | 13.0 and 13.0 |
| Caret and selection in body text | 12.0 and 2.65 | 7.0 and 7.0 |
| Caret and selection in code | 11.0 and 3.0 | 7.0 and 7.0 |

The left side of a table row is `tableHorizontalInset` from the theme. It was not measured. The row is as wide as its table, so the space at the right depends on the text and is never less than 12 pt.

- **Draw the text higher and leave the layout alone.**
	- `LineBox(font:multiple:)` in `EditorTheme` says how tall a line is and how much room is above and below the letters. All three are whole points.
	- Paragraph styles set only `minimumLineHeight`. Remove `lineHeightMultiple`. The two disagree today, which puts lines and card borders between pixels.
	- TextKit puts the letters too low. `GalleyLayoutFragment.textRise` says by how much, and drawing lifts them by that amount. Everything drawn next to letters uses the same number. That is line numbers, bullets, checkboxes, hanging marks, the language badge and Find highlights. Remove their own corrections, or they correct twice.
	- Each line of a wrapped heading has its own `textRise`, because a line of only inline code has smaller letters.
	- In Monospace Writer, a first line of code that is too long for the margin ends in `…`. While the caret is in it, the margin shows the part in front of the caret.
- **Not `lineSpacing`.** Issue #46 suggests it. It fixes the caret, but a code block keeps its extra space above, and text below can move when marks appear.
- **Table rows keep their height.** Today the text below a table moves by up to 39 pt when the caret enters or leaves a row. A raw row takes the height of the finished row, unless its Markdown needs an extra line.

**Accepted.** Body lines go from 24.65 to 24 pt, so long documents get up to 2.6% shorter.

**Done when.** A drawing test over every kind of text, in both view modes, finds the space above capitals and below the baseline within 0.5 pt of each other for caret, selection and cards. A code block in Monospace Writer has 16.5 to 18.0 pt on all four sides. A table row with the caret has 10 to 12 pt above, below and at the left. Line numbers, code blocks and quote bars are compared by eye, before and after, as issue #46 asks. The "0.00 pt" oracle of v1 compares where the text below stands, not the scroll number.

### 1.5 You can see what you select

![The same selection in a code block, v1.1.0 and prototype](evidence/selection_code.png)

![The same selection in a table, v1.1.0 and prototype](evidence/selection_table.png)

**What happens today.** The selection is invisible in code blocks, frontmatter and table rows. In a table, a drag selects nothing, and a double-click on one word selects another one.

**Cause.** There are two. AppKit draws the selection under the paragraphs, and Galley's cards are opaque. Finished table rows are one collapsed line for TextKit, and Galley draws their words somewhere else.

- **See-through cards.** The fills of code blocks, frontmatter, raw table rows and inline code become the most transparent color that looks the same on the page (`pageTint(light:dark:)`). AppKit keeps drawing the selection, its color and its gray when the window has no focus. End each card on a whole pixel, because see-through fills that overlap show a seam. Use `revealedDelimiterColor` for the pipes of raw rows, or they vanish in a dark selection. In Dark, code fences and the `---` of frontmatter are as bright, for the same reason.
- **Finished table rows** draw their own selection after the fill and before the text. The color fills the height of the row and runs over the grid line between cells.
- **Only a caret turns a table row into Markdown.** A selection leaves each row as it is, during the drag and after it. A row that already shows its Markdown stays that way. Find still opens a row when it steps to a match in it.
	- With the mouse, the row opens when the button goes up, and only if nothing is selected. No caret is drawn while the button is down. Otherwise the words move away as a drag begins.
- **What gets selected.**
	- A drag selects by character on the words you see. Across rows it reads like text, from the start point to the end of the first row and from the beginning of the last one. It is not a block of cells.
	- `\|` counts as one character, so its backslash is never left behind.
	- A double-click takes the word under the pointer. A triple-click takes the row.
	- `Cmd+C` still copies the exact Markdown between the two ends. `Cmd+Shift+C` copies a real table.
- **Up and Down keep the column** in tables and across blank lines in prose. TextKit 2 loses it in both today. The remembered column resets on any other key, click or edit. With Shift, the prototype is still off by one line where a line wraps. Fix that before release. A step that ends at the very start or end of the text is taken back by one step the other way.
	- Both keys step over the folded `|---|---|` row. Left and Right still open it.
- **One new type.** `GalleySelectionNavigation`, a subclass of `NSTextSelectionNavigation`, turns a pointer position or an x position into the right character. NSTextView then handles drags, double-clicks and Shift+clicks by itself. The early return in `GalleyTextView.mouseDown` goes away.

**Must not change.** Card colors without a selection, `renderingAttributes` (they stay empty), and how inline marks appear when you select them.

**Done when**
- In fenced code, quoted code, frontmatter and raw and finished table rows, in Light and Dark, with and without focus, a selected spot differs from the same spot without a selection by a contrast of at least 1.3. The table header without focus may be 1.2.
- Dragging and double-clicking in a table pick exactly the words under the pointer, at every x position in a row, and no row changes its height.
- Shift+Down three times and Shift+Up three times gives back the starting selection.

### 1.6 Unsaved text survives a crash

**What happens today.** Unsaved text exists once, in memory. After a crash, a freeze or a power cut, everything typed since the last `Cmd+S` is gone. A new note that was never saved is gone completely.

- **A private copy.** `RecoveryStore` in `GalleyCore` keeps one file per document with unsaved text in `~/Library/Application Support/Galley/Recovery/`, readable only by the user. It holds the text, the path, the SHA-256 of the version it is based on, the encoding and the line endings.
- **When it writes.** 2 seconds after the last key, at least every 10 seconds while you type, and when Galley goes to the background. A copy that is there already is also brought up to date when a save begins, so that it is not left older than the file. The save does not wait for it. Off the main thread, through a temporary file and a rename.
- **When it is removed.** After a save, after **Don't Save**, after **Reload from Disk**, and when Undo returns to the saved text. Undo of a reload writes it again. A normal quit leaves the folder empty, except after **Quit Anyway** (below).
- **At the next start** the text opens as unsaved, with a bar that says "Galley closed unexpectedly. This text was not saved." and the buttons **Keep** and **Discard**. If the file changed since, the normal conflict bar shows.
	- It opens in its own Workspace, on its own file. A Workspace that is no longer in the list is added again. A new note opens as a new note.
	- All of it is loaded at the start, also for Workspaces you have not looked at yet, so that quitting asks about it.
	- **Keep** closes the bar, and the text stays unsaved. **Discard** goes back to the file on disk, or empties the new note, as one undo step.
- **Two copies of Galley.** Each writes its process number into its files, and leaves alone the files of a process that is still running.
- **Galley always starts.** If it ended without a normal quit twice in a row, each time within 30 seconds of starting, the next start opens an empty editor. A bar says "Galley did not start properly. Your documents and unsaved text are kept." and offers **Open Them Again**. Nothing is removed from the session or the Recovery folder. Without this, one bad document would stop every start, because Galley now always restores it.
- **A save that never ends (#48).** Today only Force Quit gets you out, and the text is lost. The sheet that appears after one second also offers **Save a Copy…**. When you are quitting, it offers **Quit Anyway** too. The text then stays in the Recovery folder and opens at the next start. **Save As** to another place no longer waits for the stuck save. A `Cmd+S` that has to wait for another save writes the text of the moment it was pressed. When it waits for a **Save As** that fails, it goes to the file the document has.
- **Tests, probes and smoke runs** use a folder given by a flag, never the real one.

**Must not change.** Galley never writes the user's file without a save. The dirty mark and the questions at close and quit stay.

**Done when**
- A script types into a file and into a new note, waits 5 seconds, kills Galley with `kill -9` and starts it again. Both texts are there, and the file on disk still has its old bytes.
- With a document that ends Galley on open, the third start shows the empty editor and the bar.
- With a simulated save that never ends, the text can be saved elsewhere, and **Quit Anyway** brings it back at the next start.

### 1.7 Undo gives your text back

**What happens today.** One click on **Reload from Disk** can throw away an hour of work, and `Cmd+Z` does nothing. A clean file that another app empties or damages replaces the good text on screen, also without Undo. And one `Cmd+Z` after typing removes everything you typed, pauses and paragraphs included. The next letter then ends Redo as well.

- **A reload is one undo step** named "Reload from Disk". Undo brings back the old text, encoding and line endings as unsaved text. Earlier undo steps stay. Each silent reload is a step of its own, because joining them would lose lines that another app had added in between. Only a version that was empty or cut off joins the one after it.
	- Undo of a reload from before a **Convert to UTF-8** (1.14) brings the old encoding back too.
	- Undo and Redo of a reload keep the reader's line, like the reload itself.
	- After Undo, the version Galley just read stays the known version on disk. The next `Cmd+S` writes without a question. If the disk changed again, the conflict bar shows.
	- Redo marks the text as saved only if the disk still holds that version.
	- The base for line endings (1.8) and the recovery copy (1.6) always belong to the text on screen.
- **The safe button leads.** The conflict bar makes **View Diff** the filled button, not **Reload from Disk**. The diff sheet fills none.
- **Typing during a reload is kept (#42).** `reloadFromDisk()` remembers `editRevision`, reads the file without registering it, and compares. If you typed in between, the text stays and the bar shows again with the version just read. Galley does not block typing, because a network share that hangs would lock the editor.
- **Typing is undone in steps.** A step ends after a pause of 1 second, after a line break, between typing and deleting, and when a letter follows `.`, `!` or `?` and a space. Moving the caret, a paste (also with `Ctrl+Y`), a command and a save end it too. A suggestion from macOS that nobody took leaves no step and never counts as text, also not for a save, a reload or the recovery copy. After Undo or Redo the caret goes to the change, and the change is on screen. Undo of a Return that replaced a selection selects it again.

**Must not change.** Opening another file starts with an empty undo history. Each command stays one step. A composition (dead key, Japanese input) stays one step.

**Done when.** Tests cover Undo and Redo after a clicked reload, Undo after another app emptied a clean file, a save after each of them, text typed while a slow disk answers, and each rule for typing steps. `BannerTests:308` expects an empty history today and has to change.

### 1.8 Saving keeps everything that belongs to the file

- **Links (#41).** `Cmd+S` follows a symbolic link to the last file and writes there. Every link stays a link.
	- When the target file is missing, Galley creates it where the link points. When its folder is missing, or the links go in a circle, the save fails with a message and nothing changes.
	- `AtomicFileWriter.followingLinks(_:)` runs before the file coordination starts. Save As uses it too.
	- A stranger's folder can hold a `README.md` that is a link to `~/.zshrc`. When a link in an open folder leads outside that folder, the title shows the real path. The first save asks "This is a link to ~/.zshrc. Save there?". After **Save**, Galley doesn't ask about that link again until it quits, in any Workspace, unless the link leads to another file by then.
	- When a link leads to the open file, Galley also watches that link, any further link on the way, and the real file. The extra watcher checks only that document and never walks a folder. When a link changes, Galley shows the file it leads to now, and watches that one.
- **Mixed line endings (#43).** Compare at save time. Keep the text as it was last read or saved, and run `BufferDiff` between it and the text on screen (`LineEndingBase` in `GalleyCore/Codec`).
	- An untouched line keeps its ending. A changed line keeps the ending of the line it replaced. A new line gets the ending of the line above it, or of the line below at the top of the file.
	- The issue suggests moving endings along with each edit. That breaks Undo, which works today.
	- Files with one kind of ending pay nothing for this. The comparison runs on the file queue. Above 4,096 changed lines `BufferDiff` gives up, and lines in that block are matched by order, as today.
- **What else a save keeps.** The creation date, access rules (ACL), and the permissions the file has now, not those from when it was opened. A read-only file is refused with a message that says so.
- **Writes in place.** A file with a second name (hard link), or in a folder you may not write to, is written in place, after its text went into the Recovery folder (1.6). That copy stays until the write has ended, also when the document goes on in another file or you choose **Quit Anyway**. A write that is interrupted leaves a damaged file, and the next start then offers the full text. This lands after crash recovery. Until then such files save as they do today.
- **Power loss.** After the rename, ask the disk to finish with `F_FULLFSYNC`, on the file queue. It took 3.7 ms at the median for 200 KB. In a simulated power cut, the old text came back up to 15 seconds after a save.
- **None of this may stop a save.** Some network shares and USB disks know no access rules, creation dates or `F_FULLFSYNC`. An error from one of these never fails the save, because the text is already written.
- **Ctrl+Return** inserts a normal line break. Today it writes the invisible character U+2028 into the file.

**Must not change.** A file that is only opened and saved stays byte-identical. A failed normal save leaves the old file whole and no temporary file behind. If Galley ends in the middle of a save, a later start removes the temporary file with its first save in that folder, once the file is a day old and when the folder is open as a Workspace. When a write in place fails, the new text is in the Recovery folder, and Galley says so.

**Done when.** Tests cover each item above. A test can't cut the power, so it checks that the sync is called after the rename and before the save is reported as done. One word changed in a file with mixed endings and in a linked file gives a diff of one line. On a disk image without access rules, every save works.

### 1.9 Lists, code and paste hold together

v1.1 taught Return and Tab about markers, but only for the simplest line. v1.2 states one rule, and every key follows it.

**An item is its marker line plus everything in it.** That is its wrapped lines, later paragraphs, code, tables, quotes and child items.

**Tab and Shift+Tab move whole items (#44).**

1. With a caret, the item whose marker line holds it moves. With the caret in a later paragraph or in code inside an item, Tab does what it does outside a list. With a selection, every item whose marker line it touches moves. A selection that ends at the very start of a line does not touch that line.
2. `Tab` makes the item the last child of the item above it on the same level. Without such an item nothing changes. Selected siblings stay siblings. If the first selected item can't move, none does.
3. `Shift+Tab` lines the item up with its parent. What followed it inside the old parent now belongs to it, after the children it already has. In a selection, items at the top level stay and deeper ones move out one level.
4. All lines of an item move by the same number of columns, with spaces or tabs as the list already uses. Blank lines and wrapped lines without indentation do not move. The text of code lines does not change, tabs included.
5. The moved item gets the next number of the list it joins. If it starts a list, it gets 1. The list it left is counted again without a gap, from the number it started with. A list that a bullet cuts in two counts on. When an item now holds the text between two lists, they are one list and count as one. Its own children keep their numbers. A list numbered `1. 1. 1.` stays that way.
6. A longer number (`9.` to `10.`) needs more room, so the lines inside that item move right by the same amount. Lines that an item takes over move right just far enough to stay inside it.
7. In a quote, columns count from after the `>`.
8. A selection over a list and prose moves only the list items. One undo step restores the text and the selection.

| Case | Before (`¦` is the caret) | After |
| --- | --- | --- |
| Tab | `- a` / `- b¦` / `  - c` / `- d` | `- a` / `  - b¦` / `    - c` / `- d` |
| Tab, later paragraph | `- a` / `- b¦` / (blank) / `  more of b` / `- d` | `- a` / `  - b¦` / (blank) / `    more of b` / `- d` |
| Tab, numbers | `1. a` / `2. b¦` / `   1. c` / `3. e` | `1. a` / `   1. b¦` / `      1. c` / `2. e` |
| Shift+Tab, numbers | `1. a` / `   1. x¦` / `   2. y` / `2. b` | `1. a` / `2. x¦` / `   1. y` / `3. b` |
| Tab, mixed markers | `1. a` / `- b¦` / `  1. c` | `1. a` / `   - b¦` / `     1. c` |
| Tab, in a quote | `> - a` / `> - b¦` / `>   - c` | `> - a` / `>   - b¦` / `>     - c` |
| Tab, unindented wrapped line | `- a` / `- b¦` / `lazy` / `  - c` | `- a` / `  - b¦` / `lazy` / `    - c` |
| Shift+Tab, wider number | `8. a` / `   1. x¦` / `9. b` / `   - c` | `8. a` / `9. x¦` / `10. b` / `    - c` |
| Tab on a first item | `- a¦` / `- b` | no change |
| Shift+Tab at the top level | `- a¦` / `  - b` | no change |

**Return**

- **At the end of an item that has children,** Return makes a new first child. Today the children move to the new empty item. In a numbered list, the later items count on, up to the first gap in the numbers.
- **On an empty item without children,** an item at the top level ends the list with a blank line, as today. If an item with another number than 1 follows right below, a blank line goes above that one too, because Markdown would read it as more of the text typed there. A nested item moves out one level, as with `Shift+Tab`. If a nested item has siblings below it, Return removes the empty line instead, and the caret goes to the end of the line above. Moving out would make those siblings its children.
- **In the blanks before a wrapped line or a later paragraph of an item,** the whole line moves down with its indentation, in a quote with its `>` as well. So it stays in the item, unless it is indented less than the text of the item.
- **Right before closing marks (#49),** the line break goes after them. `- **one¦**` becomes `- **one**` / `- ¦`. The new line starts without the style. The same goes for italic, strikethrough and inline code.
- **In code,** the new line starts with the spaces and tabs of the current one. In a list item this keeps the code block inside the item. Today the block can end there, and the rest of the document turns into code.

**Tab with several lines selected**

- **Lines of code** are indented, and `Shift+Tab` takes one step away, never further left than the opening fence. The step is a tab if the block uses tabs, its smallest indentation if it has one, and four spaces otherwise. Frontmatter counts as code. Today Tab deletes the selected lines.
- **Prose, table rows, or code together with other text.** Nothing happens.

**Paste**

- **Paste keeps the container.** When the caret stands inside the text of a line, every pasted line after the first gets the prefix that keeps it in the same list item, quote or code block. When the caret stands at or before the marker, pasted text stays as it is, because that is how people move whole lines. Pasting a list into an empty item replaces the empty marker. Blank pasted lines stay empty, except in a quote, where they get `>`. A drop takes the same path. When the text ends in a line break, four or more blanks behind the caret go, or what follows them would become code.
- **Line endings** in pasted text become line feeds in the editor. Saving writes the endings of the file. Today, text with bare CR endings shows as a stack of cards with blank table rows.
- **Paste never only deletes.** When the clipboard has nothing Galley can insert, such as a web image, the selected text stays. Today it disappears.
- **Paste as Is** (`Cmd+Shift+Option+V`, `pasteAsIs`) inserts the text without a prefix.

**One function says what keeps a new line inside its container.** Return, Tab and paste all ask it. It lives in `MarkdownEditAssistant`.

**Must not change.** Outside lists, quotes and code, pasted text stays the same, except for its line endings. Lines outside the moved item stay untouched, except numbers and rule 6. Tab with a caret in code types a tab.

**Done when.** 3,000 random lists take a Tab, a Shift+Tab, a Return and a paste of two list lines on a random item. A second Markdown reader (cmark) then says that every other item still belongs to its parent. v1.1.0 gets 1,553 of 6,000 Tab and Shift+Tab presses wrong. The table above passes as a test. Pasting and typing three lines into a code block of a numbered step leaves the next step a list item. The 9 checks that press Tab on a first item change, and so do those in `NewlineEditingTests` that end the list from a nested empty item.

### 1.10 A Workspace never leaves you stuck

- **The list of open Workspaces is yours.** Only you take something off it. Today opening one file while Galley is closed replaces the whole list. Starting while a folder is away drops that folder. A crash loses everything opened since the last normal quit.
	- Galley always restores the session and then opens the given path on top.
	- It saves the session whenever a Workspace opens, closes or becomes active, when its file changes, and when Galley goes to the background. Off the main thread, last write wins. Probe and smoke runs never write it. `--workspace-live-probe` must require `--session-file`, because today it replaces the real one.
- **The Workspace menu lists names,** with a mark for unsaved edits and a check for the active one. Today it says "Select Workspace 3". The list no longer empties itself, so you have to see what is in it.
- **Missing is a state, not an error (#45).**
	- **The folder is missing, or a file that was opened alone.** The window shows a page in place of the text. It says “notes” can't be found, the full path, the reason in plain words, and the buttons **Try Again** and **Close Workspace**. Galley tries again each time you select it. It stays in the list until you close it.
	- **The folder is there and only its open file is missing.** The tree shows as usual, and the page has only **Try Again**. Today Galley opens another file of the folder without a word.
	- `Cmd+W` goes to the Workspace you used last that can be read. A folder that misses its open file comes after those with a text. If none can be read, the page for the first one shows. If none is left, the empty editor shows.
	- `Cmd+Shift+]` and `Cmd+Shift+[` go through missing Workspaces like any other.
	- At launch, a path that can't be read shows a message over a normal window. Galley no longer exits without a word.
	- To see the bug of #45, delete the file while Galley runs. Deleting it before the start does not show it.
- **A file that moves or disappears.** Today nothing tells you. After a delete, `Cmd+W` drops the last copy of the text without a question. After a rename, `Cmd+S` creates a second file under the old name.
	- **Wait half a second first.** If a file is at the old path again, that file wins. Some apps save by renaming the old file to a backup, and Galley must not follow the backup.
	- **Moved or renamed.** Galley follows the file inside the same folder, or anywhere when it was opened alone. It does what Save As does, with edits, Undo and caret intact. It keeps a bookmark for each open file, made on load and after each save. On a disk where a bookmark can't do that, such as ExFAT, Galley finds a file that was renamed within its folder and has the same bytes. A file in the Trash, or outside the folder, counts as deleted.
	- **Deleted.** The bar says “a.md” was moved or deleted, with **Save Again** and **Close**. The text counts as unsaved, so `Cmd+W` and `Cmd+Q` ask.
	- **Back again**, for example after a branch switch. With the same text, the bar goes away. Otherwise the rules for a changed file apply.

**Must not change.** A clean file that changed on disk still reloads silently. `Cmd+S` still creates a deleted file again. v1.1 and v1.2 can read each other's `session.json`.

**Done when.** After `kill -9`, the next start shows the same Workspaces. With one missing Workspace among three, every Workspace can be reached and closed, and the window is never blank. A rename, a delete and a branch switch there and back each end as described. An app that saves through a backup (`a.md` to `a.md~`, then a new `a.md`) leaves Galley on `a.md`. The check that expects missing Workspaces to be dropped (`testSessionStorePersistenceFilteringLazyRestoreAndUntouchedScrollPreservation`) changes.

### 1.11 Tables, code and copies match the file

- **Empty table rows and cells.** Typing `|  |  |` under a table breaks the table and everything below it today. `||Ann|May|` puts Ann in the wrong column. `|Build|||` pulls the next row out of the table. Two parser patches fix this. One is in `scanner.c`, where a delimiter row needs a `-` in every cell. The other is in the grammar, where a cell may be empty. Both are needed. Together they pass the 300 tests of `GalleyCore`, and 27 of 29 trial tables give the same cells as cmark-gfm. The other two have rows that are too short. Fill those up to the width of the header. Inside a table, a row of dashes is an ordinary row. So is a line with only `|`, unlike on GitHub, because that is how a new row begins. The header of a table with one column needs no closing pipe. Keep the grammar patch and the command that generates the parser in the repository, and a test that fails if an update drops either one.
- **Text after a code block in a list** is text. A block ends at its closing fence, not at the end of the parser's node. 13 of 106 real files show such text as code today.
- **Copy Rendered Rich Text** leaves out HTML comments. Today a hidden note such as `<!-- internal -->` arrives as text in the mail. A comment in a `<div>` goes on behind a blank line, up to its `-->`. Other HTML blocks drop their tags and keep the text between them. Indented code keeps its indentation.

**Must not change.** Escaped pipes, pipes in code, `Cmd+C`, and a code block without a closing fence, which still runs to the end of its container.

**Done when.** The 29 trial tables give the same cells as cmark-gfm in the copy, and leave the next row and paragraph alone in the editor. A copied sample has no comment and no visible tag.

### 1.12 No document can freeze or crash Galley (v1.1.1)

- **A short README can't freeze Galley.** One 16 KB paragraph of unclosed `**` and `__` freezes the app for 21.6 seconds today. Give each inline parse 5 ms of processor time and 10 ms more for each kilobyte, up to 50 ms. On a fast core ordinary text needs at most about 1 ms for each kilobyte, but up to 7 times that on the slow cores that macOS gives a hidden app. With 50 ms for every paragraph, a file of 96 slow ones took 6 seconds to open. When it runs out, show that paragraph as plain text and remember the failure for that exact text. The limit goes where the parser is called, in `ManagedTSParser`, `DocumentSymbolExtractor` and `InlineSpanParser`. With the limit, the same file opened in 0.19 seconds.
- **Formatting never crashes.** Two deletions that overlap make a format command leave the text alone. Today `a ***__[` and `Cmd+B` quits Galley. Text that starts with a byte order mark formats like any other (`NSString(characters:length:)` in `MarkdownInlineRun` and `MarkdownSource`).
- **A named pipe** is refused at once. Add `O_NONBLOCK` to both `open` calls. Today `galley <pipe>` waits for good.

**Must not change.** How any paragraph in the test corpus looks.

**Done when.** A 64 KB hostile paragraph opens in under 1 second and takes a key in under 0.2 seconds. The recorded crashing selections format or stay as they are. `galley <pipe>` ends with a message.

### 1.13 A stranger's folder is safe to open (v1.2.1)

- **One unreadable subfolder no longer blocks a folder.** Galley skips it and lists the rest. For the root, the message names the folder. For a single file, Galley watches the file without reading the folders around it. Both parts must land together. With the first part alone, opening a file in the home folder could walk all of it.
- **Links between folders are listed once.** A repository with 20 files and 36 links freezes Galley for 34 seconds today. A link to a folder inside the Workspace shows as a closed entry and is not walked. A click on it selects the real folder in the tree. If ignore rules hide the real folder, it is walked once through the link. A link that leaves the Workspace is walked once.
- **The walk runs in the background.** The window shows at once, and the tree follows. Galley looks for `README.md` in the top folder and opens it at once. Without one, it waits for the tree to pick the first file. If you opened something in the meantime, Galley leaves it. Closing the Workspace stops the walk.
- **You see where a link goes.** While `Cmd` is held over a link, a tooltip shows its full address or path. It goes away when the page is replaced.
	- `http`, `https` and `mailto` open at once, as today.
	- Any other scheme asks first, for example "Open “smb://host/share” in Finder?" with **Open** and **Cancel**.
	- When the link text is itself a web address with another host, Galley asks too and shows the real one. Text counts as a web address when it starts with `http:`, `https:` or `www.`, has `http://` or `https://` in it, or starts with a host name, alone or in front of a `/`, `\`, `?` or `#`. If it starts with `http:/` or `https:/` and names no host, Galley asks too. Compare the hosts without `www.` and without regard to case. Characters that show as a blank, or that look like a dot, a slash or a colon, do not hide an address that ends in Latin letters.
	- The decision is a pure `LinkOpenPolicy` in `GalleyCore`, next to `LinkTargetResolver`.
- **A program or a huge file is not opened blindly.** A file with a zero byte in its first 8 KB, and no UTF-16 or UTF-8 mark, is refused with **Show in Finder**. A file over 5 MB that is not Markdown asks first. A 5 MB log freezes Galley for 2 to 6 seconds today, and a 20 MB JSON file for up to 30. One check in `loadFile` covers the tree, the switcher, links and Finder.

**Must not change.** A linked folder outside the Workspace still shows its files. `file:` and relative links stay inside the editor.

**Done when.** The folder with 18 levels of links opens in under 0.5 seconds and lists 20 files. A folder with one unreadable subfolder opens. `https` opens without a question, `smb`, `ssh` and `shortcuts` ask, and Cancel opens nothing. A program and a 20 MB log leave the window free.

### 1.14 The page never misleads you (v1.2.1)

- **One table, one set of columns.** Columns shift by 10 to 23 pt between rows while you scroll through a long table. Measure the widths from the same first 128 rows, with hidden marks left out, whatever is on screen. Rows after them wrap inside the columns.
	- Keep the widths until an edit inside this table, a width change or a mode change. Then lay out every row of the table again.
	- The row with the caret counts as if its marks were hidden, so opening a row moves no column.
- **One damaged byte.** Today one bad byte turns a whole UTF-8 file into Latin-1. `# Rīga` shows as `# RÄ«ga`, and the file can then refuse to save.
	- A file with at least as many valid multi-byte characters as bad bytes stays UTF-8. Each bad byte becomes one private character, from U+10FF80 for byte 80 to U+10FFFF for byte FF. It is drawn as `�`, copied as `�` and written back unchanged. A file that already contains one of these characters is not read this way.
	- Read the remaining files as Windows-1252, not Latin-1, and map its five unused bytes to themselves.
	- When a character doesn't fit the encoding, the message offers **Convert to UTF-8**. Galley never converts unasked.
- **`matrix[i][j]` shows every character.** Today it shows as `matrixi`. `[text]` looks like a link only when its definition exists.
- **Replace All says what it can't show you.** Replace `galley` in this repository's `CHANGELOG.md`, and the bar says "65 replaced". 57 of them were inside hidden link addresses, and all 57 links are broken.
	- Hidden means the address and title of an inline link or picture. Labels of reference links count as text, because a label and its definition must change together.
	- The count tells you. "1 of 65, 57 hidden".
	- When matches are both in the text and hidden, the first press of **Replace All** changes nothing. The two buttons become **Replace 8 in Text**, the default, and **Replace All 65**. They go back to one after a change of either field, an edit of the text, or Esc. When all matches are of one kind, Replace All runs at once.

**Must not change.** Find still finds addresses and opens them when it steps to one. Replace All stays one undo step.

**Done when.** Every row of a 300 row table, with bold, code and links in some rows after the first screen, uses the same columns at every scroll position. One word changed in a file with a damaged byte gives a diff of one line. The `CHANGELOG.md` case keeps all 57 links with the default button, and changes all 65 with the other one, in one undo step.

### 1.15 Tests and releases (v1.1.1)

- **Every change is tested before it ships.** `ci.yml` runs on every pull request. `release-please.yml` runs the same tests first, on the exact commit, before it tags, builds or touches Homebrew. A release takes about 18 minutes longer.
	- The tests are their own job, and `release-please` needs it. `build-and-publish` keeps its limit of 15 minutes.
	- CI was made manual when Mac runners cost money. The repository is public now, so they are free.
	- `./scripts/test-packaging.sh` joins `build-and-test`.
	- Every test runs once on `macos-15` and once on `macos-26`, in two halves side by side: the tests that the oracles name, and all others. On `macos-15` the oracle gate runs the first half. On `macos-26` two slow classes join it, so that both halves take the same time. `./scripts/verify-oracles.sh --print-tests` says which tests that is, and the other half is whatever it leaves out.
- **A frozen test explains itself (#47).** `scripts/run-with-watchdog.sh` turns off output buffering. After 300 seconds of silence it samples every process, names the last test, stops them all and exits with 124. Jobs get `timeout-minutes`.
	- The cause of #47 is unknown. There are three leads, all inferred. They are the freeze in 1.1, memory and open windows, and a wait without a limit in `InputTests.swift:1274`. The run stopped somewhere in 71 tests, not only in Find. Look for `_estimatedTextLocationForVerticalOffset` in the first sample.
	- Test windows close when their test ends. One full run held 703 windows and 11 GB. Tests also remove the `com.galley.tests.*` files they leave in `~/Library/Preferences` today.
	- `FileLifecycleTests.testClosingAFileWithUnsavedEdits` waits for the save instead of a fixed 100 ms.
- **Tests look at the screen.** v1.1.0 passed all its tests with these bugs in it, because the tests compared numbers that the app wrote itself.
	- `Reader` opens a real file in the real window, sends real wheel events, and answers one question, which lines are on screen and where. It never asks for layout.
	- `Shot` draws the window and measures the space around letters and the color of a spot. It replaces four private pixel helpers.
	- `docs/v1/SPEC.md`, `docs/v1.1/SPEC.md` and `README.md` are copied to `Tests/Fixtures` and used as real, uneven documents.
	- Each fix brings its own test, which fails without the fix.
- **macOS 15 becomes the minimum.** macOS 14 is promised today, but nothing runs on it, and GitHub no longer lists such a machine. No bug on macOS 14 is known, because nobody has looked. One earlier bug (#33) passed on macOS 27 and failed on 15.
	- Change `Package.swift` to `.v15`, `LSMinimumSystemVersion` in `Resources/Info.plist` to `15.0`, `depends_on macos` in `scripts/render-cask.sh` to `:sequoia`, the check for it in `scripts/test-packaging.sh`, and the README.
	- Users on macOS 14 keep v1.1.0, because Homebrew refuses the newer one. The release notes of v1.1.1 say so.
	- Add `macos-26` to `build-and-test`.

**Done when.** The pull request that brings this shows its checks. A run on a branch with a failing test stops before the release job. `./scripts/test-watchdog.sh` passes in CI.

---

## 2. Architecture and invariants

### 2.1 One owner for each fact

Most bugs in this list come from two places that both believed they knew something. v1.2 gives each of these one owner.

| Fact | Owner | Goes away |
| --- | --- | --- |
| Where the reader is | `ReadingPosition`, held by `GalleyEditorController` | `WorkspaceScrollRestorer`, `restoreExactScrollYIfNeeded`, `restoreScrollYAfterFullReplacement`, saved numbers in `setChromeMode` |
| How to get to a place | `GalleyEditorController.jump(to:placing:)` | The scroll in `jumpToSymbol`, the separate path in `reveal` |
| Where letters sit in a line | `GalleyLayoutFragment.textRise`, from `LineBox` | `lineHeightMultiple` and the corrections in four files |
| Which character is under a point | `GalleySelectionNavigation` | The early return in `GalleyTextView.mouseDown` |
| What belongs to a list item | One function in `MarkdownEditAssistant` | The line list in `shiftListItems` |
| What keeps a line in its container | One function in `MarkdownEditAssistant` | Separate rules in Return and Tab, none in paste |
| What a save must keep | `AtomicFileWriter` and `LineEndingBase` | Endings stored by line number |
| Unsaved text on disk | `RecoveryStore` | |
| Which Workspaces are open | The session, written on every change | The single write at quit |

`RecoveryStore`, `LineEndingBase`, `LinkOpenPolicy` and the changes to `MarkdownEditAssistant` are pure and live in `GalleyCore`.

### 2.2 Locked decisions that change

| Where | Today | New wording | Why |
| --- | --- | --- | --- |
| v1 oracle 3 | "`NSTextLayoutFragment` instantiation stays strictly viewport-scoped" | Opening a long document lays out only what is near the screen. Scrolling through it shows every line once, in order. | A test counts the finished layout. To keep that count low, Galley throws layout away, and that makes text skip. |
| v1 oracle 3 | "0.00 pt" is a scroll number | It is where the text below stands | The old check missed real jumps in tables. |
| v1 1.3, 2.5 and oracle 5 | "Exact vertical scroll offset", "exact `savedScrollY` pinning" | The same line at the same height | The number survives and the text does not. |
| v1 1.1 | Extending a selection over a node shows its marks | Not in finished table rows. Only a caret opens those. | The words move away from the pointer. |
| v1 1.3 | Three things persist across launches | Also the caret, and a private copy of unsaved text. Galley never writes the user's file without a save. | A crash loses everything typed. |
| v1 1.3 | Every write uses a temporary file and `rename()` | Except a file with a second name, and a file in a folder you may not write to | A rename splits the names, or is refused. |
| v1 1.4 | Clean files reload "while preserving scroll position" | The line at the top stays, and Undo brings the old text back | Another app can empty a file. |
| v1 2.4 | One watcher for each Workspace | One more for an open file whose real place is outside the folder | A link can lead there. |
| v1.1 1.2 | `session.json` is "strictly scoped" to three things | Also the top paragraph as an offset and a hash, its distance and the caret | See 1.2. |
| v1.1 1.4 | "and other explicit schemes" open directly | `http`, `https` and `mailto` open directly. Others ask. | Galley hides the address by design. |
| v1.1 1.5 | "Outside list lines, `Tab` keeps standard text insertion behavior" | That holds for a caret or a selection inside one line | Tab deletes selected lines. |
| v1.1 1.5 | "`Tab` indents by 2 spaces (or the item's existing indent unit)" | `Tab` makes the item the last child of the item above. On a first item it does nothing. | The spaces change the file and nothing on screen, and children lose their parent. |
| v1.1 1.5 | Return on an empty item clears it and leaves a blank line | Only at the top level. A nested item moves out one level. | Ending the list there cuts off what follows. |
| v1.1 1.6 | Replace All runs at once | It asks once when some matches are hidden | It breaks links nobody sees. |
| Release spec 1 | macOS 14 or later | macOS 15 or later | Nothing is tested on macOS 14. |
| Release spec 2.2 and 4 | Automatic CI is out of scope, and normal commits spend "zero macOS runner time" | CI runs on every pull request and before every release | The reason was cost, and the repository is public now. |
| Release spec, oracle 3 | A release finishes within 15 minutes | That limit holds for `build-and-publish` alone | The tests run before it. |

### 2.3 What stays

- **TextKit 2 strictness, same-length concealment, empty `renderingAttributes`, IME safety and command parity** from v1 and v1.1.
- **Speed.** All limits of v1 and v1.1 hold, measured in a release build on a quiet Mac. With all editor changes in one build, a key press in `hostile_50k.md` had a p99 of 6.64 ms, the same as v1.1.0. The longest scroll step was 16.28 ms, just under the limit of 16.67 and close to the 16.13 of v1.1.0. Showing the marks took about 0.6 ms longer in the whole window, for a reason nobody knows yet.
- **No network.** Galley makes no request of its own.
- **`GalleyCore` stays free of AppKit.**
- **Session and keymap files** of v1.1 keep working, in both directions.

---

## 3. v1.2 acceptance oracles

A release ships when every "Done when" of its sections passes, the v1 and v1.1 oracles pass as reworded in section 2.2, and the oracles below that belong to it hold on the release build. Each one names something a user can see.

1. **Reading.** Open, scroll, jump, resize, toggle, reload and relaunch in the three real documents. No line is skipped, no screen is blank, and the reader's line stays within 1 pt. (Scrolling in v1.1.1, the rest in v1.2.)
2. **Even space.** In every kind of text and both view modes, the space above capitals and below the baseline differs by at most 0.5 pt, for caret, selection, cards and Find highlights.
3. **Visible selection.** Every selected character that is on screen looks selected. `Cmd+C` copies the Markdown between the two ends, hidden marks included.
4. **No lost text.** Random typing, saving, reloading, crashing and restarting, with a second app that writes, renames, empties and deletes the same file. Every typed character is in the file, on screen, in Undo or in recovery, unless the user chose to drop it.
5. **Lossless files.** One word changed gives a one-line diff, for a linked file and for mixed line endings, and in v1.2.1 also for a damaged byte. Dates, access rules and second names survive.
6. **Structure.** After any Tab, Shift+Tab, Return or paste, every child keeps its parent, judged by a second Markdown reader. The only exceptions are the item that moved and those that rule 3 in section 1.9 gives to it.
7. **Never stuck.** None of these blocks the main thread for more than 1 second, ends the app or leaves a blank window.
	- In v1.1.1, the 64 KB paragraph, a named pipe and 300 random editing sessions in documents below the layout limit.
	- In v1.2, a missing file, a missing folder, a save that never ends and a document that ends Galley on open.
	- In v1.2.1, the folder with 18 levels of links, an unreadable folder, a program and a 20 MB log, unless the user chose **Open** for the log.
8. **Release.** All of this runs before the tag on `macos-15` and `macos-26`. Before each release it also runs once on a Mac with the newest macOS.

---

## 4. Landing order

Each row is one pull request or a short stack. A row needs the rows named in its last column. `GalleyEditorController`, `GalleyTextView`, `MainWindowController` and `WorkspaceCoordinator` are shared by most rows, so rows run in parallel only where the table allows it and the files differ. Row 18 can run next to anything. Sizes are guesses that compare the rows with each other.

| # | What | Section | Size | After |
| --- | --- | --- | --- | --- |
| | **v1.1.1** | | | |
| 1 | CI on pull requests, release gate, watchdog, closed test windows, `macos-26`, minimum macOS | 1.15 | S | |
| 2 | Delete the pruning, keep shorter documents laid out, refresh text off screen, `Reader` | 1.1 | M | 1 |
| 3 | Parse limit, format crash, named pipe | 1.12 | S | 2 |
| | **v1.2** | | | |
| 4 | Place for width, sidebar, view mode, bars and unloaded Workspaces | 1.2 | M | 2 |
| 5 | Jumps, room below the text, marked row | 1.3 | M | 4 |
| 6 | Line metrics, table row height, `Shot` | 1.4 | M | 5 |
| 7 | See-through cards | 1.5 | S | 6 |
| 8 | Selection in tables, Up and Down | 1.5 | M | 7 |
| 9 | Reload with place, half-written files, Undo, typing during a reload, filled button | 1.2, 1.7 | M | 4 |
| 10 | Relaunch with place and caret, places for each file, session written on each change | 1.2, 1.10 | M | 9 |
| 11 | Missing Workspaces, names in the menu | 1.10 | M | 10 |
| 12 | Crash recovery, start after two crashes, stuck save (#48) | 1.6 | M | 11 |
| 13 | Links (#41) | 1.8 | M | 3 |
| 14 | Mixed line endings (#43) | 1.8 | S | 9, 13 |
| 15 | Dates and access rules, power loss, writes in place | 1.8 | M | 12, 14 |
| 16 | Moved and deleted files | 1.10 | M | 11, 13 |
| 17 | Undo steps while typing | 1.7 | S | 9 |
| 18 | List items as a whole (#44) | 1.9 | M | 1 |
| 19 | Return (#49), Tab in code, Ctrl+Return | 1.8, 1.9 | M | 17, 18 |
| 20 | Paste | 1.9 | M | 19 |
| 21 | Table parser patches, code block end, comments and tags in the rich copy | 1.11 | S | 8 |
| | **v1.2.1** | | | |
| 22 | Unreadable folders, links between folders, background walk | 1.13 | M | 16 |
| 23 | Table columns | 1.14 | S | 8, 21 |
| 24 | Damaged bytes, Convert to UTF-8 | 1.14 | M | 15 |
| 25 | Replace All | 1.14 | M | 8 |
| 26 | Link address and question, `matrix[i][j]` | 1.13, 1.14 | M | 22 |
| 27 | Programs and huge files | 1.13 | S | 22 |

- **Rows 1 to 3 come first.** They stop freezes that lose typed text, and `fix:` commits already produce a patch release.
- **Rows 4 to 8 hold the rest of the operator's five points.** They change the same few files, so they go one after the other.
- **All editor changes were tried in one build.** Rows 2, 4 to 8, 17 and 23 worked together. Of 718 tests one failed, `ChromeTests:669`, which compares a scroll number (1.2). 33 benchmarks were skipped. The refresh of text off screen was tried separately.
- **One conflict that Git does not show.** Row 23 builds a second plan in `EditorDocumentState`. It must pass on the caret from before the selection, as row 8 does, or the two plans disagree about the open row.
- **If v1.2 has to go out earlier,** it can stop after any row.

---

## 5. Out of scope for v1.2

- **[v1.3](../v1.3/SPEC.md)**, a Mac app people already know. Text size, spelling, menus, opening several files, the file tree, links, lists that line up, VoiceOver.
- **[v1.4](../v1.4/SPEC.md)**, reading while an agent writes. Change marks, merging, several open files, folder search, comments.
- **[v1.5](../v1.5/SPEC.md)**, richer documents. Images, code colors, callouts, table editing, print and export.
- All exclusions of v1 section 4 stay, with one correction. Crash recovery is not silent autosave, because it never writes the user's file.

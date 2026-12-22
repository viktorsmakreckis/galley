# Galley v1.3 specification

Extends [docs/v1.2/SPEC.md](../v1.2/SPEC.md). **Draft.** Lock it when v1.2.1 ships, because v1.2 changes the code below.

**Goal.** Galley behaves like a Mac app people already know. Nobody closes it in the first hour because the text is too small, a file doesn't open or a menu is missing.

Most items were reproduced on v1.1.0. The forgotten sidebar width, full screen and Increase Contrast were only traced in the code. Line numbers are v1.1.0.

---

## 1. Product decisions

### 1.1 Text size and line width

- **Bigger, Smaller and Actual Size** (`Cmd++`, `Cmd+-`, `Cmd+0`) in the **View** menu and the palette, in steps from 11 to 28 pt. `Cmd+=` works too, because `+` needs Shift on a US keyboard.
- **One size for the whole app**, stored in `UserDefaults` like the appearance.
- **Scale the theme, not the view.** `GalleyEditorTheme` gets a `textScale` that multiplies fonts, list steps, bullets, checkboxes and the gap next to them. `PipeTableLayoutCacheKey` gets the scale too, or tables keep their old size. Magnifying the scroll view is less code, but it changes the coordinates that jumps, line numbers and the reading position use.
- **Lines end at about 90 characters** in both view modes, at the current size. On a wide screen a line in Technical IDE runs to 321 characters today. **View → Limit Line Width** is on by default. Turn it off for wide tables.
- No settings window, font picker or line height setting. Nobody needs them for this.

**Done when.** Three presses of `Cmd++` make prose, code, tables, lists and line numbers larger, keep the line at the top, and survive a restart. At 200% no line is cut off in a 1000 pt window.

### 1.2 Spelling

- **Edit → Spelling and Grammar** with **Check Spelling While Typing**, plus **Speech** and **Transformations**. The choice is stored and holds for every document. It is off until you turn it on.
- No marks in code, links, web addresses and frontmatter. `ConcealmentPlan` knows these ranges.
- Automatic correction stays off, as in v1.
- **This changes a locked rule.** AppKit draws the marks with rendering attributes. New wording: Galley adds no rendering attributes, and AppKit may add its spelling ones. Typing on `hostile_50k.md` must stay under 16 ms at p99 with checking on.

### 1.3 The standard Mac menus

- **Window** (Minimize, Zoom, full screen), **Help** with its search field, **Services**, **File → Open Recent**, and **File → Revert to Saved**, which is one undo step like a reload.
- **Show in Finder** and **Copy Path**. `Cmd+Click` on the title shows the folder path.
- **Help → Release Notes and Updates** opens the releases page. **Help → Report a Problem…** opens a new GitHub issue with the Galley and macOS versions filled in, and never a file name or text. Galley makes no request itself.
- **Help → Open Keyboard Shortcuts File** creates `keymap.json` with every command and its default shortcut when it is missing. Comments are allowed. A mistake shows one message at launch. A shortcut that belongs to the system, such as `Cmd+Z`, stays with the system.
- The README says how to update and where macOS keeps crash reports.

### 1.4 Every way to open a file works

- **One function, `open(_ urls:)`,** for Finder, the Dock, both open panels and drops. It opens every file, shows the last one, and lists failures in one message. Today only the first of several files opens.
- **Dropping a file on the text opens it.** Today it types the file's path into the document.
- Folders and plain text files can be dropped on the Dock icon. Galley registers as `Alternate` and never takes over a type.
- **`galley new.md`** creates and opens the file. A typing mistake then leaves an empty file, which is the price of a simple script. `galley a.md b.md` opens both. `galley -` opens what comes in on stdin.
	- **This changes a locked rule.** The release spec says that a path that doesn't exist exits `1`. That stays true when its folder doesn't exist.
- **The first document is empty.** The hint is drawn in gray and is never part of the text. Today it is real text that you type into and save.

### 1.5 What was open comes back

- **`Cmd+T` finds open Workspaces.** With an empty query they come first, most recent first, and the file on screen is left out. `Cmd+T` and Return then goes back to the previous file.
- **The window remembers** its frame, the sidebar width, the split between files and outline, and per Workspace the view mode and whether the outline shows. **This changes a locked rule.** v1 section 1.3 lists what persists, and these are not on it.

### 1.6 The file tree stays where you left it

- **It keeps** its scroll position, selected row and closed folders when another app adds or removes a file. Each Workspace keeps its own open folders.
- **It scrolls to the open file** when that file changes, and only then.
- **The split** between files and outline can be dragged. Long names are cut in the middle and show in full in a tooltip. `chapter 2` comes before `chapter 10`, as in Finder.
- **A folder inside a repository** uses the repository's ignore rules and shows its branch. Galley looks upwards for `.git` before the walk.
- **A right-click menu** offers New File, New Folder, Rename, Move to Trash, Show in Finder and Copy Path. Files can be dragged onto folders. Galley never overwrites and never deletes for good. Renaming the open file keeps its edits and Undo.

**Done when.** One new file from outside changes nothing in the tree but its own row. The list for `docs` equals the `docs/` part of the list for the repository, compared with `git check-ignore`.

### 1.7 Quick Switcher finds what you type

- **Words.** `weekly meeting`, `meeting weekly` and `v1 spec` find `2026-12-01-weekly-meeting.md` and `docs/v1/SPEC.md`. Split the query at spaces, and let every word match in any order.
- **Accents.** `žurnāls` finds `Žurnāls.md`, however the name is stored on disk.
- **Order.** Markdown wins between equal scores. Files that the tree hides stay out.
- **Headings.** `#` after `Cmd+T` lists the headings of the open document. Return jumps to one.
- **Outline by keyboard.** Arrow keys move the text along, Return goes to the text, and Esc goes back to where you were.

**Must not change.** Top-3 accuracy of at least 85% and 10 ms at p99 for 35,000 paths. Add queries with spaces to the 80 labelled ones. None has one today.

### 1.8 Links

- **Plain web addresses are links.** `BareAddressScanner` in `GalleyCore` follows section 6.9 of the GFM spec. The link style, the click and the rich copy all use it.
- **More targets work.** Pictures, PDFs, audio and video open in their default app. Folders and all other types are shown in Finder. `#L10`, `#top`, `<a name>` and `id` anchors go where they say. A one-word footnote no longer reads as a missing file. Decide by a list of allowed types. A link never starts a program or script.
- **Images look like images.** Muted text, no underline, a small picture symbol, and `Cmd+Click` opens the file. Drawing them comes in v1.5.
- **Back and Forward** (`Cmd+[`, `Cmd+]`). A pure `NavigationHistory` per Workspace stores places as a file, a selection and a `ReadingPosition`. Galley records one before it follows a link, jumps to a heading, opens another file or starts a search.

### 1.9 Find

- **Closing Find stays at the match.** Today it jumps back to where you started, and typing lands there. Back (1.8) brings you to the start. This replaces `testEscapeReturnsToTheExactPlace`.
- **Whole Word** finds `_draft_`. An underscore joins a word only with a letter or digit on both sides.
- **Accents** match in both stored forms.
- **Text as you see it.** `Click Save now` finds `Click **Save** now`. Replace All skips a match that crosses a hidden mark and says how many it skipped.

### 1.10 Lists line up, and keys respect markers

- **Every line of an item starts at the same x**, whether the list uses spaces or tabs, and whether lines wrap by themselves or by hand. Sub-items indented with tabs are 6 to 46 pt off today, as in this repository's own specs. Record the hidden indentation in `ConcealmentPlan`, not in the drawing code. Indented code inside an item keeps its shape.
- **`Cmd+Left`** stops at the text behind the marker. A second press goes to the start of the line.
- **Backspace** at the start of the text removes the whole marker with its checkbox, or one level of `>`.
- **Option+Delete** after a bold word takes its marks along. Typing `*`, `` ` ``, `(` or `[` over a selection wraps it.

### 1.11 VoiceOver, correction tools and contrast

**What happens today.** VoiceOver and correction tools get clean text together with positions in the raw Markdown. The API gives them the wrong line. A tool that corrects "then the" can cut `**` in half or remove a link's address, and the write reports success. This was tested through the API from a second process, not with VoiceOver or a real correction tool.

- **One mapping for every call.** All text, range, line, frame, point and selection calls of `GalleyTextView` go through `StrippedProseProjection`, in both directions. v1 section 2.2 names only three of them, so **this changes a locked rule**.
- **A write changes only the words that differ.** Compare the old and new prose word by word. Hidden marks stay where they are. Text inserted at the start of an item goes behind the marker.
- **The text holds still.** For assistive tools, only a caret opens marks. A selection does not. When a caret does open or close one, post `.valueChanged`.
- **Table words have real frames**, taken from the table layout.
- **Tasks say their state.** Keep `[ ]` and `[x]` in the text for assistive tools. Today a finished and an open task sound the same.
- **Say what changes.** Quick Switcher and the palette share focus with their results list. The match count and the conflict bar are announced.
- **Rotor** for headings, links and tables. Bold, links and headings carry their real attributes.
- **Contrast** of at least 4.5 for all small text. **Increase Contrast** gives colors, borders and the `#` and `>` marks a stronger set. Those marks stay quiet by default, as v1 decided. A unit test computes every pair.

**Must not change.** The file, the screen and copying. A caret inside a link still reads the raw link.

**Done when.** In a text with links, bold, lists, a table, a quote and emoji, the frame of each word is where the word is on screen, and the line of each word contains it. Replacing a word through the accessibility API, from a second process, gives a one-line diff that touches only that word.

### 1.12 Tables survive a rich copy

- **Copy Rendered Rich Text** gives tables borders and alignment in HTML and real rows in RTF.

**Done when.** A table pasted into Mail, Pages and Google Docs has its rows, columns and alignment.

---

## 2. Order and dependencies

1. **1.1** first. It needs the line metrics (v1.2, 1.4) and the reading position (v1.2, 1.2).
2. **1.4** next. Opening several files leans on the menu with names (v1.2, 1.10).
3. **1.8** Back and Forward before the Find change in 1.9.
4. File operations in **1.6** need the "this document has another path" step from v1.2 section 1.10, and the walk in the background from v1.2 section 1.13.
5. The mapping in **1.11** needs the pointer and selection code from v1.2 section 1.5.
6. The rest in any order.

---

## 3. v1.3 acceptance oracles

1. **Mac.** A menu test finds every standard item. Three files from Finder, a drop, the Dock and `galley` all open three files.
2. **Size.** All v1.2 oracles about space, place and selection pass at 80%, 100% and 200%.
3. **Return.** Quit and start again. Window, Workspaces, files, view mode, caret and place are the same.
4. **Links.** The GFM 6.9 examples pass. A link to a `.command` or `.app` file never starts it.
5. **Alignment.** The first letter of every line of an item has the same x within 0.5 pt, three levels deep, with spaces, tabs, numbers and tasks.
6. **By ear.** A person with VoiceOver opens a file, finds a heading and handles a conflict without looking.

---

## 4. Out of scope for v1.3

- Several open files per Workspace, folder search and change marks ([v1.4](../v1.4/SPEC.md)).
- Drawn images, code colors, callouts, table editing and print ([v1.5](../v1.5/SPEC.md)).
- A settings window, tabs, a font picker, and an update checker.

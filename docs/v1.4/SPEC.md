# Galley v1.4 specification

Extends [docs/v1.3/SPEC.md](../v1.3/SPEC.md). **Draft.** Lock it when v1.3 ships.

**Goal.** Galley is the best place to read and correct Markdown while a coding agent writes it.

**Why this.** People who work with coding agents say they now read more Markdown than code. In forums and issue trackers they complain about three things. The page jumps when the file changes, nothing shows what changed, and pointing the agent at a passage is work. v1.2 fixes the first. VS Code added change marks to its own Markdown editor in August, and browser tools that send comments to an agent have thousands of stars. Few native apps do this on plain files. VS Code is the strongest rival.

---

## 1. Product decisions

### 1.1 Several open files per Workspace

- **One window, one file on screen, many files open.** This changes v1 section 1.3, which allows one active file per Workspace.
- **Switching never asks.** Text, Undo, caret and place of each file stay. Only closing and quitting ask about unsaved edits. Today a look at another file costs the question or the Undo history.
- **A dot** marks files with unsaved edits, in the tree, in `Cmd+T` and in the Workspace menu.
- **How.** `activeFileURL`, `residency`, the reading position and Undo move from `WorkspaceSession` into a document type. A Workspace holds a list of them. `WarmWorkspaceCache` counts documents.
- **No tabs.** Back, Forward and `Cmd+T` cover the need. Decide again when this is in use.

**Done when.** Edit `a.md`, open `b.md` without a question, go back, and `Cmd+Z` undoes the edit in `a.md`.

### 1.2 See what changed since you last looked

- **A thin bar** beside each added or changed line, and a small mark where text was removed. The status strip says "12 lines changed".
- **Next Change** and **Previous Change** step through them. **View Changes** opens the existing diff sheet with "Before" and "Now". **Mark as Read** clears the marks.
- **What counts as seen.** The text when you opened the file, or at the last Mark as Read. Your own edits are never marked. Kept in memory only.
- No accept and reject buttons. `Cmd+Z` already takes a reload back. No Git.
- Draw the bars like Find highlights. `renderingAttributes` stay empty.

**Done when.** Another app changes three places in an open file. Three marks show, Next Change visits all three, and Mark as Read removes them.

### 1.3 Keep both

- When a file with unsaved edits changes on disk and no changed lines overlap, the first button of the bar is **Keep Both**. It merges as one undo step. When lines overlap, the bar stays as it is.
- Galley never merges without a click. `BufferSyncState` keeps the text of the common version, not only its checksum.

**Done when.** An edit at line 10 and a change on disk at line 200 give a file with both, and one `Cmd+Z` goes back.

### 1.4 See which files the agent touched

- **A dot of another color** in the tree on Markdown files that changed on disk since you last opened them. Opening the file clears it.
- **`Cmd+T` with an empty query** lists those files after the open ones, with "changed 2m ago". In memory only.

**Done when.** A changed file gets its dot within a second, and a branch switch with 400 files does not slow the window.

### 1.5 Copy a passage for a prompt

- **Copy Passage for Prompt** copies `docs/plan.md#risks, lines 41-44` and the selected lines as a quote. The heading and the quote still lead to the place after line numbers have moved.
- **Copy Path and Heading Reference** stays as it is.

### 1.6 Comments in the file

- **Add Comment** puts `<!-- COMMENT: … -->` on its own line below the selected paragraph, inside the same list item or quote, with the caret in it. The agent reads it with a normal file read.
- Comments get a quiet card. **Next Comment** steps through them. **Remove All Comments** restores the file byte for byte.
- Markdown on GitHub hides these comments, and v1.2 already leaves them out of the rich copy.
- No replies, no server, no second file, no approval states. Not CriticMarkup either, because GitHub shows its braces.
- Build this after 1.3. A commented file has unsaved edits, so today the agent's next save would force a choice between the comments and its work.

**Done when.** A comment on a list item, a table and a quote leaves each intact, and Remove All Comments gives the original bytes.

### 1.7 Search all files in the folder

- **`Cmd+Shift+F`** opens a panel like the Quick Switcher. It searches the Markdown files of the Workspace that the tree shows. Unsaved text of an open file wins over the file on disk.
- Each row shows the file, the line number and the line with the match. At most 3 lines per file and 200 in total, with the full count below. Return opens the file at the match and fills the Find bar.
- **No index.** A trial searched 2,000 files with 18 MB in 18 to 48 ms, with the files already in memory. `WorkspaceSearch` is a pure type in `GalleyCore/Search`.
- No replace, no regular expressions, no other file types.

**Done when.** On 2,000 files the first results show within 100 ms of a key press, and typing never waits.

### 1.8 `galley` for scripts and agents

- **`galley a.md:42`** opens at line 42. A file with that exact name wins. **Go to Line** (`Cmd+J`) does the same in the app.
- **`galley --wait a.md`** returns when the file is closed, so `GIT_EDITOR="galley --wait"` works, and so do tools that open `$EDITOR`. Today Git reads the file before you have typed anything.
- The script starts the app's own binary as a small client that talks to the running app through a `CFMessagePort`. No `galley://` address, because any web page could then open files. No Apple events, because macOS would ask for permission.

### 1.9 Slow and very long files

- **Open in the background.** A file that iCloud still has to download, or a network share that hangs, must not block the window. This was traced in the code, not reproduced. Test it with a real iCloud file.
- **Assistive tools in very long files.** With 50,000 lines, each key takes a second while VoiceOver or a similar tool runs. Keep one `StrippedProseProjection` per text version and update only the changed blocks. Done when it stays under 16 ms.

---

## 2. Order and dependencies

1. **1.1** first and alone. It is the largest change, and 1.2, 1.4 and 1.7 are simpler on top of it.
2. **1.2 and 1.3** next. They share the stored common version.
3. **1.6** after 1.3.
4. **1.4, 1.5, 1.7, 1.8 and 1.9** in any order.

---

## 3. v1.4 acceptance oracles

1. **An hour with an agent.** A script changes an open file every few seconds while a second one scrolls, selects and types. The reader's line never moves, every change is marked once, and no typed character is lost.
2. **Many files.** 20 open files with unsaved edits survive switching, unloading, a crash and a restart, each with its Undo except across the restart.
3. **Bytes.** Comments added and removed leave the file unchanged. A merge changes only the lines that one side changed.
4. **Speed.** Marks, folder search and dots keep typing under 16 ms at p99 on `hostile_50k.md`.

---

## 4. Out of scope for v1.4

- A review server, agent hooks, live replies, approval states, a task board, a chat panel, or a Git client.
- AI inside Galley. The agent runs somewhere else. Galley shows its work.
- Two documents side by side. It is a popular request elsewhere and a large change to the single window. Decide it on its own, after 1.1 is in use.
- Staying at the end while a file grows. Nobody was found asking for it.

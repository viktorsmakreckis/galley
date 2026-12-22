# Galley v1.5 specification

Extends [docs/v1.4/SPEC.md](../v1.4/SPEC.md). **Draft.** Lock it when v1.4 ships.

**Goal.** A README or a spec looks finished in Galley, and can leave it as paper, PDF or HTML.

v1.5 needs v1.2 and v1.3, but nothing from v1.4. The two can swap places. The order here puts reading next to an agent first, because fewer apps do that well.

How often each feature appears in 106 real Markdown files decided what is in.

| Feature | Files | Uses |
| --- | --- | --- |
| Code blocks that name a language | 69 | 1,155 |
| Images | 58 | 536 |
| HTML blocks | 56 | 882 |
| Tables | 29 | |
| Callouts such as `> [!NOTE]` | 21 | 154 |
| Indented code | 8 | 65 |
| Math | 6 | 149 |
| Mermaid | 4 | |
| Footnotes | 2 | |

---

## 1. Product decisions

### 1.1 Images

- **A local image alone on its line is drawn in place of its source.** The source stays in the text at the same length and takes no visible space, as in table rows today. With the caret in the line, the source shows above the picture. The picture stays, so the page does not jump by its height.
- **Read the size before layout.** A height that arrives late makes the page jump. Reading only the size took 0.1 to 0.2 ms at the median.
- **Paste or drop an image** to save it in `<name>.assets/` next to the document and insert a relative link. In a document that was never saved, Galley asks to save it first.
- **Images on the web are not loaded** until you click. Loading them tells a server which file is open and when. That click is Galley's first network request, so it needs its own decision before it is built.

**Done when.** A README with five local images shows them. Scrolling past them never moves the line at the top by more than 1 pt, and the file is byte-identical after open, scroll and save.

### 1.2 Colors in code blocks

- **A small lexer driven by tables**, `CodeLexer` in `GalleyCore`, for comments, strings, numbers and keywords. Start with shell, JavaScript, TypeScript, Swift, Python, Rust, JSON and YAML. An unknown language stays plain.
- **Not tree-sitter.** Ten grammars add about 4.8 MB to a 7.3 MB binary, and Swift adds 3.3 MB more. A key press in a 10,000 line block took 13 to 46 ms against about 1 ms, on a busy Mac. The lexer gets some code wrong, so use few colors and keep a mistake quiet.
- Color changes no width or height. `renderingAttributes` stay empty.

### 1.3 Callouts, HTML and footnotes

- **Callouts.** The five GitHub kinds get an icon, a word and a colored bar. The line keeps its height. The caret on the line shows the source, and VoiceOver says the kind.
- **HTML tags** turn gray so the text between them stands out. They are never hidden.
- **Indented code** uses the code font.
- **Footnotes.** `Cmd+Click` goes to the note and Back returns.
- **Invisible characters in code**, such as text direction overrides and zero-width marks, get a visible sign.

### 1.4 Editing tables

- **The grid stays while you edit.** Marks such as `**` show only inside the cell with the caret. Today the row turns into raw text, and the word you clicked can move 590 pt away from the pointer.
- **`Tab` and `Shift+Tab`** go to the next and previous cell. `Return` goes to the cell below. Both add a row at the end. Today `Return` splits the row in two.
- **Commands** insert and delete rows and columns.
- **Galley never realigns the pipes** of other rows. Typing a row with `Tab` changes one line in `git diff`.

**Done when.** After a click on a word in any column, the caret is within 10 pt of the pointer and the other cells have not moved.

### 1.5 Print, PDF and HTML

- **Print** (`Cmd+P`) from a second editor view that is always light, as wide as the paper, and without a caret. The print window's PDF menu covers PDF. A trial gave the right pages.
- **Copied text from the PDF** must not contain hidden marks. In the trial it did. Settle how before building the rest.
- **Export as HTML** writes the rich copy output with a small style sheet.
- No WebKit.

### 1.6 Paste from other apps

1. A web address pasted over a selection makes a link, as `Cmd+K` does.
2. Cells from a spreadsheet become a table, when the clipboard holds an HTML table.
3. Part of a web page becomes Markdown, through `RichTextDocument` and a new Markdown writer.
4. A pasted file becomes a link relative to the document. A dropped file opens, as in v1.3.

In code and frontmatter, paste stays plain. **Paste as Is** stays plain everywhere. Text that is Markdown already is never converted.

### 1.7 Small helpers

- Click the language label to copy a code block.
- **Move Line Up**, **Move Line Down** (`Ctrl+Cmd+Up`, `Ctrl+Cmd+Down`) and **Duplicate Line** (`Cmd+D`).

---

## 2. Decide before building

**Mermaid diagrams.** Demand is strong. The request at Zed had 364 votes, and agents write many diagrams. v1 rules out WebKit, so it needs a native library, and Galley has no outside dependency besides its parsers. Two Swift libraries under the MIT license exist, `beautiful-mermaid-swift` and `MermaidKit`. Neither was tried. Draw 20 diagrams from real agent specs with both. If most are readable, the operator decides about the dependency. Until then a diagram stays a clean code block.

---

## 3. v1.5 acceptance oracles

1. **Reading.** The v1.2 scrolling and place oracles pass on documents with images, callouts and colored code.
2. **Tables.** A table typed only with letters, `Tab` and `Return` is valid for cmark-gfm.
3. **Out.** In Dark mode, a spec with a table and a code block prints dark on white with nothing cut off, and the editor looks the same afterwards.
4. **In.** Saved clipboards from Safari, Chrome, Google Sheets, Excel and Numbers keep their links and tables. One Undo removes the paste.
5. **Speed.** The limits of v1 hold with all of this on.

---

## 4. What Galley says no to

These come up often for editors like this one. They would make Galley a different app or break a promise.

- **Plugins.** A plugin can change bytes the user never touched, and Obsidian now has to scan its plugins for malware.
- **Tidying the source.** Realigning pipes, renumbering whole files or trimming spaces. Align on screen only.
- **Vim mode.** A second key system touches every input path.
- **Wiki links, tags and graphs.** They turn an editor into a note database.
- **AI writing or chat.**
- **Math and web content through a browser engine.** Math source stays readable as it is.

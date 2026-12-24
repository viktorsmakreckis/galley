# Galley

Galley is a native macOS live-preview plain-text Markdown editor built with AppKit and TextKit 2. Raw Markdown stays untouched on disk.

Galley conceals inactive inline syntax delimiters and reveals them when your caret enters an inline span. Heading `#` and blockquote `>` markers hang in the left margin so document structure stays visible.

You can switch live between two modes and keep your scroll position, selection, and undo history:

- **Technical IDE mode.** Folders open in this mode with a `.gitignore`-aware file tree, a document outline, a breadcrumb bar, and a status strip.
- **Monospace Writer mode.** Standalone files open in this mode with a borderless prose column and a toggleable outline popover.

You save files explicitly with `Cmd+S`. Each atomic save preserves encoding, UTF-8 BOM, line endings, trailing newline, POSIX permissions, and extended attributes. If an external edit changes a dirty buffer on disk, Galley shows a non-blocking conflict banner. You can choose **Reload from Disk**, **Keep My Edits**, or **View Diff**.

## Requirements

Galley runs on macOS 15 Sequoia or newer on Apple Silicon (`arm64`). To build from source, you need Swift 6.0 or newer.

## Install

Install Galley with Homebrew Cask:

```sh
brew install --cask viktorsmakreckis/tap/galley
```

Homebrew installs `Galley.app` in `/Applications` and links the `galley` CLI on your `PATH`.

## CLI usage

Run `galley` from a terminal to launch Galley or open files and folders:

- `galley` launches `Galley.app`.
- `galley path/to/file.md` opens a file in Monospace Writer mode.
- `galley .` or `galley path/to/folder` opens a folder in Technical IDE mode.
- `galley --version` or `galley -v` prints the installed version.
- `galley --help` or `galley -h` prints usage help.

## Keyboard shortcuts

Galley defines these default shortcuts:

| Shortcut | Action |
| --- | --- |
| `Cmd+T` | Open Quick Switcher |
| `Cmd+Shift+P` | Open Command Palette |
| `Cmd+Return` | Follow the link at the caret |
| `Cmd+Click` a link | Follow the link |
| Click a task checkbox | Check or uncheck the task |
| `Cmd+F` | Find in the document |
| `Cmd+Opt+F` | Find and replace |
| `Cmd+G` and `Cmd+Shift+G` | Go to the next or previous match |
| `Cmd+N` | New File |
| `Cmd+S` | Save active buffer |
| `Cmd+Shift+S` | Save As |
| `Return` | Continue the list, task or quote. On an empty item, end it |
| `Tab` and `Shift+Tab` | Indent or outdent list items |
| `Cmd+B` | Bold |
| `Cmd+I` | Italic |
| `Cmd+Shift+X` | Strikethrough |
| `Cmd+E` | Inline code |
| `Cmd+K` | Insert a link. A copied web address becomes its destination |
| `Cmd+L` | Check or uncheck the task, or make the line a task |
| `Cmd+C` | Copy raw Markdown source |
| `Cmd+Shift+C` | Copy rendered rich text as HTML, RTF, and plain-text fallback |
| `Cmd+Shift+Opt+C` | Copy repo-relative path and heading anchor |
| `Cmd+Shift+Opt+V` | Paste as Is, without fitting the text into the list, quote or code block |
| `Cmd+Shift+\` | Toggle document outline |
| `Cmd+Shift+M` | Toggle between Technical IDE and Monospace Writer modes |
| `Cmd+1` through `Cmd+9` | Switch to Workspace 1 through 9 |
| `Cmd+Shift+[` and `Cmd+Shift+]` | Switch to previous or next Workspace |

You can override default Command shortcuts in `~/.config/galley/keymap.json`.

## Build from source

Build the release bundle into `.build/release/Galley.app`:

```sh
./scripts/build-app.sh release
```

Launch `Galley.app` on a Markdown file:

```sh
./.build/release/Galley.app/Contents/MacOS/GalleyApp README.md
```

Run the test suite:

```sh
swift test
```

## Documentation

Read [docs/v1/SPEC.md](docs/v1/SPEC.md) for the v1 architecture and product specification.

## License

Galley is licensed under the MIT License. Read the full text in [LICENSE](LICENSE).

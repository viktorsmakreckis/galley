#!/usr/bin/env python3

import argparse
import json
import os
import random
import shutil
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = REPO_ROOT / ".build" / "test-corpus"
COMMONMARK_FIXTURE = REPO_ROOT / "Tests" / "Fixtures" / "commonmark_0.31.2_spec.json"


def generate_markdown_corpus(output_root: Path) -> None:
    md_dir = output_root / "markdown"
    md_dir.mkdir(parents=True, exist_ok=True)

    if not COMMONMARK_FIXTURE.is_file():
        raise FileNotFoundError(f"Missing CommonMark fixture at {COMMONMARK_FIXTURE}")

    spec_dest = md_dir / "commonmark_0.31.2_spec.json"
    shutil.copyfile(COMMONMARK_FIXTURE, spec_dest)
    spec = json.loads(spec_dest.read_text(encoding="utf-8"))
    print(f"CommonMark spec.json: {len(spec)} examples")

    gfm_md = """# Top ATX Heading

Some intro paragraph with **bold**, *italic*, ~~strikethrough~~, and `inline code`.

Setext Heading One
==================

Setext Heading Two
------------------

## Heading With `Code` and [Ref Link][ref1]

```markdown
# Not A Heading Inside Backtick Fence
## Also Not A Heading
Setext Inside Fence
-------------------
```

~~~
# Not A Heading Inside Tilde Fence
~~~

    # Not A Heading Inside Indented Code Block

> ### Heading Inside Blockquote

- List item
  #### Heading Inside List Item

| Column A | Column B | Column C |
| :--- | :---: | ---: |
| Alpha | `beta` | **gamma** |
| [link](https://example.com) | ~~del~~ | 123 |

- [x] Completed task item
- [ ] Pending task item with https://galley.example.com

### Closing Hash Heading ###

[ref1]: https://commonmark.org "CommonMark Spec"

```swift
// Unclosed fence at EOF: headings below must NOT appear in outline
# Fake Heading After Unclosed Fence
let x = 42
"""
    (md_dir / "gfm_edge_cases.md").write_text(gfm_md, encoding="utf-8")

    expected_headings = [
        {"level": 1, "text": "Top ATX Heading", "line": 1},
        {"level": 1, "text": "Setext Heading One", "line": 5},
        {"level": 2, "text": "Setext Heading Two", "line": 8},
        {"level": 2, "text": "Heading With `Code` and [Ref Link][ref1]", "line": 11},
        {"level": 3, "text": "Heading Inside Blockquote", "line": 26},
        {"level": 4, "text": "Heading Inside List Item", "line": 29},
        {"level": 3, "text": "Closing Hash Heading", "line": 39},
    ]
    (md_dir / "gfm_expected_headings.json").write_text(
        json.dumps(expected_headings, indent=2) + "\n", encoding="utf-8"
    )

    lines = ["# Galley 50k Stress Document", ""]
    section = 0
    while len(lines) < 50000:
        section += 1
        lines.append(f"## Section {section}: Incremental Parsing and Layout")
        lines.append("")
        for p in range(3):
            lines.append(
                f"Paragraph {section}.{p} discusses **TextKit 2** viewport layout, "
                f"*incremental* syntax parsing with `tree-sitter-markdown`, and "
                f"[document links](https://galley.local/sec/{section}/{p}) across native buffers."
            )
            lines.append("")
        if section % 5 == 0:
            lines.append("```swift")
            lines.append(f"struct Section{section} {{")
            lines.append(f"    let value: Int = {section}")
            lines.append("    func render() -> String { \"hello\" }")
            lines.append("}")
            lines.append("```")
            lines.append("")
        if section % 7 == 0:
            lines.append(f"- Item **alpha** with `code_{section}` and emoji 👩‍👩‍👧‍👦")
            lines.append(f"- Item *beta* with 日本語テキスト and café combining e\u0301")
            lines.append("")
        if section % 11 == 0:
            lines.append(f"> Quoted note for section {section} with ~~old~~ **new** phrasing.")
            lines.append("")
    lines = lines[:50000]
    hostile_50k = md_dir / "hostile_50k.md"
    hostile_50k.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"hostile_50k.md: {len(lines)} lines, {hostile_50k.stat().st_size:,} bytes")

    long_para_words = []
    while sum(len(w) + 1 for w in long_para_words) < 10200:
        long_para_words.append("galley")
        long_para_words.append("**boldword**")
        long_para_words.append("`token`")
        long_para_words.append("naïve")
    long_para = " ".join(long_para_words)
    hostile_unicode = "\n".join([
        "# Hostile Unicode & Wrapping Test",
        "",
        "## ZWJ Emoji & Surrogate Pairs",
        "Family **👩‍👩‍👧‍👦 bold emoji** and flag *🇺🇸 italic* and skin-tone `🧑🏽‍💻 code` and [link 🏳️‍🌈](https://example.com).",
        "",
        "## Combining Diacritics (NFD vs NFC)",
        "Decomposed: **cafe\u0301** and *re\u0301sume\u0301* and Zalgo `a\u0300\u0301\u0302\u0303\u0304`.",
        "",
        "## Mixed CJK, RTL (Arabic/Hebrew), and Markdown Delimiters",
        "日本語の**太字テキスト**と*斜体*と`コード`が混在しています。",
        "Mixed RTL: مرحبا **بالعالم** and שלום *עולם* with `[رابط](https://example.org)` inside Latin prose.",
        "",
        "## 10k-Character Wrapped Paragraph",
        long_para,
        "",
    ])
    (md_dir / "hostile_unicode.md").write_text(hostile_unicode, encoding="utf-8")

    crlf_bytes = "# CRLF Heading\r\n\r\nLine **one** with CRLF.\r\nLine *two* with `code`.\r\n".encode("utf-8")
    (md_dir / "hostile_crlf.md").write_bytes(crlf_bytes)

    mixed_bytes = b"# Mixed EOL\r\nUnix line\nWindows line\r\nOld Mac line\rFinal **line**\n"
    (md_dir / "hostile_mixed_eol.md").write_bytes(mixed_bytes)

    bom_bytes = b"\xef\xbb\xbf# BOM Heading\n\nNo trailing newline with **bold** and `code`"
    (md_dir / "hostile_bom_no_trailing_nl.md").write_bytes(bom_bytes)

    showcase = """# Galley Live Preview

Galley keeps **plain-text Markdown** on disk while rendering *quiet, readable prose* on screen. Edit `NSTextLayoutManager` tokens directly without leaving your document.

## Typography & Inline Syntax

When the caret moves into a **formatted span**, raw delimiters reveal cleanly so edits stay exact. See the [TextKit 2 architecture notes](https://developer.apple.com/documentation/appkit/textkit) for layout fragment behavior.

> A native macOS editor should never fall back to TextKit 1, hitch while scrolling 50,000 lines, or corrupt line endings on save.

### Code, Lists, and Unicode

- Zero-copy UTF-8 to UTF-16 incremental bridge with `tree-sitter-markdown`
- Mixed Unicode: **👩‍👩‍👧‍👦 family**, café (e\u0301), 日本語**太字**, and مرحبا *بالعالم*
- Preserves CRLF, UTF-8 BOM, and missing trailing newlines byte-for-byte

```swift
func concealRange(_ range: NSTextRange, in layoutManager: NSTextLayoutManager) {
    layoutManager.setRenderingAttributes([.foregroundColor: NSColor.tertiaryLabelColor], for: range)
}
```
"""
    (md_dir / "showcase_sample.md").write_text(showcase, encoding="utf-8")


def generate_git_torture_corpus(output_root: Path) -> None:
    git_dir = output_root / "git_torture"
    if git_dir.exists():
        shutil.rmtree(git_dir)
    git_dir.mkdir(parents=True)

    git_env = os.environ.copy()
    git_env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    git_env["GIT_CONFIG_SYSTEM"] = "/dev/null"

    def git(*args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["git", "-c", "commit.gpgsign=false", "-c", "core.excludesfile=", *args],
            cwd=git_dir,
            env=git_env,
            check=check,
            capture_output=True,
            text=True,
        )

    git("init", "-b", "main")
    git("config", "user.name", "Galley Test")
    git("config", "user.email", "galley@example.local")

    (git_dir / ".gitignore").write_text(
        "\n".join([
            "# Root ignore rules",
            "*.log",
            "!important.log",
            "build/",
            "!build_keep/",
            "*.tmp",
            "/root_only.txt",
            "cache/**/junk.dat",
            "dist/*.map",
            "!dist/critical.map",
            "",
        ]),
        encoding="utf-8",
    )

    (git_dir / ".git" / "info" / "exclude").write_text(
        "*.secret\nlocal_scratch/\n",
        encoding="utf-8",
    )

    (git_dir / "packages" / "core").mkdir(parents=True)
    (git_dir / "packages" / "core" / ".gitignore").write_text(
        "*.gen.swift\n!keep.gen.swift\n# Re-include tmp inside core\n!*.tmp\n",
        encoding="utf-8",
    )

    (git_dir / "packages" / "web").mkdir(parents=True)
    (git_dir / "packages" / "web" / ".gitignore").write_text(
        "node_modules/\n*.bundle.js\n!vendor.bundle.js\n",
        encoding="utf-8",
    )

    (git_dir / "docs").mkdir(parents=True)
    (git_dir / "docs" / ".gitignore").write_text(
        "drafts/*.md\n!drafts/published.md\n",
        encoding="utf-8",
    )

    for d in range(14):
        sub = git_dir / "packages" / f"mod_{d:02d}"
        sub.mkdir(parents=True, exist_ok=True)
        for f in range(30):
            (sub / f"File_{d:02d}_{f:02d}.md").write_text(
                f"# Module {d} File {f}\n\nBranch: main\nContent line {d}-{f}\n",
                encoding="utf-8",
            )

    test_files = [
        "root_only.txt",
        "sub/root_only.txt",
        "debug.log",
        "important.log",
        "packages/core/debug.log",
        "packages/core/important.log",
        "packages/core/auto.gen.swift",
        "packages/core/keep.gen.swift",
        "packages/core/temp.tmp",
        "packages/web/temp.tmp",
        "packages/web/node_modules/pkg/index.js",
        "packages/web/app.bundle.js",
        "packages/web/vendor.bundle.js",
        "docs/drafts/wip.md",
        "docs/drafts/published.md",
        "docs/guide.md",
        "build/out.o",
        "build_keep/readme.md",
        "cache/a/b/junk.dat",
        "cache/junk.dat",
        "dist/app.map",
        "dist/critical.map",
        "keys.secret",
        "local_scratch/notes.md",
        "packages/core/nested.secret",
    ]
    for rel in test_files:
        p = git_dir / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(f"fixture {rel}\n", encoding="utf-8")

    loop_dir = git_dir / "packages" / "symlink_loop"
    loop_dir.mkdir(parents=True, exist_ok=True)
    (loop_dir / "real.md").write_text("# Real file next to symlink loop\n", encoding="utf-8")
    os.symlink("..", loop_dir / "parent_loop")
    os.symlink(".", loop_dir / "self_loop")

    git("add", ".gitignore", "packages/core/.gitignore", "packages/web/.gitignore", "docs/.gitignore")
    git(
        "add",
        "packages/mod_00", "packages/mod_01", "packages/mod_02", "packages/mod_03",
        "packages/mod_04", "packages/mod_05", "packages/mod_06", "packages/mod_07",
        "packages/mod_08", "packages/mod_09", "packages/mod_10", "packages/mod_11",
        "packages/mod_12", "packages/mod_13",
    )
    git("add", "docs/guide.md", "docs/drafts/published.md", "important.log", "build_keep/readme.md")
    git("commit", "-m", "Initial main branch")

    git("checkout", "-b", "feature-branch")
    for d in range(14):
        sub = git_dir / "packages" / f"mod_{d:02d}"
        for f in range(30):
            if d * 30 + f < 400:
                (sub / f"File_{d:02d}_{f:02d}.md").write_text(
                    f"# Module {d} File {f}\n\nBranch: feature-branch\nUpdated content {d}-{f}\nExtra line!\n",
                    encoding="utf-8",
                )
    git("add", "-A", "packages/mod_*")
    git("commit", "-m", "Modify 400 files on feature-branch")
    git("checkout", "main")

    probe_paths = sorted(set(test_files + [
        "packages/mod_00/File_00_00.md",
        "packages/symlink_loop/real.md",
        "docs/sub/deep.log",
        "docs/sub/important.log",
        "build/nested/file.txt",
        "sub/build/file.txt",
        "packages/core/sub/auto.gen.swift",
        "packages/core/sub/keep.gen.swift",
        "packages/web/sub/node_modules/a.js",
        "dist/sub/app.map",
    ]))
    ground_truth = {}
    for rel in probe_paths:
        res = git("check-ignore", "-q", "--no-index", rel, check=False)
        ground_truth[rel] = res.returncode == 0

    (output_root / "git_ignore_oracle.json").write_text(
        json.dumps(ground_truth, indent=2) + "\n", encoding="utf-8"
    )
    print(f"git_torture repo created: 420 tracked files, 2 branches, {len(ground_truth)} gitignore oracle cases")


def generate_nav_benchmark(output_root: Path) -> None:
    nav_dir = output_root / "nav_benchmark"
    nav_dir.mkdir(parents=True, exist_ok=True)
    rng = random.Random(2026)

    curated = [
        "Package.swift",
        "README.md",
        "Sources/GalleyCore/Encoding/FileEncodingDetector.swift",
        "Sources/GalleyCore/Encoding/LineEndingPreserver.swift",
        "Sources/GalleyCore/Bridge/UTF8UTF16IndexBridge.swift",
        "Sources/GalleyCore/Parser/DualGrammarMarkdownParser.swift",
        "Sources/GalleyCore/Parser/IncrementalTreeSyncEngine.swift",
        "Sources/GalleyCore/Parser/DocumentSymbolExtractor.swift",
        "Sources/GalleyCore/Concealment/ConcealmentRangeModel.swift",
        "Sources/GalleyCore/Concealment/AtomicRangeResolver.swift",
        "Sources/GalleyCore/Worktree/GitIgnoreRuleMatcher.swift",
        "Sources/GalleyCore/Worktree/WorktreeSnapshotDiff.swift",
        "Sources/GalleyCore/Search/FuzzyFrecencyRanker.swift",
        "Sources/GalleyCore/Search/FrecencyStore.swift",
        "Sources/GalleyCore/Keymap/KeymapContextResolver.swift",
        "Sources/GalleyApp/Editor/TextKit2/GalleyTextView.swift",
        "Sources/GalleyApp/Editor/TextKit2/GalleyTextLayoutFragment.swift",
        "Sources/GalleyApp/Editor/TextKit2/ConcealmentLayoutDelegate.swift",
        "Sources/GalleyApp/Editor/TextKit2/ViewportLayoutObserver.swift",
        "Sources/GalleyApp/Editor/Clipboard/MarkdownClipboardController.swift",
        "Sources/GalleyApp/Workspace/WorkspaceController.swift",
        "Sources/GalleyApp/Workspace/WorkspaceStateSnapshot.swift",
        "Sources/GalleyApp/Workspace/FSEventsDirectoryWatcher.swift",
        "Sources/GalleyApp/Workspace/CoordinatedFileLoader.swift",
        "Sources/GalleyApp/Palette/CommandPaletteWindowController.swift",
        "Sources/GalleyApp/Palette/QuickSwitcherViewController.swift",
        "Sources/GalleyApp/Outline/DocumentOutlineSidebarController.swift",
        "Sources/GalleyApp/Chrome/DirtyBufferBannerView.swift",
        "Sources/GalleyApp/Chrome/MainWindowController.swift",
        "Sources/GalleyApp/Menu/AppMenuValidationCoordinator.swift",
        "Tests/GalleyCoreTests/UTF8UTF16IndexBridgeTests.swift",
        "Tests/GalleyCoreTests/DualGrammarFuzzTests.swift",
        "Tests/GalleyCoreTests/GitIgnoreParityTests.swift",
        "Tests/GalleyCoreTests/FuzzyFrecencyRankerTests.swift",
        "Tests/GalleyAppTests/TextKit2FallbackGuardTests.swift",
        "Tests/GalleyAppTests/WorkspaceSwitchLatencyTests.swift",
        "docs/architecture/textkit2-concealment.md",
        "docs/architecture/tree-sitter-sync.md",
        "docs/architecture/worktree-fsevents.md",
        "docs/guides/keyboard-shortcuts.md",
        "docs/README.md",
        "packages/editor/README.md",
        "packages/editor/src/index.ts",
        "packages/parser/src/index.ts",
        "packages/ui/src/components/CommandPalette.tsx",
        "packages/ui/src/components/QuickSwitcher.tsx",
        "packages/ui/src/components/OutlineTreeView.tsx",
        "scripts/benchmark_textkit2.swift",
        "scripts/verify_lossless_git.sh",
    ]

    roots = ["Sources", "Tests", "packages", "docs", "examples", "vendor", "apps", "libs", "services", "tools"]
    modules = [
        "Core", "Editor", "Layout", "Rendering", "Storage", "Search", "Index", "Network", "Sync",
        "Workspace", "Document", "Markdown", "Parser", "Lexer", "Syntax", "Theme", "Chrome", "Menu",
        "Window", "Input", "Keymap", "Accessibility", "Clipboard", "Diagnostics", "Telemetry", "Cache",
        "FileSystem", "Git", "Diff", "Merge", "History", "Undo", "Selection", "Caret", "Scroll", "Outline",
        "Preview", "Export", "Import", "Settings", "Preferences", "Plugins", "Extensions", "Scripting",
    ]
    subfolders = [
        "Models", "Views", "Controllers", "Services", "Utils", "Helpers", "Adapters", "Protocols",
        "Impl", "Internal", "Private", "Public", "Handlers", "Workers", "Fixtures", "Snapshots",
        "Components", "Hooks", "Reducers", "Actions", "Selectors", "Middleware", "Queries", "Schemas",
    ]
    prefixes = [
        "Default", "Custom", "Cached", "Async", "Sync", "Fast", "Incremental", "Lazy", "Virtual",
        "Native", "AppKit", "TextKit", "Buffered", "Atomic", "Coordinated", "Coalesced", "Managed",
        "Mutable", "Immutable", "ReadOnly", "Live", "Static", "Dynamic", "Scoped", "Global", "Local",
    ]
    nouns = [
        "Manager", "Controller", "Engine", "Builder", "Resolver", "Provider", "Coordinator", "Observer",
        "Delegate", "Adapter", "Store", "Repository", "Cache", "Index", "Scanner", "Parser", "Renderer",
        "Fragment", "Layout", "Buffer", "Snapshot", "Tracker", "Watcher", "Queue", "Dispatcher",
        "Validator", "Formatter", "Encoder", "Decoder", "Matcher", "Ranker", "Filter", "Registry",
    ]
    exts = [".swift", ".md", ".ts", ".tsx", ".json", ".h", ".c", ".yaml", ".txt"]

    path_set = set(curated)
    paths = list(curated)

    while len(paths) < 35000:
        r = rng.choice(roots)
        m = rng.choice(modules)
        sf = rng.choice(subfolders)
        if rng.random() < 0.3:
            sub2 = rng.choice(subfolders)
            dir_part = f"{r}/{m}/{sf}/{sub2}"
        else:
            dir_part = f"{r}/{m}/{sf}"
        if rng.random() < 0.08:
            fname = rng.choice(["README.md", "index.ts", "Package.swift", "Config.json", "Types.swift"])
        else:
            fname = f"{rng.choice(prefixes)}{rng.choice(modules)}{rng.choice(nouns)}{rng.choice(exts)}"
        full = f"{dir_part}/{fname}"
        if full not in path_set:
            path_set.add(full)
            paths.append(full)

    (nav_dir / "paths_35k.txt").write_text("\n".join(paths) + "\n", encoding="utf-8")

    queries = [
        {"query": "u8u16ib", "expected": "Sources/GalleyCore/Bridge/UTF8UTF16IndexBridge.swift", "category": "camelCase"},
        {"query": "dgmp", "expected": "Sources/GalleyCore/Parser/DualGrammarMarkdownParser.swift", "category": "camelCase"},
        {"query": "itse", "expected": "Sources/GalleyCore/Parser/IncrementalTreeSyncEngine.swift", "category": "camelCase"},
        {"query": "dse", "expected": "Sources/GalleyCore/Parser/DocumentSymbolExtractor.swift", "category": "camelCase"},
        {"query": "crm", "expected": "Sources/GalleyCore/Concealment/ConcealmentRangeModel.swift", "category": "camelCase"},
        {"query": "girm", "expected": "Sources/GalleyCore/Worktree/GitIgnoreRuleMatcher.swift", "category": "camelCase"},
        {"query": "wsd", "expected": "Sources/GalleyCore/Worktree/WorktreeSnapshotDiff.swift", "category": "camelCase"},
        {"query": "ffr", "expected": "Sources/GalleyCore/Search/FuzzyFrecencyRanker.swift", "category": "camelCase"},
        {"query": "kcr", "expected": "Sources/GalleyCore/Keymap/KeymapContextResolver.swift", "category": "camelCase"},
        {"query": "gtlf", "expected": "Sources/GalleyApp/Editor/TextKit2/GalleyTextLayoutFragment.swift", "category": "camelCase"},
        {"query": "cld", "expected": "Sources/GalleyApp/Editor/TextKit2/ConcealmentLayoutDelegate.swift", "category": "camelCase"},
        {"query": "vlo", "expected": "Sources/GalleyApp/Editor/TextKit2/ViewportLayoutObserver.swift", "category": "camelCase"},
        {"query": "mcc", "expected": "Sources/GalleyApp/Editor/Clipboard/MarkdownClipboardController.swift", "category": "camelCase"},
        {"query": "fdw", "expected": "Sources/GalleyApp/Workspace/FSEventsDirectoryWatcher.swift", "category": "camelCase"},
        {"query": "cfl", "expected": "Sources/GalleyApp/Workspace/CoordinatedFileLoader.swift", "category": "camelCase"},
        {"query": "cpwc", "expected": "Sources/GalleyApp/Palette/CommandPaletteWindowController.swift", "category": "camelCase"},
        {"query": "qsvc", "expected": "Sources/GalleyApp/Palette/QuickSwitcherViewController.swift", "category": "camelCase"},
        {"query": "dosc", "expected": "Sources/GalleyApp/Outline/DocumentOutlineSidebarController.swift", "category": "camelCase"},
        {"query": "dbbv", "expected": "Sources/GalleyApp/Chrome/DirtyBufferBannerView.swift", "category": "camelCase"},
        {"query": "amvc", "expected": "Sources/GalleyApp/Menu/AppMenuValidationCoordinator.swift", "category": "camelCase"},
        {"query": "gc/enc/fed", "expected": "Sources/GalleyCore/Encoding/FileEncodingDetector.swift", "category": "path_boundary"},
        {"query": "gc/enc/lep", "expected": "Sources/GalleyCore/Encoding/LineEndingPreserver.swift", "category": "path_boundary"},
        {"query": "gc/par/dual", "expected": "Sources/GalleyCore/Parser/DualGrammarMarkdownParser.swift", "category": "path_boundary"},
        {"query": "gc/con/atom", "expected": "Sources/GalleyCore/Concealment/AtomicRangeResolver.swift", "category": "path_boundary"},
        {"query": "gc/wt/gitig", "expected": "Sources/GalleyCore/Worktree/GitIgnoreRuleMatcher.swift", "category": "path_boundary"},
        {"query": "ga/tk2/gtv", "expected": "Sources/GalleyApp/Editor/TextKit2/GalleyTextView.swift", "category": "path_boundary"},
        {"query": "ga/tk2/frag", "expected": "Sources/GalleyApp/Editor/TextKit2/GalleyTextLayoutFragment.swift", "category": "path_boundary"},
        {"query": "ga/ws/fsev", "expected": "Sources/GalleyApp/Workspace/FSEventsDirectoryWatcher.swift", "category": "path_boundary"},
        {"query": "ga/ws/snap", "expected": "Sources/GalleyApp/Workspace/WorkspaceStateSnapshot.swift", "category": "path_boundary"},
        {"query": "ga/pal/cmd", "expected": "Sources/GalleyApp/Palette/CommandPaletteWindowController.swift", "category": "path_boundary"},
        {"query": "ga/chr/dirty", "expected": "Sources/GalleyApp/Chrome/DirtyBufferBannerView.swift", "category": "path_boundary"},
        {"query": "ga/chr/mwc", "expected": "Sources/GalleyApp/Chrome/MainWindowController.swift", "category": "path_boundary"},
        {"query": "docs/arch/tk2", "expected": "docs/architecture/textkit2-concealment.md", "category": "path_boundary"},
        {"query": "docs/arch/ts", "expected": "docs/architecture/tree-sitter-sync.md", "category": "path_boundary"},
        {"query": "docs/arch/fsev", "expected": "docs/architecture/worktree-fsevents.md", "category": "path_boundary"},
        {"query": "docs/kb", "expected": "docs/guides/keyboard-shortcuts.md", "category": "path_boundary"},
        {"query": "tests/fuzz", "expected": "Tests/GalleyCoreTests/DualGrammarFuzzTests.swift", "category": "path_boundary"},
        {"query": "tests/tk2", "expected": "Tests/GalleyAppTests/TextKit2FallbackGuardTests.swift", "category": "path_boundary"},
        {"query": "pkg/ed/idx", "expected": "packages/editor/src/index.ts", "category": "path_boundary"},
        {"query": "pkg/ui/pal", "expected": "packages/ui/src/components/CommandPalette.tsx", "category": "path_boundary"},
        {"query": "GalleyTextView.swift", "expected": "Sources/GalleyApp/Editor/TextKit2/GalleyTextView.swift", "category": "exact_basename"},
        {"query": "FrecencyStore.swift", "expected": "Sources/GalleyCore/Search/FrecencyStore.swift", "category": "exact_basename"},
        {"query": "WorkspaceController.swift", "expected": "Sources/GalleyApp/Workspace/WorkspaceController.swift", "category": "exact_basename"},
        {"query": "DirtyBufferBannerView.swift", "expected": "Sources/GalleyApp/Chrome/DirtyBufferBannerView.swift", "category": "exact_basename"},
        {"query": "GitIgnoreParityTests.swift", "expected": "Tests/GalleyCoreTests/GitIgnoreParityTests.swift", "category": "exact_basename"},
        {"query": "benchmark_textkit2.swift", "expected": "scripts/benchmark_textkit2.swift", "category": "exact_basename"},
        {"query": "verify_lossless_git.sh", "expected": "scripts/verify_lossless_git.sh", "category": "exact_basename"},
        {"query": "keyboard-shortcuts.md", "expected": "docs/guides/keyboard-shortcuts.md", "category": "exact_basename"},
        {"query": "textkit2-concealment.md", "expected": "docs/architecture/textkit2-concealment.md", "category": "exact_basename"},
        {"query": "QuickSwitcher.tsx", "expected": "packages/ui/src/components/QuickSwitcher.tsx", "category": "exact_basename"},
        {"query": "OutlineTreeView.tsx", "expected": "packages/ui/src/components/OutlineTreeView.tsx", "category": "exact_basename"},
        {"query": "Package.swift", "expected": "Package.swift", "category": "exact_basename"},
        {"query": "README.md", "expected": "README.md", "category": "exact_basename"},
        {"query": "MainWindowController.swift", "expected": "Sources/GalleyApp/Chrome/MainWindowController.swift", "category": "exact_basename"},
        {"query": "AtomicRangeResolver.swift", "expected": "Sources/GalleyCore/Concealment/AtomicRangeResolver.swift", "category": "exact_basename"},
        {"query": "utf8bridge", "expected": "Sources/GalleyCore/Bridge/UTF8UTF16IndexBridge.swift", "category": "partial_fuzzy"},
        {"query": "lineending", "expected": "Sources/GalleyCore/Encoding/LineEndingPreserver.swift", "category": "partial_fuzzy"},
        {"query": "fileenc", "expected": "Sources/GalleyCore/Encoding/FileEncodingDetector.swift", "category": "partial_fuzzy"},
        {"query": "dualgram", "expected": "Sources/GalleyCore/Parser/DualGrammarMarkdownParser.swift", "category": "partial_fuzzy"},
        {"query": "treesync", "expected": "Sources/GalleyCore/Parser/IncrementalTreeSyncEngine.swift", "category": "partial_fuzzy"},
        {"query": "symbolext", "expected": "Sources/GalleyCore/Parser/DocumentSymbolExtractor.swift", "category": "partial_fuzzy"},
        {"query": "concealrange", "expected": "Sources/GalleyCore/Concealment/ConcealmentRangeModel.swift", "category": "partial_fuzzy"},
        {"query": "frecencyrank", "expected": "Sources/GalleyCore/Search/FuzzyFrecencyRanker.swift", "category": "partial_fuzzy"},
        {"query": "keymapres", "expected": "Sources/GalleyCore/Keymap/KeymapContextResolver.swift", "category": "partial_fuzzy"},
        {"query": "layoutfrag", "expected": "Sources/GalleyApp/Editor/TextKit2/GalleyTextLayoutFragment.swift", "category": "partial_fuzzy"},
        {"query": "mdclip", "expected": "Sources/GalleyApp/Editor/Clipboard/MarkdownClipboardController.swift", "category": "partial_fuzzy"},
        {"query": "coordload", "expected": "Sources/GalleyApp/Workspace/CoordinatedFileLoader.swift", "category": "partial_fuzzy"},
        {"query": "outlineside", "expected": "Sources/GalleyApp/Outline/DocumentOutlineSidebarController.swift", "category": "partial_fuzzy"},
        {"query": "menuvalid", "expected": "Sources/GalleyApp/Menu/AppMenuValidationCoordinator.swift", "category": "partial_fuzzy"},
        {"query": "switchlat", "expected": "Tests/GalleyAppTests/WorkspaceSwitchLatencyTests.swift", "category": "partial_fuzzy"},
        {"query": "readme", "expected": "packages/editor/README.md", "category": "frecency", "recent": [
            {"path": "packages/editor/README.md", "visits": 8, "hours_ago": 0.5}
        ]},
        {"query": "readme", "expected": "docs/README.md", "category": "frecency", "recent": [
            {"path": "docs/README.md", "visits": 6, "hours_ago": 1.0}
        ]},
        {"query": "index.ts", "expected": "packages/parser/src/index.ts", "category": "frecency", "recent": [
            {"path": "packages/parser/src/index.ts", "visits": 12, "hours_ago": 0.2}
        ]},
        {"query": "index.ts", "expected": "packages/editor/src/index.ts", "category": "frecency", "recent": [
            {"path": "packages/editor/src/index.ts", "visits": 10, "hours_ago": 0.3}
        ]},
        {"query": "palette", "expected": "Sources/GalleyApp/Palette/CommandPaletteWindowController.swift", "category": "frecency", "recent": [
            {"path": "Sources/GalleyApp/Palette/CommandPaletteWindowController.swift", "visits": 7, "hours_ago": 0.5}
        ]},
        {"query": "palette", "expected": "packages/ui/src/components/CommandPalette.tsx", "category": "frecency", "recent": [
            {"path": "packages/ui/src/components/CommandPalette.tsx", "visits": 9, "hours_ago": 0.2}
        ]},
        {"query": "switcher", "expected": "Sources/GalleyApp/Palette/QuickSwitcherViewController.swift", "category": "frecency", "recent": [
            {"path": "Sources/GalleyApp/Palette/QuickSwitcherViewController.swift", "visits": 5, "hours_ago": 0.4}
        ]},
        {"query": "switcher", "expected": "packages/ui/src/components/QuickSwitcher.tsx", "category": "frecency", "recent": [
            {"path": "packages/ui/src/components/QuickSwitcher.tsx", "visits": 11, "hours_ago": 0.1}
        ]},
        {"query": "outline", "expected": "Sources/GalleyApp/Outline/DocumentOutlineSidebarController.swift", "category": "frecency", "recent": [
            {"path": "Sources/GalleyApp/Outline/DocumentOutlineSidebarController.swift", "visits": 6, "hours_ago": 0.5}
        ]},
        {"query": "gitignore", "expected": "Sources/GalleyCore/Worktree/GitIgnoreRuleMatcher.swift", "category": "frecency", "recent": [
            {"path": "Sources/GalleyCore/Worktree/GitIgnoreRuleMatcher.swift", "visits": 9, "hours_ago": 0.3}
        ]},
    ]
    (nav_dir / "queries_labeled.json").write_text(
        json.dumps(queries, indent=2) + "\n", encoding="utf-8"
    )
    print(f"nav_benchmark: {len(paths):,} paths, {len(queries)} labeled queries")


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate offline Galley test corpora.")
    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT,
        help="Destination directory for generated corpora.",
    )
    args = parser.parse_args()
    output_root = args.output.resolve()
    output_root.mkdir(parents=True, exist_ok=True)

    generate_markdown_corpus(output_root)
    generate_git_torture_corpus(output_root)
    generate_nav_benchmark(output_root)
    print(f"Corpus generation complete: {output_root}")


if __name__ == "__main__":
    main()

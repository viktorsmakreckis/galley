# Changelog

## [1.1.1](https://github.com/viktorsmakreckis/galley/compare/v1.1.0...v1.1.1) (2026-12-24)


### Bug Fixes

* **editor:** never show an empty page after the text gets shorter ([#61](https://github.com/viktorsmakreckis/galley/issues/61)) ([4a42dbd](https://github.com/viktorsmakreckis/galley/commit/4a42dbdcd7c37d492f572bf3af1aae9b40712fcf))
* **editor:** show every line while scrolling and never freeze while editing ([#53](https://github.com/viktorsmakreckis/galley/issues/53)) ([a290019](https://github.com/viktorsmakreckis/galley/commit/a290019e261b4e2e5d92b1b26df29563529fc489))
* **editor:** stop three ways to freeze or crash Galley ([#56](https://github.com/viktorsmakreckis/galley/issues/56)) ([0a16f1f](https://github.com/viktorsmakreckis/galley/commit/0a16f1fae03e19b4ac2bc9b8eddf58221bc78c6f))
* **release:** require macOS 15, macOS 14 users keep Galley 1.1.0 ([17a8b6f](https://github.com/viktorsmakreckis/galley/commit/17a8b6f77d42b051d5fbab4e5cbcb7ed9a9c8274))

## [1.1.0](https://github.com/viktorsmakreckis/galley/compare/v1.0.0...v1.1.0) (2026-12-22)


### Features

* **appearance:** add System, Light, and Dark AppearanceController and adaptive palettes ([#31](https://github.com/viktorsmakreckis/galley/issues/31)) ([bf827bd](https://github.com/viktorsmakreckis/galley/commit/bf827bdcf4e1fbb243ff887ee2f7e5688f683333))
* **chrome,panels:** clean up PathBreadcrumbBar, FloatingOutlinePopoverView, and panel chrome ([#29](https://github.com/viktorsmakreckis/galley/issues/29)) ([1977ba2](https://github.com/viktorsmakreckis/galley/commit/1977ba291aa4e9314dd0d2f7e37fc8ee47c6feb5))
* **concealment,editor:** add Tier 1 Markdown classification in ConcealmentPlan and TextKit 2 rendering ([#32](https://github.com/viktorsmakreckis/galley/issues/32)) ([4ea7930](https://github.com/viktorsmakreckis/galley/commit/4ea793051d0d14f0b79f92332b9fd6e253513852))
* **editing:** add smart Enter, list indent, and formatting commands with MarkdownEditAssistant ([#35](https://github.com/viktorsmakreckis/galley/issues/35)) ([7fb9f83](https://github.com/viktorsmakreckis/galley/commit/7fb9f83f18ff1489c3ea33a52bd0a1e12657944e))
* **find:** add in-document Find and Replace ([#37](https://github.com/viktorsmakreckis/galley/issues/37)) ([af592fa](https://github.com/viktorsmakreckis/galley/commit/af592fa125792aa274871fa8478a10c1b685df21))
* **links,editor:** add LinkTargetResolver, Cmd+Click navigation, and clickable task checkboxes ([#34](https://github.com/viktorsmakreckis/galley/issues/34)) ([5ea563f](https://github.com/viktorsmakreckis/galley/commit/5ea563f55bccceb828603a8a9c78b63132f890ee))
* **workspace:** add New File, Save As, and unsaved-changes prompts on close and quit ([#36](https://github.com/viktorsmakreckis/galley/issues/36)) ([6d861e2](https://github.com/viktorsmakreckis/galley/commit/6d861e214683ca07eece013d552f9e5af5a4752f))


### Bug Fixes

* **editing:** leave a blank line when Return ends a list or quote ([#40](https://github.com/viktorsmakreckis/galley/issues/40)) ([c8f85c8](https://github.com/viktorsmakreckis/galley/commit/c8f85c87a6e940f339d6aa9728af507b7d1e1034))
* **editor,oracles:** keep pipe tables inside legacy-scroller width and derive parity gate ([#33](https://github.com/viktorsmakreckis/galley/issues/33)) ([e1e29b8](https://github.com/viktorsmakreckis/galley/commit/e1e29b89d80acde4d5d56cc14d5efbc93c3a43b6))
* **workspace:** never replace another app's version without asking ([#38](https://github.com/viktorsmakreckis/galley/issues/38)) ([6298824](https://github.com/viktorsmakreckis/galley/commit/62988244c840ecf3f4b7250164f15ad886c16110))

## 1.0.0 (2026-12-20)


### Features

* **app:** add macOS AppIcon.icns and icon generator ([#9](https://github.com/viktorsmakreckis/galley/issues/9)) ([3f80532](https://github.com/viktorsmakreckis/galley/commit/3f8053293c4c56e65e59d45c9832d8c788e8021f))
* **banner:** add Variant A ConflictBannerView, ConflictDiffSheet, and GalleyEditorController IO wiring ([#12](https://github.com/viktorsmakreckis/galley/issues/12)) ([b90262b](https://github.com/viktorsmakreckis/galley/commit/b90262b26bdb998f4d6593afac3f70a6ba776c3b))
* **chrome:** add MainWindowController, Technical IDE, and Monospace Writer chrome modes ([#14](https://github.com/viktorsmakreckis/galley/issues/14)) ([2787a7f](https://github.com/viktorsmakreckis/galley/commit/2787a7fc114c7a57112d97d3d0e6305c6d824b6f))
* **clipboard:** add ClipboardFormatter, HTMLRenderer, RTFRenderer, and PlainTextRenderer ([#7](https://github.com/viktorsmakreckis/galley/issues/7)) ([5f1c9a3](https://github.com/viktorsmakreckis/galley/commit/5f1c9a348cd0aff39fee43324a54c2dab641f2de))
* **codec:** add FileCodec, BufferSyncReducer, BufferDiff, and AtomicFileWriter ([#2](https://github.com/viktorsmakreckis/galley/issues/2)) ([b4f4705](https://github.com/viktorsmakreckis/galley/commit/b4f47053af165bd702ee0d45a14b229c55d11220))
* **commands:** add CommandRegistry, KeymapOverrideLoader, and SessionStore ([#3](https://github.com/viktorsmakreckis/galley/issues/3)) ([601b2f9](https://github.com/viktorsmakreckis/galley/commit/601b2f977332e98e6a75f642f755a3d3407929c6))
* **concealment:** add ConcealmentPlan, AtomicSkipRange, and StrippedProseProjection ([#8](https://github.com/viktorsmakreckis/galley/issues/8)) ([4f0f8fb](https://github.com/viktorsmakreckis/galley/commit/4f0f8fb9faf550bc9b3546586159d878dddc3159))
* **editor:** add GalleyTextView, GalleyLayoutFragment, GalleyAtomicNavigator, and AX prose overrides ([#11](https://github.com/viktorsmakreckis/galley/issues/11)) ([15c080d](https://github.com/viktorsmakreckis/galley/commit/15c080d6e693c1778dfe141c8b99bbb3727ef719))
* **filesystem:** add WorktreeFSEventsWatcher and CoordinatedDocumentIO ([#10](https://github.com/viktorsmakreckis/galley/issues/10)) ([4146c03](https://github.com/viktorsmakreckis/galley/commit/4146c03333608754426eb08e010afec3be7eba75))
* **input:** add MainMenuBuilder, OptionCInputRouter, GalleyInputCoordinator, and clipboard actions ([#16](https://github.com/viktorsmakreckis/galley/issues/16)) ([b5dc726](https://github.com/viktorsmakreckis/galley/commit/b5dc726c56e9779ac0b0d4ce9089da1f6dd26be5))
* **package:** set up GalleyCore, CTreeSitter targets, GalleyApp shell, and BenchRunner ([#1](https://github.com/viktorsmakreckis/galley/issues/1)) ([5a80557](https://github.com/viktorsmakreckis/galley/commit/5a80557bf5b9b730f5aa1cc71cd5d24a5dc87131))
* **panels:** add QuickSwitcherPanel, CommandPalettePanel, and responder-chain parity ([#17](https://github.com/viktorsmakreckis/galley/issues/17)) ([fa2edd9](https://github.com/viktorsmakreckis/galley/commit/fa2edd920b54ca74748bd04b6b6a8f5ea88f33b0))
* **release:** add galley CLI launcher and deterministic packaging scripts ([#23](https://github.com/viktorsmakreckis/galley/issues/23)) ([05d5efb](https://github.com/viktorsmakreckis/galley/commit/05d5efbe9c5d9ad153c7fa5dafa6f51f075b260c))
* **search:** add FuzzyIndex, FuzzyRanker, and FrecencyTracker ([#4](https://github.com/viktorsmakreckis/galley/issues/4)) ([e07342f](https://github.com/viktorsmakreckis/galley/commit/e07342ffbb80167fd129c10628e9795a9fa0f44e))
* **syntax:** add UTF8GapBuffer, UTF8UTF16Bridge, DualGrammarEngine, and DocumentSymbolExtractor ([#6](https://github.com/viktorsmakreckis/galley/issues/6)) ([14e1160](https://github.com/viktorsmakreckis/galley/commit/14e116032c2bba52110276bf6030f2419b454d78))
* **workspace:** add WorkspaceCoordinator, WarmWorkspaceCache, teardown hygiene, and session restore ([#15](https://github.com/viktorsmakreckis/galley/issues/15)) ([12f1919](https://github.com/viktorsmakreckis/galley/commit/12f191913f2b3d1fe6b7e2ba1fa09b62ad087a56))
* **worktree:** add GitIgnoreMatcher, WorktreeWalker, and WorktreeSnapshot ([#5](https://github.com/viktorsmakreckis/galley/issues/5)) ([bcb1dbc](https://github.com/viktorsmakreckis/galley/commit/bcb1dbca3038c4801b0da9907989b590e8f60016))


### Bug Fixes

* **chrome:** remount detached recycled views in EditorStageView.mount ([#19](https://github.com/viktorsmakreckis/galley/issues/19)) ([8fbe98f](https://github.com/viktorsmakreckis/galley/commit/8fbe98f6f04f711b3dd429a92fc3f66732773eff))

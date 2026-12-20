# Changelog

## [1.0.0](https://github.com/viktorsmakreckis/galley/compare/v0.1.0...v1.0.0) (2026-12-20)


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


### Miscellaneous Chores

* **release:** configure Release Please and release-please.yml ([#26](https://github.com/viktorsmakreckis/galley/issues/26)) ([43ca44d](https://github.com/viktorsmakreckis/galley/commit/43ca44d5b804af93dfc1590c8932a3df806ede72))

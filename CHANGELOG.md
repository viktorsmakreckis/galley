# Changelog

## [1.2.2](https://github.com/viktorsmakreckis/galley/compare/v1.2.1...v1.2.2) (2026-12-25)


### Bug Fixes

* **copy:** leave the whole comment out of a rich copy, and keep the text behind an open &lt;? ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **editing:** take back a Shift+Down that reached the end of the text with one Shift+Up ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **editor:** keep code fences and frontmatter lines readable in a dark selection ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **editor:** keep the end of a long document in place when Replace opens ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **editor:** keep the page in place when the last heading turns into text ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **editor:** show no empty space above the first line after a fast scroll up ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **editor:** show the text at the end of a document after a long scroll ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **editor:** show what Undo brings back during a jump to a heading ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **editor:** space the lines of a wrapped heading evenly around inline code ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **editor:** stop Cmd+Down at the end of the text, not in the room below it ([e0845c4](https://github.com/viktorsmakreckis/galley/commit/e0845c4181e88afc7e364f5d651f0d751f1a025d))
* **encoding:** keep damaged bytes out of other files with Ctrl+K and Ctrl+Y ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **encoding:** open a file as UTF-8 when it has as many accented letters as damaged bytes ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **files:** ask about a file that grew very large during the question about unsaved edits ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **files:** ask before a file that passes 5 MB while it is read ([#99](https://github.com/viktorsmakreckis/galley/issues/99)) ([4a77988](https://github.com/viktorsmakreckis/galley/commit/4a77988b9cd123ff058da0a25e3f13ec57ba889b))
* **files:** follow a file that is moved twice in a row ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **files:** follow a file that is renamed in its folder on an ExFAT or FAT disk ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **files:** list a file in the sidebar after Save As through a linked folder ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **files:** name the real size of a file that grows very large while it is read ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **files:** no longer blame another app for a very large file saved in another workspace ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **files:** notice when a link on the way to the open file leads elsewhere ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **files:** show changes to the open file while a large folder is still being read ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **files:** show the real path of a link that is opened on its own ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **links:** ask before a link whose text hides another address behind blank or lookalike characters ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **links:** open a link with the text HTTP:404 without a question ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **links:** take the address of a link away when the page under the pointer is replaced ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **lists:** keep a numbered item below an item when Return ends the list above it ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))
* **lists:** keep an empty item an item when Return removes the one below it ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))
* **lists:** keep counting where a list left off when an item moves or goes away ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))
* **lists:** leave code in an item alone when Return is pressed twice ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))
* **lists:** move a wrapped line down with its indentation ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))
* **paste:** keep the text behind the caret from turning into code ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **recovery:** don't show old text as unsaved when Galley ends right after a save ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **recovery:** keep the text of a file that is still being written when its document goes on elsewhere ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **saving:** ask about a link that leads out of the folder only once while Galley runs ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **saving:** don't drop a Cmd+S when the Save As before it fails ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **saving:** remove the temporary file that a crash during a save left in an open folder ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **saving:** save the text of the moment Cmd+S was pressed when the save has to wait ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **saving:** say at once that a file changed while the question about UTF-8 was open ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **saving:** say in plain words when a link takes the place of a file during a save ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **session:** keep a list of open Workspaces that can't be read instead of replacing it ([9fbe995](https://github.com/viktorsmakreckis/galley/commit/9fbe9959caf8ac7e02ae9e3427a6cfd2a963dffe))
* **tables:** delete the backslash together with the | that it belongs to ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **tables:** keep a table whole while you type a row at the end of a document ([7a81ca7](https://github.com/viktorsmakreckis/galley/commit/7a81ca77c1dce0a9e294ee9510f7505bca8f8208))
* **tables:** show tables with a row of dashes or one open column as GitHub does ([69646e8](https://github.com/viktorsmakreckis/galley/commit/69646e8fce381d3a2c6dd1eb0d7604143441eb0f))
* **undo:** give the lines above a long deletion their look back ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **undo:** keep suggestions nobody took out of the text and out of Undo and Redo ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **undo:** select the text again after Undo of a Return that replaced it ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **undo:** take back a Ctrl+Y on its own, without the words typed around it ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))
* **workspace:** go to a Workspace with text before one whose file is missing on Cmd+W ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **workspace:** open the first readable file of a folder that starts with many programs ([d1d3433](https://github.com/viktorsmakreckis/galley/commit/d1d34331a02bb2d3a01be058615752ca3d3c5f88))
* **workspace:** watch a folder again when it is opened after macOS refused to ([829b952](https://github.com/viktorsmakreckis/galley/commit/829b9526194e66e0905e98d6c4cde9dc33083345))
* **writer:** show the beginning of a long code fence line in the margin ([d71ac7e](https://github.com/viktorsmakreckis/galley/commit/d71ac7e92da02b09d797ae0df615f19d01763ece))


### Performance Improvements

* **editor:** select all of a long document without a wait ([c8d570f](https://github.com/viktorsmakreckis/galley/commit/c8d570f46fa6e243dbb0db7ef5c988b1ace902b3))
* **editor:** type at once after scrolling far away from the caret ([c8d570f](https://github.com/viktorsmakreckis/galley/commit/c8d570f46fa6e243dbb0db7ef5c988b1ace902b3))
* **lists:** make Tab and Return faster at the top of a very long numbered list ([beb39cc](https://github.com/viktorsmakreckis/galley/commit/beb39cc2e5cb30db2886252bb01f3cf6693db541))

## [1.2.1](https://github.com/viktorsmakreckis/galley/compare/v1.2.0...v1.2.1) (2026-12-25)


### Features

* **files:** refuse programs and ask before very large files ([#84](https://github.com/viktorsmakreckis/galley/issues/84)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))
* **find:** ask before Replace All changes hidden link addresses ([#81](https://github.com/viktorsmakreckis/galley/issues/81)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))
* **links:** show where a link goes, and ask before it opens another app ([#83](https://github.com/viktorsmakreckis/galley/issues/83)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))
* **save:** keep damaged bytes, read Windows-1252, and offer Convert to UTF-8 ([#85](https://github.com/viktorsmakreckis/galley/issues/85)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))
* **workspace:** read folders in the background and list a linked folder once ([#80](https://github.com/viktorsmakreckis/galley/issues/80)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))


### Bug Fixes

* **find:** count hidden matches again only where the text changed ([#95](https://github.com/viktorsmakreckis/galley/issues/95)) ([00f0d02](https://github.com/viktorsmakreckis/galley/commit/00f0d02330526889e1b0357d4939a7ed362d54aa))
* **tables:** keep every column in place while scrolling and opening rows ([#82](https://github.com/viktorsmakreckis/galley/issues/82)) ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))


### Documentation

* **v1.2:** remove the implementation plan ([1397087](https://github.com/viktorsmakreckis/galley/commit/139708708610c7c87f4068b0cc9ce9aa9b904ef2))

## [1.2.0](https://github.com/viktorsmakreckis/galley/compare/v1.1.1...v1.2.0) (2026-12-25)


### Features

* **editing:** keep a paste or drop in its list item, quote or code block ([#71](https://github.com/viktorsmakreckis/galley/issues/71)) ([2325f9f](https://github.com/viktorsmakreckis/galley/commit/2325f9fe001496fb97bc3c1c93b5aa6941269928))
* **editing:** keep Return and Tab inside items, quotes and code ([#64](https://github.com/viktorsmakreckis/galley/issues/64)) ([1dddc36](https://github.com/viktorsmakreckis/galley/commit/1dddc36246170b25196624fc46499b95bed67ab1))
* **editing:** undo typing in steps and show what Undo changes ([#70](https://github.com/viktorsmakreckis/galley/issues/70)) ([2d89f58](https://github.com/viktorsmakreckis/galley/commit/2d89f581f4b4c0ee04f59dff6072e42c3eaf0399))
* **editor:** keep the line you are reading in place ([#59](https://github.com/viktorsmakreckis/galley/issues/59)) ([79106fb](https://github.com/viktorsmakreckis/galley/commit/79106fbdaaa9906bb6a7df17d75ec0d9f2a771ed))
* **editor:** keep the place when another app saves the file, and let Undo take the reload back ([#67](https://github.com/viktorsmakreckis/galley/issues/67)) ([3318684](https://github.com/viktorsmakreckis/galley/commit/3318684c4228fd302a2f96bad48a123779a7a110))
* **editor:** land every jump at the same height ([#62](https://github.com/viktorsmakreckis/galley/issues/62)) ([08e747b](https://github.com/viktorsmakreckis/galley/commit/08e747b0a9730465fbd0a7895ed65200d98590af))
* **recovery:** bring unsaved text back after a crash and let a stuck save hold up nothing else ([#75](https://github.com/viktorsmakreckis/galley/issues/75)) ([8fe5fb2](https://github.com/viktorsmakreckis/galley/commit/8fe5fb2afe97997270afb73be22717715fbfcc02))
* **save:** keep what belongs to a file, and save files that can't be replaced ([#76](https://github.com/viktorsmakreckis/galley/issues/76)) ([031a9eb](https://github.com/viktorsmakreckis/galley/commit/031a9eb7ec635a62b300e0fc16139daf5987c9c9))
* **session:** come back to the same line and caret after a restart ([#69](https://github.com/viktorsmakreckis/galley/issues/69)) ([b273921](https://github.com/viktorsmakreckis/galley/commit/b273921ac5ee2d2fde1f02c9a0b44afcc8bc36ee))
* **tables:** select and copy the visible words of a finished table row ([#66](https://github.com/viktorsmakreckis/galley/issues/66)) ([b009321](https://github.com/viktorsmakreckis/galley/commit/b0093212a95abc6aaded4e9b5d1c785dfdc925bc))
* **workspace:** follow a renamed file and keep the text of a deleted one ([#74](https://github.com/viktorsmakreckis/galley/issues/74)) ([d569981](https://github.com/viktorsmakreckis/galley/commit/d569981b34b21634d879a3c4cd0199d2f723ba9c))
* **workspace:** keep Workspaces whose folder or file is missing ([#72](https://github.com/viktorsmakreckis/galley/issues/72)) ([9e993d3](https://github.com/viktorsmakreckis/galley/commit/9e993d3ea1571e587e836e05f9b392d5cf8f6d06))


### Bug Fixes

* **editing:** keep every item with its parent after Return ([#77](https://github.com/viktorsmakreckis/galley/issues/77)) ([7967b68](https://github.com/viktorsmakreckis/galley/commit/7967b68586b33a5762538bfda87225855dd08c75))
* **editing:** move whole list items with Tab and Shift+Tab ([#54](https://github.com/viktorsmakreckis/galley/issues/54)) ([db4e044](https://github.com/viktorsmakreckis/galley/commit/db4e044c69c53538d12c9ef7c80b8fa382bfddc4))
* **editor:** keep the page after Replace All and reach the end with one Cmd+Down ([#73](https://github.com/viktorsmakreckis/galley/issues/73)) ([8d657a1](https://github.com/viktorsmakreckis/galley/commit/8d657a1e3f9e9c1013c468c748eff43e69dcd17a))
* **editor:** let the selection show through code, frontmatter and raw table rows ([#65](https://github.com/viktorsmakreckis/galley/issues/65)) ([9caf124](https://github.com/viktorsmakreckis/galley/commit/9caf124f369a721dd1db2d166b90524f5b3574e9))
* **editor:** put text in the middle of its line and keep table rows at one height ([#63](https://github.com/viktorsmakreckis/galley/issues/63)) ([beeceb2](https://github.com/viktorsmakreckis/galley/commit/beeceb255497e3853ffd706701eaf789dddf6681))
* **files:** save only the edited lines of a file with mixed line endings ([#68](https://github.com/viktorsmakreckis/galley/issues/68)) ([a7e33d5](https://github.com/viktorsmakreckis/galley/commit/a7e33d52a1b93499c127e29b767a2dd4c9ec6e0f))
* **lists:** go on with 1. when an item above is indented a little ([#91](https://github.com/viktorsmakreckis/galley/issues/91)) ([13d5539](https://github.com/viktorsmakreckis/galley/commit/13d55392f1eed22bddac06eba178b824c5cfdf4e))
* **save:** keep a waiting save out of the file that Save As left ([#92](https://github.com/viktorsmakreckis/galley/issues/92)) ([0c1242b](https://github.com/viktorsmakreckis/galley/commit/0c1242be2f64560b511b200270f56c9a04036118))
* **save:** let no version of the old file into the new one during Save As ([#88](https://github.com/viktorsmakreckis/galley/issues/88)) ([eaf6393](https://github.com/viktorsmakreckis/galley/commit/eaf6393b06231de6c3840751629792b1dedae936))
* **saving:** save through symbolic links and ask before leaving the folder ([#57](https://github.com/viktorsmakreckis/galley/issues/57)) ([db4e044](https://github.com/viktorsmakreckis/galley/commit/db4e044c69c53538d12c9ef7c80b8fa382bfddc4))
* **tables:** keep tables whole around empty cells and copy them as GitHub shows them ([#55](https://github.com/viktorsmakreckis/galley/issues/55)) ([db4e044](https://github.com/viktorsmakreckis/galley/commit/db4e044c69c53538d12c9ef7c80b8fa382bfddc4))
* **tables:** keep the selection when the menu opens from the keyboard ([#89](https://github.com/viktorsmakreckis/galley/issues/89)) ([c966983](https://github.com/viktorsmakreckis/galley/commit/c966983162fb68467c0a5c5442e9e026b8d2068c))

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

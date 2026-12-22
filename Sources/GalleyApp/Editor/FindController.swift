import AppKit
import GalleyCore

public enum FindDirection: Sendable {
    case forward
    case backward
}

/// Finds and replaces text in one editor, driven by its find bar.
///
/// The current match is always the one selected in the editor, so moving the caret, undo and reloads
/// need no bookkeeping here.
@MainActor
public final class FindController: FindBarViewDelegate {
    private enum Results {
        /// The text or the query changed since the last search.
        case outdated
        case searching
        case found([DocumentSearchMatch])
        case failed(DocumentSearchFailure)
    }

    private enum FollowUp {
        case none
        /// Shows the match nearest to where typing the query began.
        case preview
        case step(FindDirection)
        case select(atOrAfter: Int)
        case replace
        case replaceAll
        case report(replaced: Int)
    }

    private static let refreshDelay: Duration = .milliseconds(100)
    private static let searchingNoticeDelay: Duration = .milliseconds(200)

    private unowned let editor: GalleyEditorController
    private let scrollView: GalleyEditorScrollView
    private var results = Results.outdated
    private var followUp = FollowUp.none
    private var searchTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// Where the user was before typing a query moved the selection. Esc goes back there.
    private var previewOrigin: (selection: NSRange, position: GalleyEditorController.ReadingPosition?)?
    private var isMovingSelection = false

    public private(set) lazy var bar: FindBarView = {
        let bar = FindBarView()
        bar.delegate = self
        scrollView.installFindBar(bar)
        return bar
    }()

    init(editor: GalleyEditorController, scrollView: GalleyEditorScrollView) {
        self.editor = editor
        self.scrollView = scrollView
    }

    public var isOpen: Bool {
        scrollView.showsDocumentFindBar
    }

    /// Whether the count and highlights show the last search of the current text and query.
    var isUpToDate: Bool {
        switch results {
        case .outdated, .searching: false
        case .found, .failed: true
        }
    }

    private var textView: GalleyTextView {
        editor.textView
    }

    private var matches: [DocumentSearchMatch] {
        if case .found(let matches) = results {
            return matches
        }
        return []
    }

    private var currentIndex: Int? {
        let selection = textView.selectedRange()
        let matches = matches
        let index = matches.firstIndex(ordered: {
            ($0.range.lowerBound.rawValue, $0.range.length) >= (selection.location, selection.length)
        })
        return index < matches.count && matches[index].range.nsRange == selection ? index : nil
    }

    // MARK: Commands

    public func open(showingReplace: Bool = false) {
        let wasOpen = isOpen
        if !wasOpen || textView.window?.firstResponder === textView,
           currentIndex == nil,
           let selected = selectedLine
        {
            let isPattern = bar.options.contains(.regularExpression)
            bar.query = isPattern ? NSRegularExpression.escapedPattern(for: selected) : selected
        }
        editor.keepingTextInPlace {
            bar.showsReplaceRow = showingReplace || (wasOpen && bar.showsReplaceRow)
            bar.isHidden = false
            bar.focusQuery()
        }
        search(then: .none)
    }

    public func close() {
        guard isOpen else {
            return
        }
        returnToPreviewOrigin()
        invalidateResults()
        editor.keepingTextInPlace {
            // Focus goes first, because hiding a view that has it hands it to the window.
            textView.window?.makeFirstResponder(textView)
            bar.isHidden = true
        }
        highlight([])
    }

    /// Forgets everything, for an editor that starts over in another workspace.
    func reset() {
        guard scrollView.documentFindBar != nil else {
            return
        }
        previewOrigin = nil
        close()
        invalidateResults()
        bar.clear()
    }

    /// Without a query there is nothing to step to, so this opens the bar.
    public func step(_ direction: FindDirection) {
        guard !bar.query.isEmpty else {
            open()
            return
        }
        run(.step(direction))
    }

    // MARK: Changes in the editor

    func textDidChange(in edited: NSRange, delta: Int) {
        invalidateResults()
        guard isOpen else {
            return
        }
        if textView.showsSelectionAsMatch {
            textView.showsSelectionAsMatch = false
            textView.redrawVisibleText()
        }
        editor.layoutManagerDelegate.matchHighlights.textDidChange(
            in: edited.location..<NSMaxRange(edited),
            delta: delta,
            visible: visibleText
        )
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled, let self else {
                return
            }
            // The search cancels a waiting refresh. It must not find this one, or it would stop itself.
            refreshTask = nil
            search(then: .none)
        }
    }

    func documentWasReplaced() {
        invalidateResults()
        previewOrigin = nil
        if isOpen {
            search(then: .none)
        }
    }

    func selectionDidChange() {
        guard isOpen else {
            return
        }
        if !isMovingSelection {
            previewOrigin = nil
        }
        if case .found = results {
            showResults()
        }
    }

    private func invalidateResults() {
        searchTask?.cancel()
        refreshTask?.cancel()
        results = .outdated
    }

    // MARK: Searching

    /// Runs `action` on up to date matches. While a pattern is still being searched, only the last action waits.
    private func run(_ action: FollowUp) {
        switch results {
        case .outdated:
            search(then: action)
        case .searching:
            followUp = action
        case .found, .failed:
            perform(action)
        }
    }

    private func search(then action: FollowUp) {
        searchTask?.cancel()
        refreshTask?.cancel()
        followUp = action
        let query = bar.query
        let options = bar.options
        let buffer = editor.documentState.engine.buffer
        guard options.contains(.regularExpression), !query.isEmpty else {
            finishSearch(DocumentSearchEngine.search(query, options: options, in: buffer))
            return
        }
        results = .searching
        searchTask = Task { [weak self] in
            let notice = Task { [weak self] in
                try? await Task.sleep(for: Self.searchingNoticeDelay)
                if !Task.isCancelled {
                    self?.highlight([])
                    self?.showResults()
                }
            }
            let result = await Self.searchInBackground(query, options: options, in: buffer)
            notice.cancel()
            guard !Task.isCancelled, let self else {
                return
            }
            searchTask = nil
            finishSearch(result)
        }
    }

    private nonisolated static func searchInBackground(
        _ query: String,
        options: DocumentSearchOptions,
        in buffer: UTF8GapBuffer
    ) async -> DocumentSearchResult {
        DocumentSearchEngine.search(query, options: options, in: buffer)
    }

    private func finishSearch(_ result: DocumentSearchResult) {
        switch result {
        case .success(let matches):
            results = .found(matches)
        case .failure(let failure):
            results = .failed(failure)
        }
        let action = followUp
        followUp = .none
        if isOpen {
            highlight(matches.map(\.range))
        }
        showResults()
        perform(action)
    }

    private func perform(_ action: FollowUp) {
        switch action {
        case .none:
            break
        case .preview:
            preview()
        case .step(let direction):
            stepNow(direction)
        case .select(let location):
            select(matches.isEmpty ? nil : wrappedIndex(atOrAfter: location))
        case .replace:
            replaceNow()
        case .replaceAll:
            replaceAllNow()
        case .report(let count):
            bar.status = .replaced(count)
        }
    }

    private func wrappedIndex(atOrAfter location: Int) -> Int {
        let index = matches.firstIndex(ordered: { $0.range.lowerBound.rawValue >= location })
        return index == matches.count ? 0 : index
    }

    // MARK: Moving between matches

    private func preview() {
        guard !textView.hasMarkedText() else {
            return
        }
        let origin = previewOrigin ?? (textView.selectedRange(), editor.readingPosition)
        if matches.isEmpty {
            returnToPreviewOrigin()
        } else {
            select(wrappedIndex(atOrAfter: origin.selection.location))
        }
        previewOrigin = origin
    }

    private func returnToPreviewOrigin() {
        guard let origin = previewOrigin else {
            return
        }
        previewOrigin = nil
        moveSelection(to: origin.selection)
        editor.restore(origin.position)
    }

    private func stepNow(_ direction: FindDirection) {
        guard !textView.hasMarkedText(), !matches.isEmpty else {
            return
        }
        previewOrigin = nil
        let selection = textView.selectedRange()
        let count = matches.count
        switch (direction, currentIndex) {
        case (.forward, let current?):
            select((current + 1) % count)
        case (.forward, nil):
            select(wrappedIndex(atOrAfter: NSMaxRange(selection)))
        case (.backward, let current?):
            select((current + count - 1) % count)
        case (.backward, nil):
            let next = matches.firstIndex(ordered: { $0.range.upperBound.rawValue > selection.location })
            select((next + count - 1) % count)
        }
    }

    private func select(_ index: Int?) {
        guard let index else {
            return
        }
        let range = matches[index].range.nsRange
        moveSelection(to: range)
        editor.reveal(range)
    }

    /// The editor shows raw Markdown around the selection, so this also reveals a match in hidden text.
    private func moveSelection(to range: NSRange) {
        isMovingSelection = true
        textView.clearSelectionAnchor()
        editor.setSelection(range)
        isMovingSelection = false
    }

    // MARK: Replacing

    private func replaceNow() {
        guard !textView.hasMarkedText() else {
            return
        }
        guard let index = currentIndex else {
            stepNow(.forward)
            return
        }
        let match = matches[index]
        guard let edit = edit(replacing: [match]) else {
            return
        }
        let end = edit.range.lowerBound.rawValue + edit.replacement.utf16.count
        apply(edit, actionName: "Replace", selection: NSRange(location: end, length: 0))
        // An empty match, such as the end of a line, is still there behind the inserted text.
        search(then: .select(atOrAfter: match.range.isEmpty ? end + 1 : end))
    }

    private func replaceAllNow() {
        let matches = matches
        guard !textView.hasMarkedText(), let edit = edit(replacing: matches) else {
            return
        }
        let selection = textView.selectedRange()
        let start = offsetAfterReplacingAll(selection.location)
        let end = offsetAfterReplacingAll(NSMaxRange(selection))
        apply(edit, actionName: "Replace All", selection: NSRange(location: start, length: max(0, end - start)))
        search(then: .report(replaced: matches.count))
    }

    private func edit(replacing matches: [DocumentSearchMatch]) -> DocumentSearchEdit? {
        DocumentSearchEngine.edit(
            replacing: matches,
            with: bar.replacement,
            options: bar.options,
            in: editor.documentState.engine.buffer
        )
    }

    private func offsetAfterReplacingAll(_ offset: Int) -> Int {
        let before = matches.prefix(matches.firstIndex(ordered: { $0.range.lowerBound.rawValue >= offset }))
        guard let edit = edit(replacing: Array(before)) else {
            return offset
        }
        let growth = edit.replacement.utf16.count - edit.range.length
        return max(offset, edit.range.upperBound.rawValue) + growth
    }

    private func apply(_ edit: DocumentSearchEdit, actionName: String, selection: NSRange) {
        previewOrigin = nil
        isMovingSelection = true
        editor.applySearchEdit(edit, actionName: actionName, selection: selection)
        isMovingSelection = false
        // Cmd+Z in the find bar should now undo the replacement, not the typing before it.
        bar.forgetTypingUndo()
    }

    // MARK: Showing the results

    private func showResults() {
        let current = currentIndex
        switch results {
        case .outdated:
            break
        case .searching:
            bar.status = .searching
        case .found(let matches):
            bar.status = bar.query.isEmpty ? .empty : .matches(current: current.map { $0 + 1 }, total: matches.count)
        case .failed(let failure):
            bar.status = .failed(failure)
        }

        let layoutDelegate = editor.layoutManagerDelegate
        if isOpen, layoutDelegate.matchHighlights.currentIndex != current {
            layoutDelegate.matchHighlights.currentIndex = current
            textView.redrawVisibleText()
        }
        textView.showsSelectionAsMatch = isOpen && current != nil
    }

    private func highlight(_ ranges: [UTF16Range]) {
        textView.showsSelectionAsMatch = false
        let layoutDelegate = editor.layoutManagerDelegate
        let old = layoutDelegate.matchHighlights
        let new = MatchHighlights(ranges: ranges, currentIndex: nil)
        layoutDelegate.matchHighlights = new
        if old.currentIndex != nil
            || old.ranges[old.indices(touching: visibleText)] != new.ranges[new.indices(touching: visibleText)]
        {
            textView.galleyTextLayoutManager.textViewportLayoutController.layoutViewport()
            textView.redrawVisibleText()
        }
    }

    private var visibleText: Range<Int> {
        let visible = editor.documentState.currentPlan.viewportUTF16Range
        return visible.lowerBound.rawValue..<visible.upperBound.rawValue
    }

    // MARK: FindBarViewDelegate

    func findBarQueryDidChange(_ bar: FindBarView) {
        search(then: .preview)
    }

    func findBar(_ bar: FindBarView, step direction: FindDirection) {
        step(direction)
    }

    func findBarReplace(_ bar: FindBarView) {
        run(.replace)
    }

    func findBarReplaceAll(_ bar: FindBarView) {
        run(.replaceAll)
    }

    func findBarToggleReplaceRow(_ bar: FindBarView) {
        editor.keepingTextInPlace {
            bar.showsReplaceRow.toggle()
        }
    }

    func findBarClose(_ bar: FindBarView) {
        close()
    }

    func documentUndoManager(for bar: FindBarView) -> UndoManager? {
        editor.undoManager(for: textView)
    }

    private var selectedLine: String? {
        let selection = textView.selectedRange()
        guard selection.length > 0 else {
            return nil
        }
        let text = (textView.galleyTextStorage.string as NSString).substring(with: selection)
        return text.contains(where: \.isNewline) ? nil : text
    }
}

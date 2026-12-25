import AppKit
import GalleyCore

public enum FindDirection: Sendable {
    case forward
    case backward
}

@MainActor
public final class FindController: FindBarViewDelegate {
    private enum Results {
        case outdated
        case searching
        case found([DocumentSearchMatch])
        case failed(DocumentSearchFailure)
    }

    private enum FollowUp {
        case none
        case preview
        case step(FindDirection)
        case select(atOrAfter: Int)
        case replace
        case replaceInText
        case replaceAll
        case report(replaced: Int)
    }

    private static let refreshDelay: TimeInterval = 0.1
    private static let searchingNoticeDelay: TimeInterval = 0.2

    private unowned let editor: GalleyEditorController
    private let scrollView: GalleyEditorScrollView
    private var results = Results.outdated
    private var searchedRevision: UInt64 = 0
    /// Belongs to the text as it is now. An edit drops it, another query does not.
    private(set) var classifier: HiddenMatchClassifier?
    /// Knows the paragraphs that the edits since then left alone. Without it, every pause while typing would parse all
    /// links of the document again.
    private var earlierClassifier: HiddenMatchClassifier?
    private var classifierTask: Task<Void, Never>?
    private var hiddenCount = 0
    private var followUp = FollowUp.none
    private var searchTask: Task<Void, Never>?
    /// Searches again after an edit, or says that a search is taking long.
    private var timer: Timer?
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

    var isUpToDate: Bool {
        switch results {
        case .outdated, .searching: false
        case .found(let matches): matches.isEmpty || classifier != nil
        case .failed: true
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
        let index = matches.partitioningIndex(where: {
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
        var position = editor.placeToKeep
        let goesBack = previewOrigin != nil
        if let origin = previewOrigin {
            previewOrigin = nil
            moveSelection(to: origin.selection)
            position = origin.position
        }
        invalidateResults()
        // Restored once, without the bar. A scroll view with the bar rounds its position to whole pixels.
        editor.keepingText(at: position) {
            // Focus goes first, because hiding a view that has it hands it to the window.
            textView.window?.makeFirstResponder(textView)
            bar.isHidden = true
        }
        earlierClassifier = nil
        if goesBack {
            editor.markSectionOfPageUnlessCaretIsOnIt()
        }
        highlight([])
    }

    func reset() {
        guard scrollView.documentFindBar != nil else {
            return
        }
        previewOrigin = nil
        close()
        invalidateResults()
        bar.clear()
    }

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
        after(Self.refreshDelay) { find in
            find.search(then: .none)
        }
    }

    /// The text goes away while `documentState` stays, so nothing may be found or replaced until
    /// `documentWasReplaced` says that it is back.
    func documentWillUnload() {
        invalidateResults()
        earlierClassifier = nil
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
        cancelSearch()
        results = .outdated
        classifierTask?.cancel()
        classifierTask = nil
        earlierClassifier = isOpen ? classifier ?? earlierClassifier : nil
        classifier = nil
        scrollView.documentFindBar?.question = nil
    }

    private func cancelSearch() {
        searchTask?.cancel()
        timer?.invalidate()
    }

    private func after(_ delay: TimeInterval, _ action: @escaping @MainActor (FindController) -> Void) {
        timer = .scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self {
                    action(self)
                }
            }
        }
    }

    // MARK: Searching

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
        cancelSearch()
        bar.question = nil
        followUp = action
        searchedRevision = editor.editRevision
        let query = bar.query
        let options = bar.options
        let buffer = editor.documentState.engine.buffer
        guard options.contains(.regularExpression), !query.isEmpty else {
            finishSearch(DocumentSearchEngine.search(query, options: options, in: buffer))
            return
        }
        results = .searching
        after(Self.searchingNoticeDelay) { find in
            find.highlight([])
            find.showResults()
        }
        searchTask = Task { [weak self] in
            let result = await Self.searchInBackground(query, options: options, in: buffer)
            if !Task.isCancelled {
                self?.finishSearch(result)
            }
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
        timer?.invalidate()
        switch result {
        case .success(let matches):
            results = .found(matches)
        case .failure(let failure):
            results = .failed(failure)
        }
        let action = followUp
        followUp = .none
        classify()
        if isOpen {
            highlight(matches.map(\.range))
        }
        showResults()
        perform(action)
    }

    /// Counts the hidden matches. The first search of a text looks for the addresses in the background, and the
    /// count appears when they are known.
    private func classify() {
        let matches = matches
        hiddenCount = classifier?.hiddenCount(in: matches) ?? 0
        guard isOpen, classifier == nil, classifierTask == nil, !matches.isEmpty else {
            return
        }
        let source = HiddenMatchClassifier.Source(editor.documentState.engine)
        classifierTask = Task { [weak self, earlierClassifier] in
            let classifier = await Self.classifierInBackground(source, reusing: earlierClassifier)
            if let classifier, !Task.isCancelled {
                self?.finishClassifying(classifier)
            }
        }
    }

    private nonisolated static func classifierInBackground(
        _ source: HiddenMatchClassifier.Source,
        reusing earlier: HiddenMatchClassifier?
    ) async -> HiddenMatchClassifier? {
        HiddenMatchClassifier(source, reusing: earlier)
    }

    private func finishClassifying(_ classifier: HiddenMatchClassifier) {
        self.classifier = classifier
        guard case .found(let matches) = results else {
            return
        }
        hiddenCount = classifier.hiddenCount(in: matches)
        if case .matches = bar.status {
            showResults()
        }
        let action = followUp
        followUp = .none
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
        case .replaceInText:
            if let classifier {
                replace(classifier.matchesInText(matches))
            }
        case .replaceAll:
            replaceAllNow()
        case .report(let count):
            bar.status = .replaced(count, remaining: matches.count)
        }
    }

    private func wrappedIndex(atOrAfter location: Int) -> Int {
        let index = matches.partitioningIndex(where: { $0.range.lowerBound.rawValue >= location })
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
        editor.markSectionOfPageUnlessCaretIsOnIt()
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
            let next = matches.partitioningIndex(where: { $0.range.upperBound.rawValue > selection.location })
            select((next + count - 1) % count)
        }
    }

    private func select(_ index: Int?) {
        guard let index else {
            return
        }
        let range = matches[index].range.nsRange
        moveSelection(to: range, openingTableRow: true)
        editor.jump(to: range, placing: .center)
    }

    private func moveSelection(to range: NSRange, openingTableRow: Bool = false) {
        isMovingSelection = true
        textView.clearSelectionAnchor()
        editor.setSelection(range, openingTableRow: openingTableRow)
        isMovingSelection = false
    }

    // MARK: Replacing

    private var isComposing: Bool {
        textView.hasMarkedText() || bar.hasMarkedText
    }

    private func replaceNow() {
        guard !isComposing else {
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
        guard apply(edit, actionName: "Replace", selection: NSRange(location: end, length: 0)) else {
            return
        }
        search(then: .select(atOrAfter: match.range.isEmpty ? end + 1 : end))
    }

    /// Asks first when only some of the matches are hidden.
    private func replaceAllNow() {
        guard !isComposing, !matches.isEmpty else {
            return
        }
        guard classifier != nil else {
            followUp = .replaceAll
            return
        }
        let inText = matches.count - hiddenCount
        if bar.question == nil, hiddenCount > 0, inText > 0 {
            bar.question = ReplaceAllQuestion(inText: inText, all: matches.count)
        } else {
            replace(matches)
        }
    }

    private func replace(_ matches: [DocumentSearchMatch]) {
        guard !isComposing, let edit = edit(replacing: matches) else {
            return
        }
        let selection = textView.selectedRange()
        let end = offset(NSMaxRange(selection), afterReplacing: matches)
        let selectsMatch = matches.contains { $0.range.nsRange == selection }
        let start = selectsMatch ? end : offset(selection.location, afterReplacing: matches)
        let newSelection = NSRange(location: start, length: max(0, end - start))
        // The reader may have scrolled away from the caret.
        let firstLine = editor.placeToKeep.map {
            GalleyEditorController.ReadingPosition(character: offset($0.character, afterReplacing: matches), y: $0.y)
        }
        var isReplaced = false
        editor.keepingText(at: firstLine) {
            isReplaced = apply(edit, actionName: "Replace All", selection: newSelection)
        }
        if isReplaced {
            search(then: .report(replaced: matches.count))
        }
    }

    private func edit(replacing matches: [DocumentSearchMatch]) -> DocumentSearchEdit? {
        let documentState = editor.documentState
        return DocumentSearchEngine.edit(
            replacing: matches,
            with: documentState.metadata.hasDamagedBytes ? DamagedByte.replaced(in: bar.replacement) : bar.replacement,
            options: bar.options,
            in: documentState.engine.buffer
        )
    }

    private func offset(_ offset: Int, afterReplacing matches: [DocumentSearchMatch]) -> Int {
        let before = matches.prefix(matches.partitioningIndex(where: { $0.range.lowerBound.rawValue >= offset }))
        guard let edit = edit(replacing: Array(before)) else {
            return offset
        }
        let growth = edit.replacement.utf16.count - edit.range.length
        return max(offset, edit.range.upperBound.rawValue) + growth
    }

    private func apply(_ edit: DocumentSearchEdit, actionName: String, selection: NSRange) -> Bool {
        isMovingSelection = true
        defer { isMovingSelection = false }
        guard editor.applySearchEdit(
            edit, computedFor: searchedRevision, actionName: actionName, selection: selection
        ) else {
            return false
        }
        previewOrigin = nil
        bar.forgetTypingUndo()
        return true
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
            bar.status = bar.query.isEmpty ? .empty : .matches(
                current: current.map { $0 + 1 }, total: matches.count, hidden: hiddenCount
            )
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
        if !isComposing {
            run(bar.question == nil ? .replace : .replaceInText)
        }
    }

    func findBarReplaceAll(_ bar: FindBarView) {
        if !isComposing {
            run(.replaceAll)
        }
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
        guard !text.contains(where: \.isNewline) else {
            return nil
        }
        return editor.documentState.metadata.hasDamagedBytes ? DamagedByte.replaced(in: text) : text
    }
}

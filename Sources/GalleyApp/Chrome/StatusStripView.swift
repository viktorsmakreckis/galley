import AppKit

@MainActor
public final class StatusStripView: NSView {
    public static let preferredHeight: CGFloat = 25

    public private(set) var model: StatusStripModel

    private let topDividerView: NSView
    private let statusDotView: NSView
    private let leftSummaryLabel: NSTextField
    private let rightSummaryLabel: NSTextField

    public init(
        frame: NSRect = .zero,
        model: StatusStripModel = StatusStripModel(
            encodingDisplay: "UTF-8",
            lineEndingDisplay: "LF",
            syntaxModeDisplay: "Markdown",
            cursor: CursorCoordinates(line: 1, column: 1),
            wordCount: 0,
            isDirty: false,
            hasConflict: false,
            workspaceName: nil,
            gitBranch: nil,
            fileName: "Untitled"
        )
    ) {
        self.model = model

        let divider = NSView(frame: .zero)
        divider.wantsLayer = true

        let dot = NSView(frame: .zero)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.setAccessibilityIdentifier("galley.chrome.statusDirtyDot")

        let leftLabel = NSTextField(labelWithString: "")
        leftLabel.lineBreakMode = .byTruncatingTail
        leftLabel.maximumNumberOfLines = 1
        leftLabel.setAccessibilityIdentifier("galley.chrome.statusLeft")

        let rightLabel = NSTextField(labelWithString: "")
        rightLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        rightLabel.textColor = ChromePalette.statusText
        rightLabel.alignment = .right
        rightLabel.lineBreakMode = .byTruncatingHead
        rightLabel.maximumNumberOfLines = 1
        rightLabel.setAccessibilityIdentifier("galley.chrome.statusRight")

        self.topDividerView = divider
        self.statusDotView = dot
        self.leftSummaryLabel = leftLabel
        self.rightSummaryLabel = rightLabel

        super.init(frame: frame)

        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.chrome.statusStrip")

        addSubview(divider)
        addSubview(dot)
        addSubview(leftLabel)
        addSubview(rightLabel)

        applyUnconditionally(model: model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public var leftDisplayText: String {
        leftSummaryLabel.stringValue
    }

    public var rightDisplayText: String {
        rightSummaryLabel.stringValue
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    /// Off while the open file is missing. There is no encoding, caret or word count to tell then.
    var showsFileDetails: Bool {
        get { !rightSummaryLabel.isHidden }
        set { rightSummaryLabel.isHidden = !newValue }
    }

    public func apply(model: StatusStripModel) {
        guard self.model != model else {
            return
        }
        applyUnconditionally(model: model)
    }

    private func applyUnconditionally(model: StatusStripModel) {
        self.model = model
        leftSummaryLabel.attributedStringValue = Self.makeLeftAttributedString(model: model)
        rightSummaryLabel.stringValue = model.formattedRightSummary
        applyAppearanceColors()
        needsLayout = true
    }

    private func applyAppearanceColors() {
        let appearance = effectiveAppearance
        layer?.backgroundColor = ChromePalette.statusStripBackground.resolvedCGColor(for: appearance)
        topDividerView.layer?.backgroundColor = ChromePalette.divider.resolvedCGColor(for: appearance)
        let dotColor = (model.isDirty || model.hasConflict)
            ? ChromePalette.dirtyAmber
            : ChromePalette.accentBlue
        statusDotView.layer?.backgroundColor = dotColor.resolvedCGColor(for: appearance)
        leftSummaryLabel.needsDisplay = true
        rightSummaryLabel.needsDisplay = true
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        topDividerView.frame = NSRect(x: 0, y: 0, width: width, height: 1)

        let contentHeight = max(0, height - 1)
        let dotSize: CGFloat = 6
        statusDotView.frame = NSRect(
            x: 14,
            y: 1 + floor((contentHeight - dotSize) * 0.5),
            width: dotSize,
            height: dotSize
        )

        rightSummaryLabel.sizeToFit()
        let rightHeight = ceil(rightSummaryLabel.frame.height)
        let rightDesiredWidth = ceil(rightSummaryLabel.frame.width)
        let rightMaxWidth = max(100, width * 0.68)
        let rightWidth = min(rightDesiredWidth, rightMaxWidth)
        let rightX = max(statusDotView.frame.maxX + 16, width - 14 - rightWidth)
        rightSummaryLabel.frame = NSRect(
            x: rightX,
            y: 1 + floor((contentHeight - rightHeight) * 0.5),
            width: rightWidth,
            height: rightHeight
        )

        leftSummaryLabel.sizeToFit()
        let leftX = statusDotView.frame.maxX + 8
        let leftHeight = ceil(leftSummaryLabel.frame.height)
        let leftWidth = max(0, rightX - leftX - 14)
        leftSummaryLabel.frame = NSRect(
            x: leftX,
            y: 1 + floor((contentHeight - leftHeight) * 0.5),
            width: leftWidth,
            height: leftHeight
        )
    }

    private static func makeLeftAttributedString(model: StatusStripModel) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: ChromePalette.secondaryText
        ]
        let separatorAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: ChromePalette.dimText
        ]
        let dirtyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: ChromePalette.dirtyAmber
        ]

        var hasPrefix = false
        let dirtyText = model.formattedDirtyIndicator
        if !dirtyText.isEmpty {
            result.append(NSAttributedString(string: dirtyText, attributes: dirtyAttrs))
            hasPrefix = true
        }
        if let branch = model.gitBranch, !branch.isEmpty {
            if hasPrefix {
                result.append(NSAttributedString(string: " · ", attributes: separatorAttrs))
            }
            result.append(NSAttributedString(string: branch, attributes: normalAttrs))
            hasPrefix = true
        }
        let targetName = (model.workspaceName?.isEmpty == false) ? model.workspaceName! : model.fileName
        if hasPrefix {
            result.append(NSAttributedString(string: " · ", attributes: separatorAttrs))
        }
        result.append(NSAttributedString(string: targetName, attributes: normalAttrs))
        return result
    }
}

import AppKit
import GalleyCore

public struct GalleyFontTraits: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let bold = GalleyFontTraits(rawValue: 1 << 0)
    public static let italic = GalleyFontTraits(rawValue: 1 << 1)
}

/// The line that a font stands in. Both are whole points, so that lines and cards end on whole pixels.
struct LineBox: Equatable {
    let height: CGFloat
    /// From the top of the line to the top of its capitals, and the same from the baseline to the end of the line.
    let room: CGFloat

    /// `multiple` counts from the height that the font asks for.
    init(font: NSFont, multiple: CGFloat) {
        let capitals = font.capHeight.rounded()
        let natural = ceil(font.ascender) + ceil(-font.descender) + font.leading
        room = ((natural * multiple - capitals) / 2).rounded()
        height = capitals + 2 * room
    }
}

extension NSAttributedString.Key {
    /// The `LineBox.room` of a paragraph. TextKit ignores it. `GalleyLayoutFragment.textRise` reads it.
    static let lineRoom = NSAttributedString.Key("galley.lineRoom")
}

public struct GalleyEditorTheme: @unchecked Sendable, Equatable {
    public static let technicalIDE = GalleyEditorTheme(chromeMode: .technicalIDE)
    public static let monospaceWriter = GalleyEditorTheme(chromeMode: .monospaceWriter)

    public static func theme(for chromeMode: EditorChromeMode) -> GalleyEditorTheme {
        switch chromeMode {
        case .technicalIDE:
            return .technicalIDE
        case .monospaceWriter:
            return .monospaceWriter
        }
    }

    public let chromeMode: EditorChromeMode

    public let leftGutterWidth: CGFloat
    public let gutterMarkerGap: CGFloat
    public let blockquoteIndent: CGFloat
    public let blockquoteBarWidth: CGFloat
    public let fencedCodeHorizontalInset: CGFloat
    public let fencedCodeVerticalPadding: CGFloat
    public let fencedCodeCornerRadius: CGFloat
    public let listIndentStep: CGFloat
    public let listBulletRadius: CGFloat
    public let taskCheckboxSize: CGFloat
    public let taskCheckboxCornerRadius: CGFloat
    public let thematicBreakThickness: CGFloat
    public let tableHorizontalInset: CGFloat
    public let tableCellHorizontalPadding: CGFloat
    public let tableCellVerticalPadding: CGFloat
    public let tableHeaderVerticalPadding: CGFloat
    public let tableOuterVerticalMargin: CGFloat
    public let tableCornerRadius: CGFloat
    public let frontmatterHorizontalInset: CGFloat
    public let frontmatterVerticalPadding: CGFloat
    public let frontmatterCornerRadius: CGFloat
    public let concealedFontSize: CGFloat
    public let topBottomInset: CGFloat

    public let canvasColor: NSColor
    public let proseColor: NSColor
    public let headingColor: NSColor
    public let strongColor: NSColor
    public let secondaryTextColor: NSColor
    public let blockquoteTextColor: NSColor
    public let blockquoteBarColor: NSColor
    public let inlineCodeColor: NSColor
    public let inlineCodeBackgroundColor: NSColor
    public let linkColor: NSColor
    public let gutterMarkerColor: NSColor
    public let gutterMarkerActiveColor: NSColor
    public let activeSpanBackgroundColor: NSColor
    public let revealedDelimiterColor: NSColor
    public let fencedCodeBackgroundColor: NSColor
    public let fencedCodeBorderColor: NSColor
    public let fencedCodeTextColor: NSColor
    public let fencedCodeDelimiterColor: NSColor
    public let fencedCodeLanguageBadgeColor: NSColor
    public let listBulletColor: NSColor
    public let listMarkerColor: NSColor
    public let checkboxBorderColor: NSColor
    public let checkboxUncheckedFillColor: NSColor
    public let checkboxCheckedFillColor: NSColor
    public let checkboxCheckmarkColor: NSColor
    public let completedTaskTextColor: NSColor
    public let thematicBreakColor: NSColor
    public let tableBackgroundColor: NSColor
    public let tableAltRowBackgroundColor: NSColor
    public let tableHeaderBackgroundColor: NSColor
    public let tableBorderColor: NSColor
    public let tableHeaderBorderColor: NSColor
    public let tableGridLineColor: NSColor
    public let tableActiveRowBackgroundColor: NSColor
    let tableActiveRowCodeBackgroundColor: NSColor
    let tableCodeBackgroundColor: NSColor
    let tableAltRowCodeBackgroundColor: NSColor
    let tableHeaderCodeBackgroundColor: NSColor
    public let tableDelimiterColor: NSColor
    public let frontmatterBackgroundColor: NSColor
    public let frontmatterBorderColor: NSColor
    public let frontmatterFenceColor: NSColor
    public let frontmatterKeyColor: NSColor
    public let frontmatterTextColor: NSColor
    public let selectionBackgroundColor: NSColor
    public let insertionPointColor: NSColor

    public let bodyFont: NSFont
    public let bodyBoldFont: NSFont
    public let bodyItalicFont: NSFont
    public let bodyBoldItalicFont: NSFont
    public let blockquoteFont: NSFont
    public let inlineCodeFont: NSFont
    public let fencedCodeFont: NSFont
    public let listMarkerFont: NSFont
    public let listMarkerCharAdvance: CGFloat
    public let tableFont: NSFont
    public let tableBoldFont: NSFont
    public let tableItalicFont: NSFont
    public let tableBoldItalicFont: NSFont
    public let tableBodyFont: NSFont
    public let tableBodyBoldFont: NSFont
    public let tableBodyItalicFont: NSFont
    public let tableBodyBoldItalicFont: NSFont
    public let tableHeaderFont: NSFont
    public let tableHeaderItalicFont: NSFont
    public let tableInlineCodeFont: NSFont
    public let frontmatterFont: NSFont
    public let frontmatterKeyFont: NSFont
    public let gutterMarkerFont: NSFont
    public let languageBadgeFont: NSFont
    public let concealedFont: NSFont
    let bodyLine: LineBox
    let codeLine: LineBox
    let tableLine: LineBox
    let frontmatterLine: LineBox
    private let headingLines: [LineBox]

    private let headingFonts: [[NSFont]]

    public let bodyParagraphStyle: NSParagraphStyle
    public let fencedCodeParagraphStyle: NSParagraphStyle
    public let fencedCodeDelimiterParagraphStyle: NSParagraphStyle
    public let frontmatterParagraphStyle: NSParagraphStyle
    private let headingParagraphStyles: [NSParagraphStyle]
    private let blockquoteParagraphStyles: [NSParagraphStyle]
    private let listParagraphStyles: [[NSParagraphStyle]]
    private let orderedListParagraphStyleCache: [OrderedListStyleKey: NSParagraphStyle]
    private let tableParagraphStyles: [NSParagraphStyle]
    private let quotedFencedCodeParagraphStyles: [NSParagraphStyle]

    private struct OrderedListStyleKey: Hashable {
        let depth: Int
        let blockquoteDepth: Int
        let leadingWhitespaceColumns: Int
        let markerWithSpaceColumns: Int
        let hasTaskCheckbox: Bool
    }

    public init(
        chromeMode: EditorChromeMode,
        leftGutterWidth: CGFloat = 80,
        gutterMarkerGap: CGFloat = 16,
        blockquoteIndent: CGFloat = 16,
        blockquoteBarWidth: CGFloat = 2.5,
        fencedCodeHorizontalInset: CGFloat = 18,
        fencedCodeCornerRadius: CGFloat = 6,
        listIndentStep: CGFloat = 22,
        listBulletRadius: CGFloat = 2.6,
        taskCheckboxSize: CGFloat = 14,
        taskCheckboxCornerRadius: CGFloat = 3.5,
        thematicBreakThickness: CGFloat = 1.0,
        tableHorizontalInset: CGFloat = 12,
        tableCellHorizontalPadding: CGFloat = 12,
        tableCellVerticalPadding: CGFloat = 8,
        tableHeaderVerticalPadding: CGFloat = 9,
        tableOuterVerticalMargin: CGFloat = 8,
        tableCornerRadius: CGFloat = 8,
        frontmatterHorizontalInset: CGFloat = 14,
        frontmatterCornerRadius: CGFloat = 6,
        concealedFontSize: CGFloat = 0.01,
        topBottomInset: CGFloat = 24
    ) {
        self.chromeMode = chromeMode
        self.leftGutterWidth = leftGutterWidth
        self.gutterMarkerGap = gutterMarkerGap
        self.blockquoteIndent = blockquoteIndent
        self.blockquoteBarWidth = blockquoteBarWidth
        self.fencedCodeHorizontalInset = fencedCodeHorizontalInset
        self.fencedCodeCornerRadius = fencedCodeCornerRadius
        self.listIndentStep = listIndentStep
        self.listBulletRadius = listBulletRadius
        self.taskCheckboxSize = taskCheckboxSize
        self.taskCheckboxCornerRadius = taskCheckboxCornerRadius
        self.thematicBreakThickness = thematicBreakThickness
        self.tableHorizontalInset = tableHorizontalInset
        self.tableCellHorizontalPadding = tableCellHorizontalPadding
        self.tableCellVerticalPadding = tableCellVerticalPadding
        self.tableHeaderVerticalPadding = tableHeaderVerticalPadding
        self.tableOuterVerticalMargin = tableOuterVerticalMargin
        self.tableCornerRadius = tableCornerRadius
        self.frontmatterHorizontalInset = frontmatterHorizontalInset
        self.frontmatterCornerRadius = frontmatterCornerRadius
        self.concealedFontSize = concealedFontSize
        self.topBottomInset = topBottomInset

        self.canvasColor = ChromePalette.canvasBackground
        self.proseColor = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xE6EDF3)
        self.headingColor = ChromePalette.adaptiveColor(light: 0x111418, dark: 0xF0F3F8)
        self.strongColor = ChromePalette.adaptiveColor(light: 0x111418, dark: 0xF0F3F8)
        self.secondaryTextColor = ChromePalette.adaptiveColor(light: 0x59636E, dark: 0xA5B1C2)
        self.blockquoteTextColor = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0xA5B1C2)
        self.blockquoteBarColor = ChromePalette.adaptiveColor(light: 0xC7D0DC, dark: 0x4E5B70)
        self.inlineCodeColor = ChromePalette.adaptiveColor(light: 0x9A5000, dark: 0xE5B567)
        let codeFill: (light: UInt32, dark: UInt32) = (0xF1F3F6, 0x232730)
        self.inlineCodeBackgroundColor = ChromePalette.pageTint(light: codeFill.light, dark: codeFill.dark)
        self.linkColor = ChromePalette.adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)
        self.gutterMarkerColor = ChromePalette.adaptiveColor(light: 0x8C959F, dark: 0x6E7681)
        self.gutterMarkerActiveColor = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0x9AA5B4)
        // Translucent, because text backgrounds are painted over the selection highlight.
        self.activeSpanBackgroundColor = ChromePalette.adaptiveColor(
            light: 0x3F8AE6,
            lightAlpha: 0.12,
            dark: 0x6690D6,
            darkAlpha: 0.2
        )
        self.revealedDelimiterColor = ChromePalette.adaptiveColor(light: 0x656D76, dark: 0x8B949E)
        self.fencedCodeBackgroundColor = ChromePalette.pageTint(light: 0xF6F8FA, dark: 0x1C2029)
        self.fencedCodeBorderColor = ChromePalette.adaptiveColor(light: 0xD8DEE4, dark: 0x2E3440)
        self.fencedCodeTextColor = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xDCE4EE)
        // In Dark as bright as other marks, or they vanish in a selection.
        self.fencedCodeDelimiterColor = ChromePalette.adaptiveColor(light: 0x6E7781, dark: 0x8B949E)
        self.fencedCodeLanguageBadgeColor = ChromePalette.adaptiveColor(light: 0x656D76, dark: 0x7D8590)
        self.listBulletColor = ChromePalette.adaptiveColor(light: 0x57606A, dark: 0x8B949E)
        self.listMarkerColor = ChromePalette.adaptiveColor(light: 0x57606A, dark: 0x8B949E)
        self.checkboxBorderColor = ChromePalette.adaptiveColor(light: 0x8C959F, dark: 0x6E7681)
        self.checkboxUncheckedFillColor = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x1C2029)
        self.checkboxCheckedFillColor = ChromePalette.adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)
        self.checkboxCheckmarkColor = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x0D1117)
        self.completedTaskTextColor = ChromePalette.adaptiveColor(light: 0x6E7781, dark: 0x7D8590)
        self.thematicBreakColor = ChromePalette.adaptiveColor(light: 0xD0D7DE, dark: 0x30363D)
        let rowFill: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x161A22)
        let altRowFill: (light: UInt32, dark: UInt32) = (0xF8FAFC, 0x1B2029)
        let headerFill: (light: UInt32, dark: UInt32) = (0xF1F4F8, 0x212734)
        self.tableBackgroundColor = ChromePalette.adaptiveColor(light: rowFill.light, dark: rowFill.dark)
        self.tableAltRowBackgroundColor = ChromePalette.adaptiveColor(light: altRowFill.light, dark: altRowFill.dark)
        self.tableHeaderBackgroundColor = ChromePalette.adaptiveColor(light: headerFill.light, dark: headerFill.dark)
        self.tableCodeBackgroundColor = ChromePalette.tint(light: codeFill.light, dark: codeFill.dark, on: rowFill)
        self.tableAltRowCodeBackgroundColor = ChromePalette.tint(light: codeFill.light, dark: codeFill.dark, on: altRowFill)
        self.tableHeaderCodeBackgroundColor = ChromePalette.tint(light: codeFill.light, dark: codeFill.dark, on: headerFill)
        self.tableBorderColor = ChromePalette.adaptiveColor(light: 0xD0D7DE, dark: 0x303746)
        self.tableHeaderBorderColor = ChromePalette.adaptiveColor(light: 0xC4CDD8, dark: 0x3B4457)
        self.tableGridLineColor = ChromePalette.adaptiveColor(light: 0xE5E9F0, dark: 0x282F3C)
        let activeRowFill: (light: UInt32, dark: UInt32) = (0xEDF4FD, 0x1F2A3C)
        self.tableActiveRowBackgroundColor = ChromePalette.pageTint(light: activeRowFill.light, dark: activeRowFill.dark)
        self.tableActiveRowCodeBackgroundColor = ChromePalette.tint(
            light: codeFill.light, dark: codeFill.dark, on: activeRowFill
        )
        self.tableDelimiterColor = ChromePalette.adaptiveColor(light: 0x8C959F, dark: 0x606A78)
        self.frontmatterBackgroundColor = ChromePalette.pageTint(light: 0xF6F8FA, dark: 0x1A1E26)
        self.frontmatterBorderColor = ChromePalette.adaptiveColor(light: 0xD8DEE4, dark: 0x2C323E)
        self.frontmatterFenceColor = ChromePalette.adaptiveColor(light: 0x8C959F, dark: 0x8B949E)
        self.frontmatterKeyColor = ChromePalette.adaptiveColor(light: 0x0550AE, dark: 0x79C0FF)
        self.frontmatterTextColor = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0xA5B1C2)
        self.selectionBackgroundColor = ChromePalette.adaptiveColor(light: 0xB6D7FF, dark: 0x264F78)
        self.insertionPointColor = ChromePalette.adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)

        let isMono = chromeMode == .monospaceWriter
        let bodyBase = isMono
            ? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            : NSFont.systemFont(ofSize: 14, weight: .regular)
        let bodyBold = isMono
            ? NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
            : NSFont.systemFont(ofSize: 14, weight: .bold)
        let bodyItalic = Self.italicized(bodyBase)
        let bodyBoldItalic = Self.italicized(bodyBold)

        self.bodyFont = bodyBase
        self.bodyBoldFont = bodyBold
        self.bodyItalicFont = bodyItalic
        self.bodyBoldItalicFont = bodyBoldItalic
        self.blockquoteFont = bodyItalic

        let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        self.inlineCodeFont = codeFont
        self.fencedCodeFont = codeFont

        let markerFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        self.listMarkerFont = markerFont
        let computedMarkerCharAdvance = NSAttributedString(
            string: "0",
            attributes: [.font: markerFont]
        ).size().width
        self.listMarkerCharAdvance = computedMarkerCharAdvance

        let builtTableBold = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        self.tableFont = codeFont
        self.tableBoldFont = builtTableBold
        self.tableItalicFont = Self.italicized(codeFont)
        self.tableBoldItalicFont = Self.italicized(builtTableBold)

        let builtTableBody = isMono
            ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            : NSFont.systemFont(ofSize: 13, weight: .regular)
        let builtTableBodyBold = isMono
            ? NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
            : NSFont.systemFont(ofSize: 13, weight: .semibold)
        let builtTableHeader = isMono
            ? NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
            : NSFont.systemFont(ofSize: 13, weight: .semibold)
        self.tableBodyFont = builtTableBody
        self.tableBodyBoldFont = builtTableBodyBold
        self.tableBodyItalicFont = Self.italicized(builtTableBody)
        self.tableBodyBoldItalicFont = Self.italicized(builtTableBodyBold)
        self.tableHeaderFont = builtTableHeader
        self.tableHeaderItalicFont = Self.italicized(builtTableHeader)
        self.tableInlineCodeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        let builtFrontmatterFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        self.frontmatterFont = builtFrontmatterFont
        self.frontmatterKeyFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)

        self.gutterMarkerFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)
        self.languageBadgeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        self.concealedFont = NSFont.systemFont(ofSize: concealedFontSize, weight: .regular)

        // The line of a card already has room above and below its text, and the card only adds what is missing to
        // the room at the sides.
        let codeLine = LineBox(font: codeFont, multiple: 1.42)
        self.codeLine = codeLine
        self.fencedCodeVerticalPadding = fencedCodeHorizontalInset - codeLine.room

        let frontmatterLine = LineBox(font: builtFrontmatterFont, multiple: 1.42)
        self.frontmatterLine = frontmatterLine
        self.frontmatterVerticalPadding = frontmatterHorizontalInset - frontmatterLine.room

        // About as tall as a wrapped line in a finished cell, so that a row needs no more height with the caret in it.
        let tableLine = LineBox(font: codeFont, multiple: 1.3)
        self.tableLine = tableLine

        let headingSpecs: [(CGFloat, NSFont.Weight)] = isMono
            ? [
                (21, .bold),
                (17, .semibold),
                (15, .semibold),
                (14, .semibold),
                (14, .semibold),
                (14, .semibold)
            ]
            : [
                (24, .bold),
                (18, .semibold),
                (15.5, .semibold),
                (14, .semibold),
                (14, .semibold),
                (14, .semibold)
            ]

        var builtHeadingFonts: [[NSFont]] = []
        builtHeadingFonts.reserveCapacity(6)
        var builtHeadingLines: [LineBox] = []
        var builtHeadingStyles: [NSParagraphStyle] = []
        builtHeadingStyles.reserveCapacity(6)

        for (size, weight) in headingSpecs {
            let base = isMono
                ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            let bold = isMono
                ? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
                : NSFont.systemFont(ofSize: size, weight: .bold)
            let italic = Self.italicized(base)
            let boldItalic = Self.italicized(bold)
            builtHeadingFonts.append([base, bold, italic, boldItalic])

            let line = LineBox(font: base, multiple: 1.35)
            builtHeadingLines.append(line)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = line.height
            builtHeadingStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.headingFonts = builtHeadingFonts
        self.headingLines = builtHeadingLines
        self.headingParagraphStyles = builtHeadingStyles

        let bodyLine = LineBox(font: bodyBase, multiple: 1.45)
        self.bodyLine = bodyLine
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.minimumLineHeight = bodyLine.height
        self.bodyParagraphStyle = bodyStyle.copy() as! NSParagraphStyle

        var builtQuoteStyles: [NSParagraphStyle] = []
        builtQuoteStyles.reserveCapacity(6)
        for depth in 1...6 {
            let style = NSMutableParagraphStyle()
            let indent = blockquoteIndent * CGFloat(depth)
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.minimumLineHeight = bodyLine.height
            builtQuoteStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.blockquoteParagraphStyles = builtQuoteStyles

        var builtListStyles: [[NSParagraphStyle]] = []
        builtListStyles.reserveCapacity(4)
        for quoteDepth in 0...3 {
            var depthRow: [NSParagraphStyle] = []
            depthRow.reserveCapacity(6)
            for depth in 1...6 {
                let style = NSMutableParagraphStyle()
                let indent = CGFloat(quoteDepth) * blockquoteIndent + CGFloat(depth) * listIndentStep
                style.firstLineHeadIndent = indent
                style.headIndent = indent
                style.minimumLineHeight = bodyLine.height
                depthRow.append(style.copy() as! NSParagraphStyle)
            }
            builtListStyles.append(depthRow)
        }
        self.listParagraphStyles = builtListStyles

        var builtOrderedCache: [OrderedListStyleKey: NSParagraphStyle] = [:]
        builtOrderedCache.reserveCapacity(336)
        for depth in 1...4 {
            for quoteDepth in 0...1 {
                for leadingCols in 0...6 {
                    for markerCols in 3...5 {
                        for hasTask in [false, true] {
                            let key = OrderedListStyleKey(
                                depth: depth,
                                blockquoteDepth: quoteDepth,
                                leadingWhitespaceColumns: leadingCols,
                                markerWithSpaceColumns: markerCols,
                                hasTaskCheckbox: hasTask
                            )
                            builtOrderedCache[key] = Self.buildOrderedListParagraphStyle(
                                depth: depth,
                                blockquoteDepth: quoteDepth,
                                leadingWhitespaceColumns: leadingCols,
                                markerWithSpaceColumns: markerCols,
                                hasTaskCheckbox: hasTask,
                                blockquoteIndent: blockquoteIndent,
                                listIndentStep: listIndentStep,
                                listMarkerCharAdvance: computedMarkerCharAdvance,
                                taskCheckboxSize: taskCheckboxSize,
                                minimumLineHeight: bodyLine.height
                            )
                        }
                    }
                }
            }
        }
        self.orderedListParagraphStyleCache = builtOrderedCache

        var builtTableStyles: [NSParagraphStyle] = []
        builtTableStyles.reserveCapacity(4)
        for quoteDepth in 0...3 {
            let style = NSMutableParagraphStyle()
            let indent = CGFloat(quoteDepth) * blockquoteIndent + tableHorizontalInset
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.tailIndent = -tableHorizontalInset
            style.minimumLineHeight = tableLine.height
            builtTableStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.tableParagraphStyles = builtTableStyles

        let fmStyle = NSMutableParagraphStyle()
        fmStyle.firstLineHeadIndent = frontmatterHorizontalInset
        fmStyle.headIndent = frontmatterHorizontalInset
        fmStyle.tailIndent = -frontmatterHorizontalInset
        fmStyle.minimumLineHeight = frontmatterLine.height
        self.frontmatterParagraphStyle = fmStyle.copy() as! NSParagraphStyle

        let fencedStyle = NSMutableParagraphStyle()
        fencedStyle.firstLineHeadIndent = fencedCodeHorizontalInset
        fencedStyle.headIndent = fencedCodeHorizontalInset
        fencedStyle.tailIndent = -fencedCodeHorizontalInset
        fencedStyle.minimumLineHeight = codeLine.height
        self.fencedCodeParagraphStyle = fencedStyle.copy() as! NSParagraphStyle

        let fencedDelimStyle = NSMutableParagraphStyle()
        fencedDelimStyle.firstLineHeadIndent = fencedCodeHorizontalInset
        fencedDelimStyle.headIndent = fencedCodeHorizontalInset
        fencedDelimStyle.tailIndent = -fencedCodeHorizontalInset
        fencedDelimStyle.minimumLineHeight = codeLine.height
        self.fencedCodeDelimiterParagraphStyle = fencedDelimStyle.copy() as! NSParagraphStyle

        var builtQuotedFencedStyles: [NSParagraphStyle] = []
        builtQuotedFencedStyles.reserveCapacity(3)
        for quoteDepth in 1...3 {
            let style = NSMutableParagraphStyle()
            let indent = CGFloat(quoteDepth) * blockquoteIndent + fencedCodeHorizontalInset
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.tailIndent = -fencedCodeHorizontalInset
            style.minimumLineHeight = codeLine.height
            builtQuotedFencedStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.quotedFencedCodeParagraphStyles = builtQuotedFencedStyles
    }

    public func headingFont(level: Int, traits: GalleyFontTraits = []) -> NSFont {
        let clampedIndex = min(max(level - 1, 0), headingFonts.count - 1)
        return headingFonts[clampedIndex][Int(traits.rawValue & 0x3)]
    }

    public func bodyFont(traits: GalleyFontTraits) -> NSFont {
        switch traits.rawValue & 0x3 {
        case GalleyFontTraits.bold.rawValue:
            return bodyBoldFont
        case GalleyFontTraits.italic.rawValue:
            return bodyItalicFont
        case (GalleyFontTraits.bold.rawValue | GalleyFontTraits.italic.rawValue):
            return bodyBoldItalicFont
        default:
            return bodyFont
        }
    }

    public func tableFont(traits: GalleyFontTraits, isHeader: Bool) -> NSFont {
        let effectiveTraits = isHeader ? traits.union(.bold) : traits
        switch effectiveTraits.rawValue & 0x3 {
        case GalleyFontTraits.bold.rawValue:
            return tableBoldFont
        case GalleyFontTraits.italic.rawValue:
            return tableItalicFont
        case (GalleyFontTraits.bold.rawValue | GalleyFontTraits.italic.rawValue):
            return tableBoldItalicFont
        default:
            return tableFont
        }
    }

    public func tableCellFont(traits: GalleyFontTraits, isHeader: Bool) -> NSFont {
        if isHeader {
            return traits.contains(.italic) ? tableHeaderItalicFont : tableHeaderFont
        }
        switch traits.rawValue & 0x3 {
        case GalleyFontTraits.bold.rawValue:
            return tableBodyBoldFont
        case GalleyFontTraits.italic.rawValue:
            return tableBodyItalicFont
        case (GalleyFontTraits.bold.rawValue | GalleyFontTraits.italic.rawValue):
            return tableBodyBoldItalicFont
        default:
            return tableBodyFont
        }
    }

    public func collapsedTableRowParagraphStyle(height: CGFloat, blockquoteDepth: Int) -> NSParagraphStyle {
        let clampedHeight = max(1.0, height)
        let indent = CGFloat(max(0, blockquoteDepth)) * blockquoteIndent
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = clampedHeight
        style.maximumLineHeight = clampedHeight
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        return style.copy() as! NSParagraphStyle
    }

    func headingLine(level: Int) -> LineBox {
        headingLines[min(max(level - 1, 0), headingLines.count - 1)]
    }

    public func headingParagraphStyle(level: Int, blockquoteDepth: Int = 0) -> NSParagraphStyle {
        let clampedIndex = min(max(level - 1, 0), headingParagraphStyles.count - 1)
        guard blockquoteDepth > 0 else {
            return headingParagraphStyles[clampedIndex]
        }
        let style = blockquoteParagraphStyle(depth: blockquoteDepth).mutableCopy() as! NSMutableParagraphStyle
        style.minimumLineHeight = headingLine(level: level).height
        return style.copy() as! NSParagraphStyle
    }

    public func blockquoteParagraphStyle(depth: Int) -> NSParagraphStyle {
        let clampedDepth = max(depth, 1)
        if clampedDepth <= blockquoteParagraphStyles.count {
            return blockquoteParagraphStyles[clampedDepth - 1]
        }
        let style = NSMutableParagraphStyle()
        let indent = blockquoteIndent * CGFloat(clampedDepth)
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.minimumLineHeight = bodyLine.height
        return style.copy() as! NSParagraphStyle
    }

    /// A marker shown as raw text hangs left of the item's text, so the text keeps its column.
    public func listParagraphStyle(
        depth: Int,
        blockquoteDepth: Int = 0,
        revealedMarkerColumns: Int = 0
    ) -> NSParagraphStyle {
        let clampedDepth = max(1, depth)
        let clampedQuote = max(0, blockquoteDepth)
        if revealedMarkerColumns <= 0,
           clampedQuote < listParagraphStyles.count,
           clampedDepth <= listParagraphStyles[clampedQuote].count
        {
            return listParagraphStyles[clampedQuote][clampedDepth - 1]
        }
        let style = NSMutableParagraphStyle()
        let quoteX = CGFloat(clampedQuote) * blockquoteIndent
        let indent = quoteX + CGFloat(clampedDepth) * listIndentStep
        let markerWidth = CGFloat(max(0, revealedMarkerColumns)) * listMarkerCharAdvance
        style.firstLineHeadIndent = max(quoteX, indent - markerWidth)
        style.headIndent = indent
        style.minimumLineHeight = bodyLine.height
        return style.copy() as! NSParagraphStyle
    }

    public func orderedListParagraphStyle(
        depth: Int,
        blockquoteDepth: Int,
        leadingWhitespaceColumns: Int,
        markerWithSpaceColumns: Int,
        hasTaskCheckbox: Bool
    ) -> NSParagraphStyle {
        let clampedDepth = max(1, depth)
        let clampedQuote = max(0, blockquoteDepth)
        let clampedLeading = max(0, leadingWhitespaceColumns)
        let clampedMarker = max(0, markerWithSpaceColumns)
        let key = OrderedListStyleKey(
            depth: clampedDepth,
            blockquoteDepth: clampedQuote,
            leadingWhitespaceColumns: clampedLeading,
            markerWithSpaceColumns: clampedMarker,
            hasTaskCheckbox: hasTaskCheckbox
        )
        if let cached = orderedListParagraphStyleCache[key] {
            return cached
        }
        return Self.buildOrderedListParagraphStyle(
            depth: clampedDepth,
            blockquoteDepth: clampedQuote,
            leadingWhitespaceColumns: clampedLeading,
            markerWithSpaceColumns: clampedMarker,
            hasTaskCheckbox: hasTaskCheckbox,
            blockquoteIndent: blockquoteIndent,
            listIndentStep: listIndentStep,
            listMarkerCharAdvance: listMarkerCharAdvance,
            taskCheckboxSize: taskCheckboxSize,
            minimumLineHeight: bodyLine.height
        )
    }

    public func tableParagraphStyle(blockquoteDepth: Int = 0) -> NSParagraphStyle {
        let clampedQuote = max(0, blockquoteDepth)
        if clampedQuote < tableParagraphStyles.count {
            return tableParagraphStyles[clampedQuote]
        }
        let style = NSMutableParagraphStyle()
        let indent = CGFloat(clampedQuote) * blockquoteIndent + tableHorizontalInset
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.tailIndent = -tableHorizontalInset
        style.minimumLineHeight = tableLine.height
        return style.copy() as! NSParagraphStyle
    }

    public func thematicBreakParagraphStyle(blockquoteDepth: Int = 0) -> NSParagraphStyle {
        blockquoteDepth > 0
            ? blockquoteParagraphStyle(depth: blockquoteDepth)
            : bodyParagraphStyle
    }

    public func fencedCodeParagraphStyle(
        blockquoteDepth: Int,
        isDelimiter: Bool
    ) -> NSParagraphStyle {
        let clampedQuote = max(0, blockquoteDepth)
        if clampedQuote == 0 {
            return isDelimiter ? fencedCodeDelimiterParagraphStyle : fencedCodeParagraphStyle
        }
        if clampedQuote <= quotedFencedCodeParagraphStyles.count {
            return quotedFencedCodeParagraphStyles[clampedQuote - 1]
        }
        let style = NSMutableParagraphStyle()
        let indent = CGFloat(clampedQuote) * blockquoteIndent + fencedCodeHorizontalInset
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.tailIndent = -fencedCodeHorizontalInset
        style.minimumLineHeight = codeLine.height
        return style.copy() as! NSParagraphStyle
    }

    public func defaultTypingAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: proseColor,
            .paragraphStyle: bodyParagraphStyle
        ]
    }

    public static func == (lhs: GalleyEditorTheme, rhs: GalleyEditorTheme) -> Bool {
        lhs.chromeMode == rhs.chromeMode
            && lhs.leftGutterWidth == rhs.leftGutterWidth
            && lhs.gutterMarkerGap == rhs.gutterMarkerGap
            && lhs.blockquoteIndent == rhs.blockquoteIndent
            && lhs.blockquoteBarWidth == rhs.blockquoteBarWidth
            && lhs.fencedCodeHorizontalInset == rhs.fencedCodeHorizontalInset
            && lhs.fencedCodeVerticalPadding == rhs.fencedCodeVerticalPadding
            && lhs.fencedCodeCornerRadius == rhs.fencedCodeCornerRadius
            && lhs.listIndentStep == rhs.listIndentStep
            && lhs.listBulletRadius == rhs.listBulletRadius
            && lhs.taskCheckboxSize == rhs.taskCheckboxSize
            && lhs.taskCheckboxCornerRadius == rhs.taskCheckboxCornerRadius
            && lhs.thematicBreakThickness == rhs.thematicBreakThickness
            && lhs.tableHorizontalInset == rhs.tableHorizontalInset
            && lhs.tableCellHorizontalPadding == rhs.tableCellHorizontalPadding
            && lhs.tableCellVerticalPadding == rhs.tableCellVerticalPadding
            && lhs.tableHeaderVerticalPadding == rhs.tableHeaderVerticalPadding
            && lhs.tableOuterVerticalMargin == rhs.tableOuterVerticalMargin
            && lhs.tableCornerRadius == rhs.tableCornerRadius
            && lhs.frontmatterHorizontalInset == rhs.frontmatterHorizontalInset
            && lhs.frontmatterVerticalPadding == rhs.frontmatterVerticalPadding
            && lhs.frontmatterCornerRadius == rhs.frontmatterCornerRadius
            && lhs.concealedFontSize == rhs.concealedFontSize
            && lhs.topBottomInset == rhs.topBottomInset
    }

    private static func buildOrderedListParagraphStyle(
        depth: Int,
        blockquoteDepth: Int,
        leadingWhitespaceColumns: Int,
        markerWithSpaceColumns: Int,
        hasTaskCheckbox: Bool,
        blockquoteIndent: CGFloat,
        listIndentStep: CGFloat,
        listMarkerCharAdvance: CGFloat,
        taskCheckboxSize: CGFloat,
        minimumLineHeight: CGFloat
    ) -> NSParagraphStyle {
        let quoteX = CGFloat(blockquoteDepth) * blockquoteIndent
        let targetMarkerX = quoteX + CGFloat(max(0, depth - 1)) * listIndentStep
        let leadingWidth = CGFloat(leadingWhitespaceColumns) * listMarkerCharAdvance
        let firstLineHeadIndent = max(quoteX, targetMarkerX - leadingWidth)
        let markerWidth = CGFloat(markerWithSpaceColumns) * listMarkerCharAdvance
        let checkboxSlot: CGFloat = hasTaskCheckbox ? (taskCheckboxSize + 6) : 0
        let headIndent = firstLineHeadIndent + leadingWidth + markerWidth + checkboxSlot

        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = firstLineHeadIndent
        style.headIndent = headIndent
        style.minimumLineHeight = minimumLineHeight
        return style.copy() as! NSParagraphStyle
    }

    private static func italicized(_ font: NSFont) -> NSFont {
        let converted = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        if converted.fontDescriptor.symbolicTraits.contains(.italic) {
            return converted
        }
        let descriptor = font.fontDescriptor.withSymbolicTraits(
            font.fontDescriptor.symbolicTraits.union(.italic)
        )
        if let styled = NSFont(descriptor: descriptor, size: font.pointSize),
           styled.fontDescriptor.symbolicTraits.contains(.italic)
        {
            return styled
        }
        let obliqueMatrix = NSAffineTransform()
        obliqueMatrix.transformStruct = NSAffineTransformStruct(
            m11: 1, m12: 0, m21: 0.2, m22: 1, tX: 0, tY: 0
        )
        let obliqueDescriptor = font.fontDescriptor.withMatrix(obliqueMatrix as AffineTransform)
        return NSFont(descriptor: obliqueDescriptor, size: font.pointSize) ?? font
    }
}

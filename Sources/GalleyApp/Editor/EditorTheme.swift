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
    public let concealedFontSize: CGFloat
    public let lineHeightMultiple: CGFloat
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
    public let selectionBackgroundColor: NSColor
    public let insertionPointColor: NSColor

    public let bodyFont: NSFont
    public let bodyBoldFont: NSFont
    public let bodyItalicFont: NSFont
    public let bodyBoldItalicFont: NSFont
    public let blockquoteFont: NSFont
    public let inlineCodeFont: NSFont
    public let fencedCodeFont: NSFont
    public let gutterMarkerFont: NSFont
    public let languageBadgeFont: NSFont
    public let concealedFont: NSFont
    public let codeLineHeight: CGFloat

    private let headingFonts: [[NSFont]]

    public let bodyParagraphStyle: NSParagraphStyle
    public let fencedCodeParagraphStyle: NSParagraphStyle
    public let fencedCodeDelimiterParagraphStyle: NSParagraphStyle
    private let headingParagraphStyles: [NSParagraphStyle]
    private let blockquoteParagraphStyles: [NSParagraphStyle]

    public init(
        chromeMode: EditorChromeMode,
        leftGutterWidth: CGFloat = 80,
        gutterMarkerGap: CGFloat = 16,
        blockquoteIndent: CGFloat = 16,
        blockquoteBarWidth: CGFloat = 2.5,
        fencedCodeHorizontalInset: CGFloat = 18,
        fencedCodeVerticalPadding: CGFloat = 10,
        fencedCodeCornerRadius: CGFloat = 6,
        concealedFontSize: CGFloat = 0.01,
        lineHeightMultiple: CGFloat = 1.45,
        topBottomInset: CGFloat = 24
    ) {
        self.chromeMode = chromeMode
        self.leftGutterWidth = leftGutterWidth
        self.gutterMarkerGap = gutterMarkerGap
        self.blockquoteIndent = blockquoteIndent
        self.blockquoteBarWidth = blockquoteBarWidth
        self.fencedCodeHorizontalInset = fencedCodeHorizontalInset
        self.fencedCodeVerticalPadding = fencedCodeVerticalPadding
        self.fencedCodeCornerRadius = fencedCodeCornerRadius
        self.concealedFontSize = concealedFontSize
        self.lineHeightMultiple = lineHeightMultiple
        self.topBottomInset = topBottomInset

        self.canvasColor = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x16181D)
        self.proseColor = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xE6EDF3)
        self.headingColor = ChromePalette.adaptiveColor(light: 0x111418, dark: 0xF0F3F8)
        self.strongColor = ChromePalette.adaptiveColor(light: 0x111418, dark: 0xF0F3F8)
        self.secondaryTextColor = ChromePalette.adaptiveColor(light: 0x59636E, dark: 0xA5B1C2)
        self.blockquoteTextColor = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0xA5B1C2)
        self.blockquoteBarColor = ChromePalette.adaptiveColor(light: 0xC7D0DC, dark: 0x4E5B70)
        self.inlineCodeColor = ChromePalette.adaptiveColor(light: 0x9A5000, dark: 0xE5B567)
        self.inlineCodeBackgroundColor = ChromePalette.adaptiveColor(light: 0xF1F3F6, dark: 0x232730)
        self.linkColor = ChromePalette.adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)
        self.gutterMarkerColor = ChromePalette.adaptiveColor(light: 0x8C959F, dark: 0x6E7681)
        self.gutterMarkerActiveColor = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0x9AA5B4)
        self.activeSpanBackgroundColor = ChromePalette.adaptiveColor(light: 0xE8F1FC, dark: 0x263042)
        self.revealedDelimiterColor = ChromePalette.adaptiveColor(light: 0x656D76, dark: 0x8B949E)
        self.fencedCodeBackgroundColor = ChromePalette.adaptiveColor(light: 0xF6F8FA, dark: 0x1C2029)
        self.fencedCodeBorderColor = ChromePalette.adaptiveColor(light: 0xD8DEE4, dark: 0x2E3440)
        self.fencedCodeTextColor = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xDCE4EE)
        self.fencedCodeDelimiterColor = ChromePalette.adaptiveColor(light: 0x6E7781, dark: 0x6E7681)
        self.fencedCodeLanguageBadgeColor = ChromePalette.adaptiveColor(light: 0x656D76, dark: 0x7D8590)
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
        self.gutterMarkerFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)
        self.languageBadgeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        self.concealedFont = NSFont.systemFont(ofSize: concealedFontSize, weight: .regular)

        let rawCodeHeight = ceil(codeFont.ascender - codeFont.descender + codeFont.leading)
        let computedCodeLineHeight = ceil(rawCodeHeight * 1.42)
        self.codeLineHeight = computedCodeLineHeight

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

            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.35
            style.minimumLineHeight = ceil((base.ascender - base.descender + base.leading) * 1.35)
            builtHeadingStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.headingFonts = builtHeadingFonts
        self.headingParagraphStyles = builtHeadingStyles

        let bodyLineHeight = ceil((bodyBase.ascender - bodyBase.descender + bodyBase.leading) * lineHeightMultiple)
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineHeightMultiple = lineHeightMultiple
        bodyStyle.minimumLineHeight = bodyLineHeight
        self.bodyParagraphStyle = bodyStyle.copy() as! NSParagraphStyle

        var builtQuoteStyles: [NSParagraphStyle] = []
        builtQuoteStyles.reserveCapacity(6)
        for depth in 1...6 {
            let style = NSMutableParagraphStyle()
            let indent = blockquoteIndent * CGFloat(depth)
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.lineHeightMultiple = lineHeightMultiple
            style.minimumLineHeight = bodyLineHeight
            builtQuoteStyles.append(style.copy() as! NSParagraphStyle)
        }
        self.blockquoteParagraphStyles = builtQuoteStyles

        let fencedStyle = NSMutableParagraphStyle()
        fencedStyle.firstLineHeadIndent = fencedCodeHorizontalInset
        fencedStyle.headIndent = fencedCodeHorizontalInset
        fencedStyle.tailIndent = -fencedCodeHorizontalInset
        fencedStyle.lineHeightMultiple = 1.42
        fencedStyle.minimumLineHeight = computedCodeLineHeight
        self.fencedCodeParagraphStyle = fencedStyle.copy() as! NSParagraphStyle

        let fencedDelimStyle = NSMutableParagraphStyle()
        fencedDelimStyle.firstLineHeadIndent = fencedCodeHorizontalInset
        fencedDelimStyle.headIndent = fencedCodeHorizontalInset
        fencedDelimStyle.tailIndent = -fencedCodeHorizontalInset
        fencedDelimStyle.lineHeightMultiple = 1.42
        fencedDelimStyle.minimumLineHeight = computedCodeLineHeight
        self.fencedCodeDelimiterParagraphStyle = fencedDelimStyle.copy() as! NSParagraphStyle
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

    public func headingParagraphStyle(level: Int) -> NSParagraphStyle {
        let clampedIndex = min(max(level - 1, 0), headingParagraphStyles.count - 1)
        return headingParagraphStyles[clampedIndex]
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
        style.lineHeightMultiple = lineHeightMultiple
        style.minimumLineHeight = bodyParagraphStyle.minimumLineHeight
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
            && lhs.concealedFontSize == rhs.concealedFontSize
            && lhs.lineHeightMultiple == rhs.lineHeightMultiple
            && lhs.topBottomInset == rhs.topBottomInset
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

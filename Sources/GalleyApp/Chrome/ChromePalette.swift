import AppKit

public enum ChromePalette {
    public static let canvasBackground = hexColor(0x16181D)
    public static let chromeSurface = hexColor(0x1B1F27)
    public static let statusStripBackground = hexColor(0x12151B)

    public static let divider = hexColor(0x2B313D)
    public static let gutterDivider = hexColor(0x262C37)

    public static let selectionRowFill = hexColor(0x23334B)
    public static let popoverSelectionFill = hexColor(0x243248)
    public static let popoverTintOverlay = hexColor(0x1B1F28, alpha: 0.78)
    public static let popoverBorder = hexColor(0x323846)
    public static let popoverDivider = hexColor(0x2C3240)
    public static let keycapFill = hexColor(0x252A36)
    public static let keycapBorder = hexColor(0x353C4B)

    public static let modePillFill = hexColor(0x1D2B42)
    public static let modePillHoverFill = hexColor(0x243551)
    public static let modePillBorder = hexColor(0x304A70)
    public static let modePillText = hexColor(0x6CB6FF)

    public static let enginePillFill = hexColor(0x1E222B)
    public static let enginePillBorder = hexColor(0x2F3542)
    public static let enginePillText = hexColor(0x8B949E)

    public static let headingBadgeFill = hexColor(0x1C2A40)
    public static let headingBadgeText = hexColor(0x58A6FF)

    public static let accentBlue = hexColor(0x58A6FF)
    public static let dirtyAmber = hexColor(0xF2B642)

    public static let primaryText = hexColor(0xEEF2F7)
    public static let secondaryText = hexColor(0xA5B1C2)
    public static let sidebarItemText = hexColor(0xC2CCD9)
    public static let statusText = hexColor(0x8B949E)
    public static let mutedText = hexColor(0x727B88)
    public static let dimText = hexColor(0x565F6D)
    public static let activeLineNumber = hexColor(0x9AA5B4)
    public static let mutedLineNumber = hexColor(0x565F6D)

    public static func hexColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

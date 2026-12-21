import AppKit

public enum ChromePalette {
    public static let canvasBackground = adaptiveColor(light: 0xFFFFFF, dark: 0x16181D)
    public static let chromeSurface = adaptiveColor(light: 0xF5F6F8, dark: 0x1B1F27)
    public static let statusStripBackground = adaptiveColor(light: 0xECEFF3, dark: 0x12151B)

    public static let divider = adaptiveColor(light: 0xD8DEE6, dark: 0x2B313D)
    public static let gutterDivider = adaptiveColor(light: 0xE5E9EF, dark: 0x262C37)

    public static let selectionRowFill = adaptiveColor(light: 0xDCEBFC, dark: 0x23334B)
    public static let popoverSelectionFill = adaptiveColor(light: 0xDCEBFC, dark: 0x243248)
    public static let popoverTintOverlay = adaptiveColor(
        light: 0xF8F9FB,
        lightAlpha: 0.86,
        dark: 0x1B1F28,
        darkAlpha: 0.78
    )
    public static let popoverBorder = adaptiveColor(light: 0xCBD2DC, dark: 0x323846)
    public static let popoverDivider = adaptiveColor(light: 0xDCE1E8, dark: 0x2C3240)
    public static let popoverShadow = adaptiveColor(
        light: 0x0F172A,
        lightAlpha: 0.16,
        dark: 0x000000,
        darkAlpha: 0.48
    )
    public static let keycapFill = adaptiveColor(light: 0xECEFF4, dark: 0x252A36)
    public static let keycapBorder = adaptiveColor(light: 0xCBD2DC, dark: 0x353C4B)

    public static let modePillFill = adaptiveColor(light: 0xE3EFFD, dark: 0x1D2B42)
    public static let modePillHoverFill = adaptiveColor(light: 0xD0E4FC, dark: 0x243551)
    public static let modePillBorder = adaptiveColor(light: 0xA9C8F0, dark: 0x304A70)
    public static let modePillText = adaptiveColor(light: 0x0958B8, dark: 0x6CB6FF)

    public static let headingBadgeFill = adaptiveColor(light: 0xE3EFFD, dark: 0x1C2A40)
    public static let headingBadgeText = adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)

    public static let accentBlue = adaptiveColor(light: 0x0969DA, dark: 0x58A6FF)
    public static let dirtyAmber = adaptiveColor(light: 0xC67A08, dark: 0xF2B642)

    public static let primaryText = adaptiveColor(light: 0x1F2328, dark: 0xEEF2F7)
    public static let secondaryText = adaptiveColor(light: 0x4B5563, dark: 0xA5B1C2)
    public static let sidebarItemText = adaptiveColor(light: 0x2F3742, dark: 0xC2CCD9)
    public static let statusText = adaptiveColor(light: 0x525D6B, dark: 0x8B949E)
    public static let mutedText = adaptiveColor(light: 0x616B78, dark: 0x727B88)
    public static let dimText = adaptiveColor(light: 0x788290, dark: 0x565F6D)
    public static let activeLineNumber = adaptiveColor(light: 0x424B57, dark: 0x9AA5B4)
    public static let mutedLineNumber = adaptiveColor(light: 0x8C959F, dark: 0x565F6D)

    public static func hexColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    public static func adaptiveColor(
        light lightHex: UInt32,
        lightAlpha: CGFloat = 1.0,
        dark darkHex: UInt32,
        darkAlpha: CGFloat = 1.0
    ) -> NSColor {
        let lightColor = hexColor(lightHex, alpha: lightAlpha)
        let darkColor = hexColor(darkHex, alpha: darkAlpha)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }
}

extension NSColor {
    internal func resolvedColor(for appearance: NSAppearance) -> NSColor {
        var resolved: NSColor = self
        appearance.performAsCurrentDrawingAppearance {
            resolved = self.usingColorSpace(.sRGB) ?? self
        }
        return resolved
    }

    internal func resolvedCGColor(for appearance: NSAppearance) -> CGColor {
        var resolved: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = self.cgColor
        }
        return resolved ?? self.cgColor
    }
}

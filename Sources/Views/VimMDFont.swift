import AppKit

/// Centralized font factory for VimMD using IBM Plex Mono across both GUI chrome
/// and editable text, with safe fallback to the system monospaced font.
public enum VimMDFont {
    public static let familyName = "IBM Plex Mono"

    private static let regularName = "IBMPlexMono"
    private static let boldName = "IBMPlexMono-Bold"
    private static let semiBoldName = "IBMPlexMono-SemiBold"
    private static let mediumName = "IBMPlexMono-Medium"
    private static let italicName = "IBMPlexMono-Italic"
    private static let boldItalicName = "IBMPlexMono-BoldItalic"

    public static func regular(size: CGFloat) -> NSFont {
        return NSFont(name: regularName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    public static func medium(size: CGFloat) -> NSFont {
        return NSFont(name: mediumName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
    }

    public static func semiBold(size: CGFloat) -> NSFont {
        return NSFont(name: semiBoldName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
    }

    public static func bold(size: CGFloat) -> NSFont {
        return NSFont(name: boldName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
    }

    public static func italic(size: CGFloat) -> NSFont {
        if let f = NSFont(name: italicName, size: size) {
            return f
        }
        return NSFontManager.shared.convert(regular(size: size), toHaveTrait: .italicFontMask)
    }

    public static func boldItalic(size: CGFloat) -> NSFont {
        if let f = NSFont(name: boldItalicName, size: size) {
            return f
        }
        return NSFontManager.shared.convert(bold(size: size), toHaveTrait: .italicFontMask)
    }

    public static func mono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        if weight >= .bold {
            return bold(size: size)
        } else if weight >= .semibold {
            return semiBold(size: size)
        } else if weight >= .medium {
            return medium(size: size)
        } else {
            return regular(size: size)
        }
    }

    /// Returns the exact single-character advance width for a monospace font.
    public static func cellAdvanceWidth(for font: NSFont) -> CGFloat {
        let mWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        if mWidth > 0 {
            return mWidth
        }
        let maxAdv = font.maximumAdvancement.width
        return maxAdv > 0 ? maxAdv : font.pointSize * 0.6
    }
}

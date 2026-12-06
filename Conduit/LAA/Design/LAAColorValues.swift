#if LAA_BUILD
import SwiftUI
#if canImport(LAATokens)
import LAATokens
#endif
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// Cross-platform values for surfaces that cannot use UIColor, such as Watch.
/// Keep these semantic values shared with the adaptive iPhone tokens.
enum LAAColorValues {
    #if canImport(LAATokens)
    // DESIGN.md ruleWarm, not exported by kit-v0.1.0.
    static let ruleWarm = LAARGB(0xB99B7A)
    #endif

    static let backgroundDark = 0x0F1B1C
    static let surfaceDark = 0x172627
    static let linkLight = 0x00585E
    static let linkDark = 0x75C3C3
    static let attentionDark = 0xD49AB6

    /// DeepSeek's issued whale color, shared by the model mark and Usage.
    static let deepSeekBrand = color(0x4D6BFE)

    /// Owner-selected Soap contractor backdrop glow tint (fallback before mascot image loads).
    static let soapGlow = color(0xDCCAAA)

    /// Provider mark ink and disc values (invariant across light/dark).
    static let modelGptDisc = color(0x212426)
    static let modelSol = color(0xFABA45)
    static let modelTerra = color(0x5CC79E)
    static let modelLuna = color(0xDBE0F2)
    static let modelAstra = color(0x9EB3FF)
    static let modelDeepSeekDisc = color(0xF7F9FF)
    static let modelGemini = color(0x5C85F7)
    static let modelGeminiDisc = color(0xEBF0FF)
    static let modelGrokDisc = color(0x0F0F12)
    static let modelGrokStroke = color(0xFFFFFF)

    static let uncensoredLight = 0xB91C50
    static let uncensoredDark = 0xFF5C93
    static let burstDiscHex = 0x0F141C
    static let burstRimDarkHex = 0xD1EBFF
    static let burstRimLightHex = 0x1A2433
    static let burstCoreWhiteHex = 0xFFFFFF
    static let burstIceTintHex = 0xC7EBFF

    static func color(_ rgb: Int) -> Color {
        Color(red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255)
    }

    #if canImport(UIKit) && !os(watchOS)
    static func dynamicUIColor(light: Int, dark: Int, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> UIColor {
        UIColor { traits in
            let darkMode = traits.userInterfaceStyle == .dark
            let hex = darkMode ? dark : light
            let alpha = darkMode ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha
            )
        }
    }
    #endif
}
#endif

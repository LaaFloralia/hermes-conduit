import SwiftUI
import Testing
@testable import LAATokens

struct PaletteTests {
    @Test(arguments: LAAThemeSets.all)
    func matchingSwitchesAppearanceAndKeepsTheme(_ theme: LAAThemeSet) {
        for increasedContrast in [false, true] {
            let light = LAAPalette(theme: theme, dark: false, increasedContrast: increasedContrast)
            let dark = light.matching(.dark)
            #expect(dark.isDark)
            #expect(dark.themeID == theme.id)
            #expect(dark.increasedContrast == increasedContrast)
            #expect(dark.raw == theme.colors(dark: true))
            #expect(dark.semantic == LAASemantic.dark)

            let back = dark.matching(.light)
            #expect(!back.isDark)
            #expect(back.themeID == theme.id)
            #expect(back.increasedContrast == increasedContrast)
            #expect(back.raw == theme.colors(dark: false))
            #expect(back.semantic == LAASemantic.light)
        }
    }

    @Test func matchingSameSchemeReturnsUnchanged() {
        let light = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: false, increasedContrast: true)
        #expect(light.matching(.light) == light)
        let dark = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: true, increasedContrast: false)
        #expect(dark.matching(.dark) == dark)
    }

    @Test func matchingKeepsANonDefaultTheme() {
        let id = LAAThemeSets.all.first { $0.id != LAAThemeSets.defaultID }?.id
        let theme = LAAThemeSets.set(id: id)
        let palette = LAAPalette(theme: theme, dark: false, increasedContrast: false)
        let dark = palette.matching(.dark)
        #expect(dark.themeID == theme.id)
        #expect(dark.isDark)
        #expect(dark.raw == theme.colors(dark: true))
    }

    /// A view that reads the default (Light) palette from the environment and resolves it for a
    /// Dark color scheme must land on the Dark palette with its contrast intact.
    @Test func defaultPaletteMatchingDarkResolvesDarkAndKeepsContrast() {
        let dark = LAAPalette().matching(.dark)
        #expect(dark.isDark)
        #expect(dark.raw.text.contrast(with: dark.raw.bg) >= 7)
        #expect(dark.raw.textMuted.contrast(with: dark.raw.bg) >= 4.5)
        #expect(dark.raw.onAccent.contrast(with: dark.raw.accentFill) >= 4.5)
    }
}

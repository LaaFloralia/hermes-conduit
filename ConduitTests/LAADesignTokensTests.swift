#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import Security
import XCTest
@testable import Conduit

final class LAADesignTokensTests: XCTestCase {
    private var previousThemeID: String?

    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        previousThemeID = LAASelectedTheme.shared.themeID
        LAASelectedTheme.shared.apply(LAAThemeSets.defaultID)
    }

    @MainActor
    override func tearDown() async throws {
        if let previousThemeID {
            LAASelectedTheme.shared.apply(previousThemeID)
        }
        try await super.tearDown()
    }

    private func components(_ color: Color, style: UIUserInterfaceStyle,
                            contrast: UIAccessibilityContrast = .normal) -> [Double] {
        let traits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: style),
            UITraitCollection(accessibilityContrast: contrast)
        ])
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(alpha, 1, accuracy: 0.001)
        return [Double(red), Double(green), Double(blue)]
    }

    private func hex(_ color: Color, style: UIUserInterfaceStyle) -> Int {
        let values = components(color, style: style).map { Int(($0 * 255).rounded()) }
        return (values[0] << 16) | (values[1] << 8) | values[2]
    }

    private func contrast(_ foreground: Color, _ background: Color, style: UIUserInterfaceStyle,
                          accessibility: UIAccessibilityContrast = .normal) -> Double {
        func luminance(_ color: Color) -> Double {
            let channels = components(color, style: style, contrast: accessibility).map {
                $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
        }
        let values = [luminance(foreground), luminance(background)].sorted()
        return (values[1] + 0.05) / (values[0] + 0.05)
    }

    func testSemanticColorsResolveToTheDesignValues() {
        let roles: [(String, Color, Int, Int)] = [
            ("background", LAAColor.background, 0xF6F2E9, 0x0F1B1C),
            ("surface", LAAColor.surface, 0xFFFDF8, 0x172627),
            ("subtleSurface", LAAColor.subtleSurface, 0xEBE6DC, 0x243638),
            ("text", LAAColor.text, 0x213536, 0xECE7DC),
            ("secondaryText", LAAColor.secondaryText, 0x596968, 0xA8B7B4),
            ("link", LAAColor.link, 0x00585E, 0x75C3C3),
            ("separator", LAAColor.separator, 0xD7D5CC, 0x385052),
            ("selectionFill", LAAColor.selectionFill, 0xDFEAE5, 0x294844),
            ("ownBubble", LAAColor.ownBubble, 0x00585E, 0x1E6B70),
            ("ownBubbleText", LAAColor.ownBubbleText, 0xF6F2E9, 0xF6F2E9),
            ("filledButton", LAAColor.filledButton, 0x00585E, 0x1E6B70),
            ("filledButtonText", LAAColor.filledButtonText, 0xF6F2E9, 0xF6F2E9),
            ("filledControl", LAAColor.filledControl, 0x00585E, 0x1E6B70),
            ("filledControlText", LAAColor.filledControlText, 0xF6F2E9, 0xF6F2E9),
            ("attention", LAAColor.attention, 0x6C244C, 0xD49AB6),
            ("decorativeTan", LAAColor.decorativeTan, 0xB99B7A, 0xB99B7A),
            ("ivory", LAAColor.ivory, 0xF6F2E9, 0xF6F2E9),
            ("rimLight", LAAColor.rimLight, 0xB99B7A, 0xFFFDF8)
        ]
        for (name, color, light, dark) in roles {
            XCTAssertEqual(hex(color, style: .light), light, "\(name) light")
            XCTAssertEqual(hex(color, style: .dark), dark, "\(name) dark")
        }
    }

    func testSystemAccentMatchesTheLinkTokenInBothAppearancesAndContrasts() throws {
        let accent = try XCTUnwrap(UIColor(named: "LAAAccent", in: Bundle.main, compatibleWith: nil))
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let asset = components(Color(uiColor: accent), style: style, contrast: contrast)
                let token = components(LAAColor.link, style: style, contrast: contrast)
                for (assetChannel, tokenChannel) in zip(asset, token) {
                    XCTAssertEqual(assetChannel, tokenChannel, accuracy: 0.001)
                }
            }
        }
    }

    func testTextAndFilledControlsMeetContrastInBothAppearances() {
        let pairs: [(String, Color, Color, Double)] = [
            ("text/background", LAAColor.text, LAAColor.background, 7),
            ("text/surface", LAAColor.text, LAAColor.surface, 7),
            ("secondary/background", LAAColor.secondaryText, LAAColor.background, 4.5),
            ("secondary/surface", LAAColor.secondaryText, LAAColor.surface, 4.5),
            ("link/background", LAAColor.link, LAAColor.background, 4.5),
            ("own bubble", LAAColor.ownBubbleText, LAAColor.ownBubble, 4.5),
            ("filled button", LAAColor.filledButtonText, LAAColor.filledButton, 4.5),
            ("filled control", LAAColor.filledControlText, LAAColor.filledControl, 4.5)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            // The kit keeps foreground roles in high contrast; edges use text ink.
            for accessibility in [UIAccessibilityContrast.normal, .high] {
                for (name, foreground, background, minimum) in pairs {
                    XCTAssertGreaterThanOrEqual(contrast(foreground, background, style: style, accessibility: accessibility),
                                                minimum, "\(name) \(style) \(accessibility)")
                }
            }
            XCTAssertEqual(components(LAAColor.separator, style: style, contrast: .high),
                           components(LAAColor.text, style: style, contrast: .high), "high-contrast edge \(style)")
            XCTAssertGreaterThan(contrast(LAAColor.separator, LAAColor.background, style: style, accessibility: .high),
                                 contrast(LAAColor.separator, LAAColor.background, style: style), "separator \(style)")
        }
        XCTAssertEqual(contrast(LAAColor.text, LAAColor.background, style: .light), 11.55, accuracy: 0.01)
        XCTAssertEqual(contrast(LAAColor.text, LAAColor.background, style: .dark), 14.27, accuracy: 0.01)
        XCTAssertEqual(contrast(LAAColor.filledControlText, LAAColor.filledControl, style: .light), 7.35, accuracy: 0.01)
        XCTAssertEqual(contrast(LAAColor.filledControlText, LAAColor.filledControl, style: .dark), 5.54, accuracy: 0.01)
    }

    func testModelDisplayHidesRoutesAndKeepsKnownNames() {
        XCTAssertEqual(LAAModelDisplay.name("[\"opencode-go\",\"deepseek-v4.1-flash\"]"), "DeepSeek V4.1 Flash")
        XCTAssertEqual(LAAModelDisplay.name("anthropic/claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(LAAModelDisplay.name("gpt-6.1-sol"), "GPT-6.1 Sol")
        XCTAssertEqual(LAAModelDisplay.name("[\"openai\",\"gpt-6.1-sol\"]", label: "gpt-6.1-sol"), "GPT-6.1 Sol")
        XCTAssertEqual(LAAModelDisplay.name("private/model", label: "Human name"), "Human name")
        XCTAssertEqual(LAAModelDisplay.name("/Users/example/private"), "Other Models")
        XCTAssertEqual(LAAModelDisplay.reasoning("xhigh"), "XHigh")
    }

    func testSpacingAndRadiusValues() {
        XCTAssertEqual([LAASpacing.x1, LAASpacing.x2, LAASpacing.x3, LAASpacing.x4, LAASpacing.x6, LAASpacing.x8], [4, 8, 12, 16, 24, 32])
        XCTAssertEqual([Conduit.LAARadius.card, Conduit.LAARadius.bubble, Conduit.LAARadius.selectionChip, Conduit.LAARadius.photo, Conduit.LAARadius.control], [16, 18, 16, 24, 28])
        #if targetEnvironment(macCatalyst)
        let canvasSpacing: [CGFloat] = [24, 24, 32, 28]
        let canvasType: [CGFloat] = [14, 13, 12]
        #else
        let canvasSpacing: [CGFloat] = [16, 16, 44, 44]
        let canvasType: [CGFloat] = [16, 13, 12]
        #endif
        let actualSpacing = [LAASpacing.horizontal, LAASpacing.compactHorizontal, LAASpacing.minimumRowHeight, LAASpacing.minimumTouchTarget]
        let actualType = [LAAType.bodySize, LAAType.secondarySize, LAAType.sectionSize]
        XCTAssertEqual(LAASpacing.section, 32)
        for (actual, expected) in zip(actualSpacing + actualType, canvasSpacing + canvasType) {
            XCTAssertEqual(actual / LAAType.platformScale, expected, accuracy: 0.001)
        }
    }

    func testControlAndIconTokenRatios() {
        let controls: [(String, LAAControlSize)] = [
            ("iphone.primary", LAAControl.IPhone.primary),
            ("iphone.secondary", LAAControl.IPhone.secondary),
            ("iphone.compact", LAAControl.IPhone.compact),
            ("mac.primary", LAAControl.Mac.primary),
            ("mac.secondary", LAAControl.Mac.secondary)
        ]
        for (name, size) in controls {
            XCTAssertLessThanOrEqual(size.height / size.label, LAAControl.heightToLabelMax, name)
        }
        let iconButtons: [(String, LAAIconButtonSize)] = [
            ("iphone.iconButton", LAAControl.IPhone.iconButton),
            ("iphone.iconButtonCompact", LAAControl.IPhone.iconButtonCompact),
            ("mac.iconButton", LAAControl.Mac.iconButton)
        ]
        for (name, size) in iconButtons {
            XCTAssertLessThanOrEqual(size.icon / size.visual, 0.6, name)
        }
        XCTAssertEqual(LAAControl.IPhone.hitArea, 44)
        XCTAssertEqual(LAAControl.Mac.hitArea, 28)
        XCTAssertEqual(LAAGlassActionButton.touch, LAASpacing.minimumTouchTarget, accuracy: 0.001)
        XCTAssertEqual(LAAGlassActionButton.size, LAAType.iconButton.visual * LAAType.platformScale, accuracy: 0.001)
    }

    func testChromeButtonClusterSpacingAndProportionalBadgeAnchor() {
        let metrics = LAAButtonMetrics.chromeIcon
        XCTAssertGreaterThanOrEqual(LAAButtonMetrics.clusterSpacing, 0)
        // Visual gap between adjacent glass circles is consistently 8 pt (native) on both iPhone and Mac.
        let visualGap = (LAAButtonMetrics.chromeSurfaceHit - metrics.visual) + LAAButtonMetrics.clusterSpacing
        XCTAssertEqual(visualGap / LAAType.platformScale, LAASpace.s8, accuracy: 0.001)
        // Top-right badge anchor keeps clip-safe ~47% X / ~47% Y proportions across 36 pt (iPhone) and 28 pt (Mac) circles.
        XCTAssertEqual(LAAButtonMetrics.badgeTrailingInset / metrics.visual, 0.47, accuracy: 0.02)
        XCTAssertEqual(LAAButtonMetrics.badgeTopInset / metrics.visual, 0.47, accuracy: 0.02)
    }

    @MainActor
    func testPhoneCapsulesKeepIntrinsicWidthsFullTargetsAndOneVisualGapWhenWrapped() throws {
        #if !targetEnvironment(macCatalyst)
        let hit = LAAButtonMetrics.chromeSurfaceHit
        let gap = LAAWrapRow.capsuleLineSpacing
        XCTAssertEqual(hit, 44, accuracy: 0.001)
        XCTAssertEqual(hit - LAAButtonMetrics.chromeIcon.visual + gap, LAASpace.s8, accuracy: 0.001)
        let fast = LAAChatFastCapsule(display: .init(speed: .fast, choices: [.normal, .fast], lock: nil),
                                     identifier: "test.fast") { _ in }
        let row = LAAWrapRow(lineSpacing: gap) { fast; fast }
        let renderer = ImageRenderer(content: row.environment(\.dynamicTypeSize, .large))
        renderer.scale = 1
        renderer.proposedSize = .init(width: 120, height: nil)
        let wrapped = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(wrapped.height, Int(hit * 2 + gap))
        XCTAssertLessThan(wrapped.width, 120)
        renderer.proposedSize = .init(width: 358, height: nil)
        let single = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(single.height, Int(hit))
        XCTAssertLessThan(single.width, 358)
        let model = LAAModelEffortPickers(model: "gpt-6.3-astra", provider: "openai", effort: "high",
                                          identifier: "test.pickers") { Text("Model") } effortMenu: { Text("Effort") }
        let pair = ImageRenderer(content: model.environment(\.dynamicTypeSize, .large))
        pair.scale = 1
        XCTAssertEqual(try XCTUnwrap(pair.cgImage).height, Int(hit))
        #endif
    }

    func testCanonicalNotificationBadgeFormattingAndThemeRowBudget() {
        XCTAssertNil(LAANotificationBadge.label(for: 0))
        XCTAssertEqual(LAANotificationBadge.label(for: 1), "1")
        XCTAssertEqual(LAANotificationBadge.label(for: 99), "99")
        XCTAssertEqual(LAANotificationBadge.label(for: 100), "99+")
        XCTAssertEqual(LAASettingsCardThemeRow.swatchHitWidth * Double(LAAThemeSets.all.count), 140, accuracy: 0.001)
    }

    func testGlassMotionAlignsWithTokensAndCollapsesUnderReduceMotion() {
        XCTAssertEqual(LAAGlassMotion.snappy, LAAGlassMotion.SpringSpec(LAAMotionToken.snappy))
        XCTAssertEqual(LAAGlassMotion.snappy.response, LAAMotionToken.snappy.response, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.snappy.damping, LAAMotionToken.snappy.damping, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.snappy.response, 0.28, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.snappy.damping, 0.86, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.soft, LAAGlassMotion.SpringSpec(LAAMotionToken.soft))
        XCTAssertEqual(LAAGlassMotion.soft.response, 0.42, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.soft.damping, 0.82, accuracy: 0.0001)
        // Press, bar and week read the kit's shared interaction springs (simulated, owner-adopted
        // 2026-12-22: response 0.22 / 0.34 / 0.44, damping 0.85), the same source as the tab bar.
        XCTAssertEqual(LAAGlassMotion.tactilePress, LAAGlassMotion.SpringSpec(LAAInteractionMotion.button))
        XCTAssertEqual(LAAGlassMotion.tactilePress.response, 0.22, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.tactilePress.damping, 0.85, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.bar, LAAGlassMotion.SpringSpec(LAAInteractionMotion.bar))
        XCTAssertEqual(LAAGlassMotion.bar.response, 0.34, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.bar.damping, 0.85, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.week, LAAGlassMotion.SpringSpec(LAAInteractionMotion.week))
        XCTAssertEqual(LAAGlassMotion.week.response, 0.44, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.week.damping, 0.85, accuracy: 0.0001)
        XCTAssertEqual(LAAGlassMotion.spec(for: .tactilePress), LAAGlassMotion.tactilePress)
        XCTAssertEqual(LAAGlassMotion.spec(for: .bar), LAAGlassMotion.bar)
        XCTAssertEqual(LAAGlassMotion.spec(for: .week), LAAGlassMotion.week)

        for preset in [LAAGlassMotion.Preset.snappy, .soft, .tactilePress, .bar, .week] {
            let spec = LAAGlassMotion.spec(for: preset)
            XCTAssertEqual(LAAGlassMotion.spring(preset, reduceMotion: false),
                           .spring(response: spec.response, dampingFraction: spec.damping))
            XCTAssertNil(LAAGlassMotion.spring(preset, reduceMotion: true))
            // Reduce Motion: no spring travel. The cross-fade variant is a 150 ms fade only.
            XCTAssertEqual(LAAInteractionMotion.reducedCrossFadeDuration, 0.15, accuracy: 0.0001)
            XCTAssertEqual(LAAGlassMotion.crossFade(preset, reduceMotion: false),
                           LAAGlassMotion.spring(preset, reduceMotion: false))
            XCTAssertEqual(LAAGlassMotion.crossFade(preset, reduceMotion: true),
                           .easeInOut(duration: LAAInteractionMotion.reducedCrossFadeDuration))
        }
        for role in LAAInteractionMotion.Role.allCases {
            XCTAssertNil(LAAInteractionMotion.animation(role, reduceMotion: true))
            XCTAssertEqual(LAAInteractionMotion.animation(role, reduceMotion: true, reduced: .crossFade),
                           .easeInOut(duration: LAAInteractionMotion.reducedCrossFadeDuration))
        }
        XCTAssertNotNil(LAAGlassMotion.follow(reduceMotion: false))
        XCTAssertNil(LAAGlassMotion.follow(reduceMotion: true))
        XCTAssertEqual(LAAGlassMotion.perform(.snappy, reduceMotion: false) { 7 }, 7)
        XCTAssertEqual(LAAGlassMotion.perform(.snappy, reduceMotion: true) { 9 }, 9)
    }

    func testGlassTravelingLensSlotIndexAndRubberBandClampingMath() {
        let count = 4
        let itemWidth: CGFloat = 60
        let inset: CGFloat = 4

        XCTAssertEqual(LAAGlassTravelingLens.index(atX: -20, count: count, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 3.9, count: count, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 4, count: count, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 63.9, count: count, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 64, count: count, itemWidth: itemWidth, inset: inset), 1)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 124, count: count, itemWidth: itemWidth, inset: inset), 2)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 184, count: count, itemWidth: itemWidth, inset: inset), 3)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 420, count: count, itemWidth: itemWidth, inset: inset), 3)

        // Degenerate / non-finite bounds fail safe to slot 0.
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 50, count: 0, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: 50, count: count, itemWidth: 0, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: .nan, count: count, itemWidth: itemWidth, inset: inset), 0)
        XCTAssertEqual(LAAGlassTravelingLens.index(atX: .infinity, count: count, itemWidth: itemWidth, inset: inset), 0)

        let low = LAAGlassTravelingLens.centerX(ofIndex: 0, itemWidth: itemWidth, inset: inset)
        let high = LAAGlassTravelingLens.centerX(ofIndex: count - 1, itemWidth: itemWidth, inset: inset)
        XCTAssertEqual(low, 34, accuracy: 0.001)
        XCTAssertEqual(high, 214, accuracy: 0.001)

        // Linear tracking inside [low, high].
        XCTAssertEqual(LAAGlassTravelingLens.clampedCenterX(low, count: count, itemWidth: itemWidth, inset: inset), low, accuracy: 0.001)
        XCTAssertEqual(LAAGlassTravelingLens.clampedCenterX(120, count: count, itemWidth: itemWidth, inset: inset), 120, accuracy: 0.001)
        XCTAssertEqual(LAAGlassTravelingLens.clampedCenterX(high, count: count, itemWidth: itemWidth, inset: inset), high, accuracy: 0.001)

        // Asymptotic rubber-banding beyond ends (bounded by edgeGiveFraction * itemWidth = 15 pt).
        let maxGive = itemWidth * LAAGlassTravelingLens.edgeGiveFraction
        let leftMild = LAAGlassTravelingLens.clampedCenterX(low - 10, count: count, itemWidth: itemWidth, inset: inset)
        let leftHard = LAAGlassTravelingLens.clampedCenterX(low - 1000, count: count, itemWidth: itemWidth, inset: inset)
        XCTAssertLessThan(leftMild, low)
        XCTAssertLessThan(leftHard, leftMild)
        XCTAssertGreaterThan(leftHard, low - maxGive)

        let rightMild = LAAGlassTravelingLens.clampedCenterX(high + 10, count: count, itemWidth: itemWidth, inset: inset)
        let rightHard = LAAGlassTravelingLens.clampedCenterX(high + 1000, count: count, itemWidth: itemWidth, inset: inset)
        XCTAssertGreaterThan(rightMild, high)
        XCTAssertGreaterThan(rightHard, rightMild)
        XCTAssertLessThan(rightHard, high + maxGive)

        // Non-finite X clamps safely to first slot center.
        XCTAssertEqual(LAAGlassTravelingLens.clampedCenterX(.nan, count: count, itemWidth: itemWidth, inset: inset), low, accuracy: 0.001)
        XCTAssertEqual(LAAGlassTravelingLens.clampedCenterX(.infinity, count: count, itemWidth: itemWidth, inset: inset), low, accuracy: 0.001)

        // Lifted lens & switch thumb swell invariants.
        XCTAssertEqual(LAAGlassTravelingLens.liftedScale, 1.04, accuracy: 0.0001)
        XCTAssertEqual(LAALiquidGlassToggleStyle.pressedThumbScale, 1.12, accuracy: 0.0001)
    }

    func testChromeButtonMetricsDocPlusInvariants() {
        let metrics = LAAButtonMetrics.chromeIcon
        XCTAssertEqual(metrics.hit, LAASpacing.minimumTouchTarget, accuracy: 0.001)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(metrics.visual / LAAType.platformScale, 28, accuracy: 0.001)
        XCTAssertEqual(metrics.glyph / LAAType.platformScale, 16, accuracy: 0.001)
        XCTAssertEqual(LAAButtonMetrics.chromeSurfaceHit / LAAType.platformScale, 28, accuracy: 0.001)
        XCTAssertEqual(LAAButtonMetrics.chromeSurfaceHit, metrics.visual, accuracy: 0.001)
        #else
        XCTAssertEqual(metrics.visual, 36, accuracy: 0.001)
        XCTAssertEqual(metrics.glyph, 20, accuracy: 0.001)
        XCTAssertEqual(metrics.hit, 44, accuracy: 0.001)
        XCTAssertEqual(LAAButtonMetrics.chromeSurfaceHit, 44, accuracy: 0.001)
        #endif
        XCTAssertGreaterThan(LAAButtonMetrics.dotDiameter, 0)
        XCTAssertGreaterThan(LAAButtonMetrics.dotCenterInset, 0)
    }

    func testMotionActionResolverCoversAllFourteenDynamicActionKinds() {
        let icons: [(LAAIcon, LAAMotionActionKind)] = [
            (.call, .call), (.search, .search), (.new, .new), (.refresh, .refresh),
            (.close, .close), (.filter, .filter), (.settings, .settings),
            (.favorite, .favorite), (.lock, .lock), (.share, .share),
            (.back, .back), (.send, .send)
        ]
        var resolved = Set<String>()
        for (icon, expected) in icons {
            let spec = LAAMotionActionSpec.resolve(icon: icon, systemName: "")
            XCTAssertEqual(spec?.kind, expected, "\(icon)")
            if let kind = spec?.kind { resolved.insert(kind.rawValue) }
        }
        // `fast` and `next` have no LAAIcon case; they resolve from their exact SF names.
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "bolt")?.kind, .fast)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "bolt.fill")?.kind, .fast)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "chevron.right")?.kind, .next)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "chevron.forward")?.kind, .next)
        resolved.formUnion([LAAMotionActionKind.fast.rawValue, LAAMotionActionKind.next.rawValue])
        XCTAssertEqual(LAAMotionActionKind.allCases.count, 14)
        XCTAssertEqual(resolved, Set(LAAMotionActionKind.allCases.map(\.rawValue)))
        // Named dynamic glyphs resolve from SF names too; send claims arrow.up only in send context.
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "xmark")?.kind, .close)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.clockwise")?.kind, .refresh)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "paperplane")?.kind, .send)
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.up"))
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.up", sendContext: true)?.kind, .send)
        // Explicit enum wins; unknown and substring names do not resolve.
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: .brain, systemName: "bolt"))
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.clockwise.extra"))
    }
}

final class LAATabModelTests: XCTestCase {
    func testProductBrandChangesOnlyDisplayCopy() {
        XCTAssertEqual(LAAProductBrand.display("Hermes Conduit"), "LAA")
        XCTAssertEqual(LAAProductBrand.display("Conduit-chan"), "Monet")
        XCTAssertEqual(LAAProductBrand.display("Conduit plugin"), "LAA plugin")
        XCTAssertEqual(LAAProductBrand.display("Conduit · conduit://widget"), "LAA · conduit://widget")
    }

    func testJapaneseOperationsAndEnglishStructureNames() {
        XCTAssertEqual(LAACopy.pairingTitle, "Connect to Mac")
        XCTAssertEqual(LAACopy.pairingAddress, "Address")
        XCTAssertEqual(LAACopy.pairingCode, "Pairing Code")
        XCTAssertEqual(LAACopy.pairingConnect, "Connect")
        XCTAssertEqual([LAACopy.call, LAACopy.callMute, LAACopy.callUnmute, LAACopy.callSpeaker,
                        LAACopy.callChat, LAACopy.callEnd, LAACopy.callAudioRoute],
                       ["Call", "Mute", "Unmute", "Speaker", "Chat", "End", "Audio Output"])
        XCTAssertEqual(LAACopy.bridgeNotPairedBody, "Macに接続してください")
    }

    /// Doc, Drive and Astrantia share one connection notice: the link's
    /// status picks the text, a Keychain read error offers a re-read instead
    /// of a pairing, and the pairing button always reads `Connect to Mac`.
    func testBridgeConnectPromptFollowsTheLinkStatus() {
        typealias Prompt = LAABridgeConnectPromptContent
        let unpaired = Prompt.make(status: .unpaired)
        XCTAssertEqual(unpaired, Prompt(message: "Macに接続してください", action: .pair, buttonTitle: "Connect to Mac"))
        XCTAssertEqual(Prompt.make(status: .revoked),
                       Prompt(message: LAABridgeError.revoked.japaneseText, action: .pair, buttonTitle: "Connect to Mac"))
        XCTAssertEqual(Prompt.make(status: .unauthorized).action, .pair)
        XCTAssertNotEqual(Prompt.make(status: .unauthorized).message, LAACopy.bridgeNotPairedBody)
        XCTAssertEqual(Prompt.make(status: .keychainError),
                       Prompt(message: LAABridgeError.keychain.japaneseText, action: .retryCredentials, buttonTitle: "もう一度読み込む"))
        // Astrantia's permission text applies only to a paired device.
        let permission = "この端末にはAstrantiaの権限がありません。"
        XCTAssertEqual(Prompt.make(status: .paired, permissionMessage: permission).message, permission)
        XCTAssertEqual(Prompt.make(status: .revoked, permissionMessage: permission).message, LAABridgeError.revoked.japaneseText)
        XCTAssertEqual(Prompt.make(status: .keychainError, permissionMessage: permission).action, .retryCredentials)
    }

    func testBuiltAppHasHortensiaNameAndPermissionCopy() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Hortensia")
        let microphone = try XCTUnwrap(info["NSMicrophoneUsageDescription"] as? String)
        XCTAssertFalse(microphone.contains("Conduit"))
        XCTAssertTrue(microphone.contains("voice conversations and foreground wake phrases"))
        let englishURL = try XCTUnwrap(Bundle.main.url(forResource: "en", withExtension: "lproj"))
        let english = try XCTUnwrap(Bundle(url: englishURL))
        XCTAssertEqual(english.localizedString(forKey: "Open Conduit", value: nil, table: nil), "Open LAA")
    }

    func testDisplayOrderNamesSymbolsAndPersistentIdentifiers() {
        XCTAssertEqual(LAATab.destinations.map(\.rawValue), ["chats", "work", "today", "focus", "studio"])
        XCTAssertEqual(LAATab.destinations.map(\.title), ["Chat", "Work", "Plan", "Focus", "Astrantia"])
        XCTAssertEqual(LAATab.destinations.map(\.symbol), ["bubble.left.and.bubble.right", "list.bullet", "calendar", "star", "sparkles.rectangle.stack"])
        XCTAssertLessThanOrEqual(LAATab.destinations.count, LAATabBarToken.maxTabs)
        XCTAssertFalse(LAATab.destinations.contains(.brain))
        XCTAssertEqual(LAATab(rawValue: "focus"), .focus)
        XCTAssertEqual(LAATab(rawValue: "source"), .source)
        XCTAssertEqual(LAATab(rawValue: "brain"), .brain)
        XCTAssertNil(LAATab(rawValue: "assets"))
        XCTAssertEqual(LAACopy.settings, "Settings")
    }

    func testCallVisibilityFollowsTheVisibleEmployeeScreen() {
        XCTAssertFalse(LAATabBarVisibility.isCovered(legacyCallPresented: false, employeeCallActive: false, employeeCallPresented: false))
        XCTAssertTrue(LAATabBarVisibility.isCovered(legacyCallPresented: true, employeeCallActive: false, employeeCallPresented: false))
        XCTAssertTrue(LAATabBarVisibility.isCovered(legacyCallPresented: true, employeeCallActive: true, employeeCallPresented: true))
        // Employee voice flags stay active after Chat minimises its call screen.
        XCTAssertFalse(LAATabBarVisibility.isCovered(legacyCallPresented: true, employeeCallActive: true, employeeCallPresented: false))
    }

    /// BUS-360: a Work detail that never ran onDisappear must not hide the bar in the other tabs.
    @MainActor
    func testTabBarHidersOnlyHideTheirOwnTab() {
        let visibility = LAATabBarVisibility()
        let detail = UUID(), unscoped = UUID()
        visibility.hide(detail, scope: .work)
        XCTAssertTrue(visibility.isHidden(for: .work))
        XCTAssertFalse(visibility.isHidden(for: .chats))
        XCTAssertFalse(visibility.isHidden(for: .today))
        visibility.hide(unscoped)
        XCTAssertTrue(visibility.isHidden(for: .chats))
        visibility.show(unscoped)
        visibility.show(detail)
        XCTAssertFalse(visibility.isHidden(for: .work))
    }

    /// Pushing a nested Work detail (e.g. LAAWorkRequirementDetail from LAAWorkProjectHome)
    /// must keep the floating glass tab bar hidden when the parent's onDisappear releases its token.
    @MainActor
    func testTabBarStaysHiddenAcrossNestedWorkDetailPush() {
        let visibility = LAATabBarVisibility()
        let projectHome = UUID(), requirementDetail = UUID()
        visibility.hide(projectHome, scope: .work)
        XCTAssertTrue(visibility.isHidden(for: .work))
        visibility.hide(requirementDetail, scope: .work)
        visibility.show(projectHome)
        XCTAssertTrue(visibility.isHidden(for: .work))
        XCTAssertFalse(visibility.isHidden(for: .chats))
        visibility.show(requirementDetail)
        XCTAssertFalse(visibility.isHidden(for: .work))
    }
}
/// Opt-in cleanup for the dedicated live-Bridge simulator only.
final class LAABridgeSimulatorCleanupTests: XCTestCase {
    @MainActor
    func testVerifyOnlyTheExpectedSimulatorCredential() async throws {
        guard let expected = ProcessInfo.processInfo.environment["LAA_REAL_BRIDGE_DEVICE_ID"],
              !expected.isEmpty else {
            throw XCTSkip("Live Bridge verification requires the dedicated simulator device ID.")
        }
        let session = LAABridgeSession()
        XCTAssertEqual(session.deviceID, expected)
        try await session.verify()
        XCTAssertEqual(session.status, .paired)
    }

    func testRemoveOnlyTheExpectedSimulatorCredential() throws {
        guard let expected = ProcessInfo.processInfo.environment["LAA_REAL_BRIDGE_DEVICE_ID"],
              !expected.isEmpty else {
            throw XCTSkip("Live Bridge cleanup requires the dedicated simulator device ID.")
        }
        let credential = try LAABridgeKeychain().read()
        guard credential?.deviceID == expected else {
            XCTFail("The simulator credential did not match the test device; nothing was removed.")
            return
        }
        for service in [LAABridgeKeychain.currentService, LAABridgeKeychain.legacyService] {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service,
                                        kSecAttrAccount as String: "device"]
            XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary)))
        }
        XCTAssertNil(try LAABridgeKeychain().read())
    }
}
#endif

#if LAA_BUILD
import SwiftUI
import UIKit

/// Which face a model gets: its provider's own mark (owner, 2026-11-13: the
/// official icons). Claude's Spark and OpenAI's Blossom are drawn as their
/// makers issue them, never recoloured, reshaped or turned; what tells one
/// model from another is its name and its capsule's finish (LAAModelRank),
/// not the mark. Until OpenAI's mark is in the asset
/// catalogue, GPT keeps the celestial symbol of its name (Sol the sun, Terra
/// the earth, Luna the moon, Astra a star). Rendering only: the identifiers
/// are not changed.
enum LAAModelFace: Equatable {
    case claude
    case gpt(LAAModelFace.Body)
    case deepSeek
    /// Cognition's own models (SWE-2.1, SWE-2), shown with the Devin mark (D-37).
    case devin
    case gemini
    case grok
    case unknown

    enum Body: Equatable { case sol, terra, luna, astra, other }

    static func face(model: String?, provider: String?) -> LAAModelFace {
        let raw = (model ?? "").lowercased()
        let provider = (provider ?? "").lowercased()
        // Identify third-party models on shared harnesses (e.g. Antigravity 3p Claude/GPT-OSS) before provider fallback.
        if raw.contains("deepseek") { return .deepSeek }
        if raw.hasPrefix("swe-") || raw.contains("\"swe-") { return .devin }
        if raw.contains("gemini") { return .gemini }
        if raw.contains("grok") { return .grok }
        if raw.contains("claude") || ["opus", "sonnet", "haiku", "mythos", "fable"].contains(where: raw.contains) {
            return .claude
        }
        if raw.contains("gpt") || raw.hasPrefix("openai-api:") {
            if raw.contains("sol") { return .gpt(.sol) }
            if raw.contains("terra") { return .gpt(.terra) }
            if raw.contains("luna") { return .gpt(.luna) }
            if raw.contains("astra") { return .gpt(.astra) }
            return .gpt(.other)
        }
        if ["dsh", "dsh-refuseless", "deepseek"].contains(provider) { return .deepSeek }
        if ["gemini", "antigravity", "antigravity-pro", "pi-gemini-api", "pi-google"].contains(provider) { return .gemini }
        if provider == "grok" { return .grok }
        if ["claude", "claude-api", "pi-claude-api"].contains(provider) { return .claude }
        if ["codex", "openai", "hermes-openai-api"].contains(provider) { return .gpt(.other) }
        return .unknown
    }

    /// The provider alone ("Claude"), for a model whose exact name is unknown.
    var providerName: String? {
        switch self {
        case .claude: "Claude"
        case .gpt: "GPT"
        case .deepSeek: "DeepSeek"
        case .devin: "Devin"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .unknown: nil
        }
    }
}

/// The model's round face beside its name, in Work's transcript, the session
/// heading and the model capsule: the provider's official mark on a plain
/// disc, with room around it. No gradient or shadow; an unknown model keeps
/// the neutral sparkle.
struct LAAModelMark: View {
    let model: String?
    let provider: String?
    var size: CGFloat = LAASender.avatarSize
    private var face: LAAModelFace { .face(model: model, provider: provider) }

    var body: some View {
        Group {
            switch face {
            case .claude: claude
            case .gpt(let body): gpt(body)
            case .deepSeek: deepSeek
            case .devin: devin
            case .gemini: gemini
            case .grok: grok
            case .unknown where model?.lowercased() == "dots" || provider == "dots": LAADotsAvatar(size: size)
            case .unknown: LAAAgentPlaceholderAvatar(size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Claude: Anthropic's Spark in its own Clay, as issued
    /// (`LAAClaudeMark`, original rendering), on a paper disc with a fifth of
    /// the disc clear on every side.
    private var claude: some View {
        Image("LAAClaudeMark")
            .renderingMode(.original)
            .resizable().scaledToFit()
            .frame(width: size * 0.6, height: size * 0.6)
            .frame(width: size, height: size)
            .background(LAAColor.ivory, in: Circle())
            .overlay { Circle().strokeBorder(LAAColor.separator, lineWidth: 0.5) }
    }

    /// GPT: OpenAI's Blossom as issued (`LAAOpenAIMark`: black, with a white
    /// dark appearance) on a neutral disc, once it is in the catalogue;
    /// until then the graphite disc and the body its name is named after.
    @ViewBuilder private func gpt(_ body: LAAModelFace.Body) -> some View {
        if LAAModelMark.hasOpenAIMark {
            Image("LAAOpenAIMark")
                .renderingMode(.original)
                .resizable().scaledToFit()
                .frame(width: size * 0.6, height: size * 0.6)
                .frame(width: size, height: size)
                .background(LAAColor.subtleSurface, in: Circle())
        } else {
            celestial(body)
        }
    }

    static let hasOpenAIMark = UIImage(named: "LAAOpenAIMark") != nil

    private func celestial(_ body: LAAModelFace.Body) -> some View {
        let glyph: (String, Color, CGFloat) = switch body {
        case .sol: ("sun.max.fill", LAAModelInk.sol, 0.56)
        case .terra: ("globe.asia.australia.fill", LAAModelInk.terra, 0.56)
        case .luna: ("moon.fill", LAAModelInk.luna, 0.5)
        case .astra: ("star.fill", LAAModelInk.astra, 0.5)
        case .other: ("circle.hexagongrid.fill", LAAModelInk.luna, 0.5)
        }
        return symbol(glyph.0, ink: glyph.1, disc: LAAModelInk.gptDisc, scale: glyph.2)
    }

    /// DeepSeek: its own whale, the vector from deepseek.com's header as it
    /// is (owner, 2026-11-12: not a fish), in DeepSeek's blue on a near-white
    /// disc in both light and dark, as DeepSeek shows it.
    private var deepSeek: some View {
        Image("LAADeepSeekMark")
            .renderingMode(.template)
            .resizable().scaledToFit()
            .foregroundStyle(LAAColorValues.deepSeekBrand)
            .frame(width: size * 0.7, height: size * 0.7)
            .frame(width: size, height: size)
            .background(LAAModelInk.deepSeekDisc, in: Circle())
            .overlay { Circle().strokeBorder(LAAColorValues.deepSeekBrand.opacity(0.16), lineWidth: 0.5) }
    }

    /// Devin: Cognition's Devin symbol as issued (`LAADevinMark`, the brand
    /// kit's dark mark with its light variant in dark appearance) on the
    /// neutral disc.
    private var devin: some View {
        Image("LAADevinMark")
            .renderingMode(.original)
            .resizable().scaledToFit()
            .frame(width: size * 0.56, height: size * 0.56)
            .frame(width: size, height: size)
            .background(LAAColor.subtleSurface, in: Circle())
    }

    /// Google Gemini: Google's official 4-colour sparkle (`LAAGeminiMark`)
    /// on a clean light disc so it stays crisp in both appearances.
    private var gemini: some View {
        Image("LAAGeminiMark")
            .renderingMode(.original)
            .resizable().scaledToFit()
            .frame(width: size * 0.66, height: size * 0.66)
            .frame(width: size, height: size)
            .background(LAAColor.ivory, in: Circle())
            .overlay { Circle().strokeBorder(LAAColor.separator, lineWidth: 0.5) }
    }

    private var grok: some View {
        ZStack {
            Circle().fill(LAAModelInk.grokDisc)
            Capsule().fill(LAAColorValues.modelGrokStroke)
                .frame(width: size * 0.09, height: size * 0.56)
                .rotationEffect(.degrees(35))
        }
    }

    private func symbol(_ name: String, ink: Color, disc: Color, scale: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size * scale, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(disc, in: Circle())
            .overlay { Circle().strokeBorder(LAAColor.separator.opacity(0.4), lineWidth: 0.5) }
    }
}

/// The marks' own colours. They name a provider, so they stay the same in
/// light and dark. Claude's and OpenAI's discs are the house ivory and wash.
enum LAAModelInk {
    static let gptDisc = LAAColorValues.modelGptDisc
    static let sol = LAAColorValues.modelSol
    static let terra = LAAColorValues.modelTerra
    static let luna = LAAColorValues.modelLuna
    static let astra = LAAColorValues.modelAstra
    static let deepSeekDisc = LAAColorValues.modelDeepSeekDisc
    static let gemini = LAAColorValues.modelGemini
    static let geminiDisc = LAAColorValues.modelGeminiDisc
    static let grokDisc = LAAColorValues.modelGrokDisc

    static let uncensoredAccent = Color(uiColor: LAAColorValues.dynamicUIColor(
        light: LAAColorValues.uncensoredLight,
        dark: LAAColorValues.uncensoredDark
    ))
    static let uncensoredFill = Color(uiColor: LAAColorValues.dynamicUIColor(
        light: LAAColorValues.uncensoredLight,
        dark: LAAColorValues.uncensoredDark,
        lightAlpha: 0.12,
        darkAlpha: 0.18
    ))
    static let uncensoredBorder = Color(uiColor: LAAColorValues.dynamicUIColor(
        light: LAAColorValues.uncensoredLight,
        dark: LAAColorValues.uncensoredDark,
        lightAlpha: 0.38,
        darkAlpha: 0.48
    ))

    static let burstDisc = Color(uiColor: LAAColorValues.dynamicUIColor(
        light: LAAColorValues.burstDiscHex,
        dark: LAAColorValues.burstDiscHex,
        lightAlpha: 0.92,
        darkAlpha: 0.60
    ))
    static let burstRim = Color(uiColor: LAAColorValues.dynamicUIColor(
        light: LAAColorValues.burstRimLightHex,
        dark: LAAColorValues.burstRimDarkHex,
        lightAlpha: 0.38,
        darkAlpha: 0.24
    ))
    static let burstCoreWhite = LAAColorValues.color(LAAColorValues.burstCoreWhiteHex)
    static let burstIceTint = LAAColorValues.color(LAAColorValues.burstIceTintHex)
}
/// The menu keeps the provider mark and the model name; standing is shown
/// by the selected glass control, without ring ornaments in the list.
enum LAAModelMenu {
    struct Name: View {
        let label: String
        let model: String?
        var body: some View { Text(verbatim: label) }
    }
}
#endif

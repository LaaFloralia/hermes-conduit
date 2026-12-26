#if LAA_BUILD
import LAAKit
#endif
import SwiftUI

private struct LAAClearGlassControlsKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var laaClearGlassControls: Bool {
        get { self[LAAClearGlassControlsKey.self] }
        set { self[LAAClearGlassControlsKey.self] = newValue }
    }
}

#if LAA_BUILD
import PhotosUI
import UIKit

@MainActor
enum LAAConversationScope {
    static func current(_ state: AppState) -> LAABackgroundKey? {
        if let room = state.activeRoomSurface {
            return LAABackgroundKey(dashboard: room.dashboardID, profile: state.activeProfile,
                                    conversation: room.room.roomID, surface: .group)
        }
        if state.showsOfflineChatCopy, let offline = state.offlineChatPresentation {
            guard let session = offline.composerSessionID else { return nil }
            return LAABackgroundKey(dashboard: offline.dashboardID, profile: offline.profile,
                                    conversation: session, surface: .chat)
        }
        guard !state.showsPendingNewChat, let dashboard = state.activeDashboardID else { return nil }
        let identity = ChatView.activeScrollSessionKey(in: state)
        guard let identity, identity.isValid else { return nil }
        return LAABackgroundKey(dashboard: dashboard, profile: identity.profile,
                                conversation: identity.sessionID, surface: .chat)
    }
}

@MainActor
private struct LAAConversationBackgroundModifier: ViewModifier {
    // A nil preview key must never fall through to a different live conversation.
    var opening = false
    var previewKey: LAABackgroundKey? = nil
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var store = LAABackgroundStore.shared
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let key = opening ? previewKey : LAAConversationScope.current(appState)
        let value = key.map { store.setting(for: $0) } ?? LAABackground()
        let _ = store.revision
        // Only switch the artwork. Loading a preview's photo must not replace
        // the transcript or the focused composer with a new view hierarchy.
        content
            .environment(\.laaBackgroundKind, value.kind)
            .environment(\.laaBubble, value.bubble)
            .environment(\.laaWallpaperGround, LAAWallpaperReadability.ground(value, dark: scheme == .dark))
            .environment(\.colorScheme, value.kind == .ink || value.kind == .tealNight ? .dark : scheme)
            .background {
                if value.kind == .paper {
                    LAAColor.background.ignoresSafeArea()
                } else {
                    LAABackgroundCanvas(value: value, image: key.flatMap { store.image(for: $0) })
                }
            }
    }
}

enum LAAWallpaperReadability {
    // The theme's paper remains the reading veil, but it is translucent: the
    // owner's photograph must stay visibly present instead of becoming a
    // nearly opaque flat color. Dark mode keeps a little more veil for the
    // light ink; the photo's own dim/blur controls remain beside it.
    static func surfaceOpacity(dark: Bool) -> Double { dark ? 0.70 : 0.58 }

    /// The black laid over the blurred copy that fills around a fitted photo.
    static let fittedShade = 0.22

    /// The part of the photo this appearance's ink reads worst against, after
    /// the dimming, as an encoded sRGB grey: the brightest pixel for light ink,
    /// the darkest region for dark ink. Nil without a photo.
    static func ground(_ value: LAABackground, dark: Bool) -> Double? {
        guard value.kind == .photo else { return nil }
        let lit = 1 - value.appliedDim(dark: dark)
        guard !dark else { return value.brightestComponent * lit }
        return (value.darkestRegion ?? 0) * lit * (value.fitMode == .fill ? 1 : 1 - fittedShade)
    }

    /// The veil over this photo. It thickens only until the action icons,
    /// which have no plate, keep 3:1, and always leaves a quarter of the photo.
    static func veil(_ palette: LAAPalette, ground: Double?) -> Double {
        var veil = surfaceOpacity(dark: palette.isDark)
        guard let photo = grey(ground) else { return veil }
        while veil < 0.75, palette.raw.textMuted.contrast(with: photo.mixed(with: palette.raw.surface, veil)) < 3 {
            veil += 0.01
        }
        return min(veil, 0.75)
    }

    /// What a surface in the transcript lies on: the photo under the reading
    /// veil, or the theme's paper.
    static func behind(_ palette: LAAPalette, ground: Double?) -> LAARGB {
        guard let photo = grey(ground) else { return palette.raw.bg }
        return photo.mixed(with: palette.raw.surface, veil(palette, ground: ground))
    }

    private static func grey(_ ground: Double?) -> LAARGB? {
        guard let ground, ground.isFinite else { return nil }
        let level = UInt32((min(1, max(0, ground)) * 255).rounded())
        return LAARGB(level << 16 | level << 8 | level)
    }
}

struct LAABackgroundCanvas: View {
    let value: LAABackground
    let image: UIImage?

    static func shouldUseNaturalFit(imageSize: CGSize, viewSize: CGSize, fitMode: LAABackground.FitMode) -> Bool {
        switch fitMode {
        case .fit:
            return true
        case .fill:
            return false
        case .auto:
            guard imageSize.width > 0, imageSize.height > 0,
                  viewSize.width > 0, viewSize.height > 0 else { return false }
            let ratio = (imageSize.width / imageSize.height) / (viewSize.width / viewSize.height)
            return ratio > 1.25 || ratio < 0.75
        }
    }

    var body: some View {
        LAABackgroundArtwork(value: value, image: image)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct LAABackgroundArtwork: View {
    let value: LAABackground
    let image: UIImage?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }
    private var veil: Double {
        let dark = scheme == .dark
        return LAAWallpaperReadability.veil(LAAChatReadingTone.palette(dark: dark),
                                            ground: LAAWallpaperReadability.ground(value, dark: dark))
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                LAAColors.paper
                switch value.kind {
                case .paper:
                    Color.clear
                case .tealNight:
                    Color(red: 0.02, green: 0.18, blue: 0.19)
                case .ink:
                    Color(red: 0.055, green: 0.075, blue: 0.08)
                case .photo:
                    if let image {
                        if LAABackgroundCanvas.shouldUseNaturalFit(imageSize: image.size, viewSize: size, fitMode: value.fitMode) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: size.width, height: size.height)
                                .blur(radius: max(22, value.blur + 16), opaque: true)
                                .overlay(Color.black.opacity(LAAWallpaperReadability.fittedShade))
                                .clipped()
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(width: size.width, height: size.height)
                                .scaleEffect(value.photoScale)
                                .offset(y: value.photoOffsetY * size.height)
                                .blur(radius: value.blur)
                                .clipped()
                        } else {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: size.width, height: size.height)
                                .scaleEffect(value.photoScale)
                                .offset(y: value.photoOffsetY * size.height)
                                .blur(radius: value.blur, opaque: true)
                                .clipped()
                        }
                        Color.black.opacity(value.appliedDim(dark: scheme == .dark))
                    }
                }
                if value.kind == .photo {
                    LAAColor.surface.opacity(reduceTransparency ? 1 : veil)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }
}

@MainActor
final class LAAConversationFeatures: ObservableObject {
    enum Sheet: Identifiable {
        case background(LAABackgroundKey), group
        var id: String {
            switch self { case .background(let key): return "background-" + key.fileID; case .group: return "group" }
        }
    }
    @Published var sheet: Sheet?
}

@MainActor
struct LAAConversationMenuItems: View {
    @EnvironmentObject private var appState: AppState
    @State private var sheet: LAAConversationFeatures.Sheet?
    var body: some View {
        Group {
            Button {
                if let key = LAAConversationScope.current(appState) { sheet = .background(key) }
            } label: { Label { Text(verbatim: LAACopy.chatBackground) } icon: { LAASymbol("photo.on.rectangle") } }
                .disabled(LAAConversationScope.current(appState) == nil)
                .accessibilityIdentifier("conversation.background")
            if appState.activeRoomSurface != nil {
                Button { sheet = .group } label: { Label { Text(verbatim: LAACopy.chatGroupSettings) } icon: { LAASymbol("person.2") } }
            }
        }.sheet(item: $sheet) { selection in
            switch selection {
            case .background(let key): LAABackgroundPicker(key: key)
            case .group: LAAGroupSettingsView().environmentObject(appState)
            }
        }
    }
}

/// The background entry in the chat's bar, beside the call button. The bar
/// held it in the conversation menu until the 2026-11-11 header left only the
/// mascot's introduction to reach it; it is back on the bar, presenting
/// through the screen's `LAAConversationFeatures` as it did (owner, 2026-11-15).
@MainActor
struct LAAConversationBackgroundButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var features: LAAConversationFeatures

    var body: some View {
        let key = LAAConversationScope.current(appState)
        LAAChromeIconButton(icon: .image, label: LAACopy.chatBackground, identifier: "laa.employee.background") {
            if let key { features.sheet = .background(key) }
        }
        .disabled(key == nil)
    }
}

private struct LAABackgroundKindKey: EnvironmentKey {
    static let defaultValue = LAABackground.Kind.paper
}
private struct LAAWallpaperGroundKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}
private struct LAAInsideChatPlateKey: EnvironmentKey {
    static let defaultValue = false
}
private struct LAABubbleKey: EnvironmentKey {
    static let defaultValue = LAABackground.Bubble.standard
}
extension EnvironmentValues {
    var laaBackgroundKind: LAABackground.Kind {
        get { self[LAABackgroundKindKey.self] }
        set { self[LAABackgroundKindKey.self] = newValue }
    }
    /// `LAAWallpaperReadability.ground` of the conversation's photo.
    var laaWallpaperGround: Double? {
        get { self[LAAWallpaperGroundKey.self] }
        set { self[LAAWallpaperGroundKey.self] = newValue }
    }
    /// A photo always needs a reading ground, even when the owner explicitly
    /// chose Standard. Only the outermost reader draws the plate.
    var laaNeedsReadingPlate: Bool {
        !laaInsideChatPlate && (laaBackgroundKind == .photo || laaBubble == .glass)
    }
    /// True inside a reading surface: a second one draws nothing.
    var laaInsideChatPlate: Bool {
        get { self[LAAInsideChatPlateKey.self] }
        set { self[LAAInsideChatPlateKey.self] = newValue }
    }
    /// The conversation's bubble choice, beside its background.
    var laaBubble: LAABackground.Bubble {
        get { self[LAABubbleKey.self] }
        set { self[LAABubbleKey.self] = newValue }
    }
}

@MainActor
private struct LAAConversationFeaturesModifier: ViewModifier {
    @StateObject private var features = LAAConversationFeatures()
    @ObservedObject private var store = LAABackgroundStore.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let _ = store.revision
        let value = LAAConversationScope.current(appState).map { store.setting(for: $0) } ?? LAABackground()
        let kind = value.kind
        content
            .environment(\.laaBackgroundKind, kind)
            .environment(\.laaBubble, value.bubble)
            .environment(\.laaWallpaperGround, LAAWallpaperReadability.ground(value, dark: scheme == .dark))
            .environment(\.colorScheme, kind == .tealNight || kind == .ink ? .dark : scheme)
            .environmentObject(features)
            .sheet(item: $features.sheet) { sheet in
                switch sheet {
                case .background(let key): LAABackgroundPicker(key: key)
                case .group: LAAGroupSettingsView().environmentObject(appState)
                }
            }
    }
}

@MainActor
struct LAABackgroundPicker: View {
    let key: LAABackgroundKey
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = LAABackgroundStore.shared
    @State private var value = LAABackground()
    @State private var photo: PhotosPickerItem?
    @State private var error: String?
    @State private var loading = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let photoSelected = value.kind == .photo
        NavigationStack {
            Form {
                Section(LAACopy.chatBackground) {
                    ForEach(LAABackground.Kind.allCases.filter { $0 != .photo }, id: \.self) { kind in
                        Button { select(kind) } label: {
                            HStack {
                                Text(label(kind))
                                Spacer()
                                if value.kind == kind { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityIdentifier("background.choice.\(kind.rawValue)")
                        .accessibilityValue(Text(verbatim: value.kind == kind ? LAACopy.chatSelected : ""))
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        HStack {
                            Text(verbatim: LAACopy.chatDevicePhoto)
                            Spacer()
                            if photoSelected { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityIdentifier("background.choice.photo")
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_BACKGROUND") {
                        Button(LAACopy.chatFixturePhoto) { importFixture() }
                            .accessibilityIdentifier("background.fixture.photo")
                    }
                    #endif
                    if loading { ProgressView().accessibilityLabel(Text(verbatim: "Loading photo")) }
                }
                if value.kind == .photo {
                    if let previewImage = store.image(for: key) {
                        Section {
                            HStack {
                                Spacer()
                                LAABackgroundArtwork(value: value, image: previewImage)
                                    .aspectRatio(9.0 / 19.5, contentMode: .fit)
                                    .frame(height: 210)
                                    .clipShape(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                                            .strokeBorder(LAAColor.separator, lineWidth: 1)
                                    }
                                Spacer()
                            }
                            .listRowBackground(Color.clear)
                        } header: {
                            Text(verbatim: "Preview")
                        }
                    }
                    Section {
                        Picker(selection: Binding(get: { value.fitMode }, set: { value.fitMode = $0; persist() })) {
                            Text(verbatim: "Auto").tag(LAABackground.FitMode.auto)
                            Text(verbatim: "Fit").tag(LAABackground.FitMode.fit)
                            Text(verbatim: "Fill").tag(LAABackground.FitMode.fill)
                        } label: {
                            Text(verbatim: "Display")
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("background.photo.fitMode")

                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            HStack {
                                Text(verbatim: "Zoom \(String(format: "%.2fx", value.photoScale))")
                                Spacer()
                                if abs(value.photoScale - 1.0) > 0.01 || abs(value.photoOffsetY) > 0.005 {
                                    Button {
                                        value.photoScale = 1.0
                                        value.photoOffsetY = 0.0
                                        persist()
                                    } label: {
                                        Text(verbatim: "Reset")
                                    }
                                    .laaTextStyle(.secondary)
                                }
                            }
                            Slider(value: Binding(get: { value.photoScale }, set: { value.photoScale = $0; persist() }), in: 0.5...2.5, step: 0.05)
                                .accessibilityLabel(Text(verbatim: "Zoom"))
                                .accessibilityIdentifier("background.photo.scale")
                        }

                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            Text(verbatim: "Vertical Offset \(Int((value.photoOffsetY * 100).rounded()))%")
                            Slider(value: Binding(get: { value.photoOffsetY }, set: { value.photoOffsetY = $0; persist() }), in: -0.5...0.5)
                                .accessibilityLabel(Text(verbatim: "Vertical Offset"))
                                .accessibilityIdentifier("background.photo.offsetY")
                        }

                        Slider(value: Binding(get: { value.dim }, set: { value.dim = $0; persist() }), in: 0...0.6)
                            .accessibilityLabel(Text(verbatim: LAACopy.chatPhotoDim))
                            .accessibilityIdentifier("background.photo.dim")
                        Text(verbatim: "\(LAACopy.chatPhotoDim) \(Int((value.dim * 100).rounded()))%")
                        Slider(value: Binding(get: { value.blur }, set: { value.blur = $0; persist() }), in: 0...20)
                            .accessibilityLabel(Text(verbatim: LAACopy.chatPhotoBlur))
                            .accessibilityIdentifier("background.photo.blur")
                        Text(verbatim: "\(LAACopy.chatPhotoBlur) \(Int(value.blur.rounded())) pt")
                        if value.appliedDim(dark: scheme == .dark) > value.dim + 0.005 {
                            Text(verbatim: "読みやすさのため減光を自動で追加します。")
                                .laaTextStyle(.secondary).foregroundStyle(.secondary)
                        }
                    } header: { Text(verbatim: LAACopy.chatPhotoAdjustments) }
                }
                Section {
                    ForEach(LAABackground.Bubble.allCases, id: \.self) { bubble in
                        Button { select(bubble) } label: {
                            HStack {
                                Text(label(bubble))
                                Spacer()
                                if value.bubble == bubble { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityIdentifier("bubble.choice.\(bubble.rawValue)")
                        .accessibilityValue(Text(verbatim: value.bubble == bubble ? LAACopy.chatSelected : ""))
                    }
                } header: {
                    Text("吹き出し")
                } footer: {
                    if reduceTransparency && value.bubble == .glass {
                        Text("「透明度を下げる」がオンの間は、不透明の吹き出しで表示します。")
                    }
                }
                if let error { Text(error).foregroundStyle(LAAColor.critical) }
            }
            .navigationTitle(Text(verbatim: LAACopy.chatBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { LAAChromeToolbarItem(placement: .confirmationAction) {
                LAACloseButton { dismiss() }.accessibilityIdentifier("laa.background.close")
            } }
            .onAppear { value = store.setting(for: key) }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                loading = true
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else { throw LAABackgroundError.invalidPhoto }
                        try store.savePhoto(data, for: key, dim: value.dim, blur: value.blur,
                                            fitMode: value.fitMode, photoScale: value.photoScale, photoOffsetY: value.photoOffsetY)
                        value = store.setting(for: key)
                        error = nil
                    } catch { self.error = "写真を保存できませんでした。別の写真をお試しください。" }
                    loading = false
                }
            }
        }
    }

    private func select(_ kind: LAABackground.Kind) {
        value.kind = kind
        persist()
    }

    private func select(_ bubble: LAABackground.Bubble) {
        value.bubbleChoice = bubble
        persist()
    }

    private func label(_ bubble: LAABackground.Bubble) -> LocalizedStringKey {
        switch bubble {
        case .standard: return "いまの見た目"
        case .glass: return "Liquid Glass"
        }
    }

    private func persist() {
        do { try store.save(value, for: key); error = nil }
        catch { self.error = "背景を保存できませんでした。" }
    }

    private func label(_ kind: LAABackground.Kind) -> String {
        switch kind {
        case .paper: return LAACopy.chatPaper
        case .tealNight: return LAACopy.chatTealNight
        case .ink: return LAACopy.chatInk
        case .photo: return LAACopy.chatDevicePhoto
        }
    }

    #if DEBUG
    private func importFixture() {
        guard let data = LAABackgroundFixturePhoto.data() else { return }
        do { try store.savePhoto(data, for: key, dim: 0, blur: 0); value = store.setting(for: key); error = nil }
        catch { self.error = "テスト写真を保存できませんでした。" }
    }
    #endif
}

private struct LAAAssistantInk: ViewModifier {
    let applies: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if applies { content.foregroundStyle(LAAColor.text) } else { content }
    }
}

/// What a surface in the transcript is, by sender and by notice. Each is the
/// theme's surface with a small share of one role, so the hue stays a hint:
/// the glyph, the label and the side still carry the meaning.
///
/// The plate is a fill under the text and the glass is applied to that same
/// content. Two other arrangements were measured on macOS 27.3 and dropped:
/// tinted clear glass turns mustard in the light appearance, and glass in a
/// `.background` covers the text once an outer glass container (the
/// composer's) holds it.
enum LAAChatReadingTone: CaseIterable {
    case owner, reply, completion, urgent, neutral, metadata, selected

    /// The contrast every ink keeps on its plate. A little over 4.5:1, for
    /// 8-bit rounding.
    static let contrast = 4.6

    func plate(_ palette: LAAPalette) -> LAARGB {
        let raw = palette.raw, dark = palette.isDark
        switch self {
        case .owner: return raw.surface.mixed(with: raw.wash, dark ? 0.30 : 0.60)
        case .reply: return raw.surface.mixed(with: raw.accent, dark ? 0.12 : 0.05)
        case .completion: return raw.surface.mixed(with: palette.semantic.positive, dark ? 0.09 : 0.06)
        case .urgent: return raw.surface.mixed(with: palette.semantic.critical, dark ? 0.09 : 0.06)
        case .neutral, .metadata: return raw.surface
        case .selected: return raw.selection
        }
    }

    /// Everything written on this tone, the hardest of which sets the plate.
    func inks(_ palette: LAAPalette) -> [LAARGB] {
        let raw = palette.raw, status = palette.semantic
        let reading = [raw.text, raw.textMuted, raw.accent]
        switch self {
        case .owner, .reply: return reading
        // A notice also writes its state; `second` is `LAAColor.attention`,
        // the alert's glyph and label.
        case .completion, .urgent, .neutral, .metadata:
            return reading + [status.positive, status.caution, status.critical,
                              LAAThemeSets.laa.colors(dark: palette.isDark).second]
        case .selected: return [raw.text, raw.accent]
        }
    }

    /// Notices and request cards hold buttons, which must not be glass on
    /// glass. Messages hold none, and the sheets they open keep their glass.
    var holdsControls: Bool {
        switch self {
        case .completion, .urgent, .neutral: return true
        case .owner, .reply, .metadata, .selected: return false
        }
    }

    /// The thinnest plate; the photo shows through the rest.
    private var thinnest: Double {
        switch self {
        case .owner, .reply: return 0.56
        case .completion, .urgent, .neutral: return 0.60
        case .metadata, .selected: return 0.66
        }
    }

    /// The plate thickens only as far as its hardest ink needs over the
    /// worst part of the photo. Arithmetic on the saved sample: no image is
    /// read per row.
    func opacity(_ palette: LAAPalette, ground: Double?) -> Double {
        let behind = LAAWallpaperReadability.behind(palette, ground: ground)
        let plate = plate(palette), inks = inks(palette)
        var opacity = thinnest
        while opacity < 1, inks.contains(where: { $0.contrast(with: behind.mixed(with: plate, opacity)) < Self.contrast }) {
            opacity += 0.02
        }
        return min(1, opacity)
    }

    static func usesGlass(_ choice: LAABackground.Bubble, reduced: Bool, increasedContrast: Bool) -> Bool {
        choice == .glass && !reduced && !increasedContrast
    }

    /// The selected theme for the appearance the transcript draws in, the
    /// same store `LAAColor` inks read.
    static func palette(dark: Bool) -> LAAPalette {
        LAAPalette(theme: LAAThemeSets.set(id: LAASelectedTheme.shared.themeID), dark: dark)
    }
}

/// Words set straight on the conversation's ground: a sender's name, a sent
/// time, the day, `Read`. No plate in any mode (owner, 2026-12-25).
enum LAAWallpaperInk: CaseIterable {
    case name, quiet

    /// Over a photo the muted ink moves this far towards `text`.
    static func share(dark: Bool) -> Double { dark ? 0.10 : 0.60 }

    func ink(_ palette: LAAPalette, onPhoto: Bool) -> LAARGB {
        let raw = palette.raw
        switch self {
        case .name: return raw.text
        case .quiet: return onPhoto ? raw.textMuted.mixed(with: raw.text, Self.share(dark: palette.isDark)) : raw.textMuted
        }
    }
}

private struct LAAWallpaperText: ViewModifier {
    let role: LAAWallpaperInk
    @Environment(\.laaBackgroundKind) private var kind
    @Environment(\.laaInsideChatPlate) private var insidePlate
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.laaForceReduceTransparency) private var forceOpaque

    @ViewBuilder func body(content: Content) -> some View {
        // The reduced artwork has already replaced the photo with solid paper.
        let onPhoto = kind == .photo && !insidePlate && !reduced && !forceOpaque
        let palette = LAAChatReadingTone.palette(dark: scheme == .dark)
        let inked = content.foregroundStyle(
            contrast == .increased ? LAAColor.text : Color(laa: role.ink(palette, onPhoto: onPhoto)))
        if onPhoto, scheme == .light {
            let radius = 1.5 * LAATranscriptMetrics.scale
            inked
                // laa-design:allow shadow Paper-coloured legibility halo for unboxed text on a photo.
                .shadow(color: LAAColor.surface, radius: radius)
                // laa-design:allow shadow Second pass: one covers too little beside thin strokes.
                .shadow(color: LAAColor.surface, radius: radius)
        } else {
            inked
        }
    }
}

enum LAAMessageActionMetrics {
    static var hit: CGFloat { max(44, LAASpacing.minimumTouchTarget) }
    static var plate: CGFloat {
        LAAPlatform.current == .mac ? LAAControl.Mac.iconButton.visual * LAAType.platformScale
                                    : LAAControl.IPhone.iconButtonCompact.visual
    }
}

/// Controls on the wallpaper: one capsule of plate and clear glass. The 44 pt
/// content overflows the shorter capsule, so the hit area stays 44 pt.
private struct LAAChatControlGlass: ViewModifier {
    let tone: LAAChatReadingTone   // .metadata, or .selected
    @Environment(\.laaNeedsReadingPlate) private var needsPlate
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if needsPlate {
            content
                .frame(height: LAAMessageActionMetrics.plate)
                .overlay {
                    // laa-design:allow pill Edge follows the OS glass capsule.
                    Capsule().strokeBorder(tone == .selected ? LAAColor.link : LAAColor.separator,
                                           lineWidth: contrast == .increased ? LAAStroke.ruleStrong : LAAStroke.rule)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .laaChatReadingSurface(tone, radius: LAAMessageActionMetrics.plate / 2)
                .overlay {
                    if tone == .selected {
                        // laa-design:allow pill Selected edge follows the OS glass capsule.
                        Capsule().strokeBorder(LAAColor.link,
                                               lineWidth: contrast == .increased ? LAAStroke.ruleStrong : LAAStroke.rule)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        } else {
            content
        }
    }
}

/// The line under a bubble: 8 pt below it and flush with its edge in glass;
/// today's 8 pt optical outset for bare glyphs otherwise.
private struct LAAMessageActionRow: ViewModifier {
    let edge: Edge.Set
    @Environment(\.laaNeedsReadingPlate) private var needsPlate
    func body(content: Content) -> some View {
        content.padding(edge, needsPlate ? 0 : -LAASpace.s8).padding(.top, needsPlate ? LAASpace.s8 : 0)
    }
}

/// The plate and one layer of Liquid Glass. A card's controls draw their
/// opaque form and a nested reading surface draws nothing, so glass never
/// lies on glass. Reduce Transparency, Increase Contrast and iOS 17-25 get the same
/// plate opaque, with a hairline that Increase Contrast firms.
private struct LAAChatReadingSurface: ViewModifier {
    let tone: LAAChatReadingTone
    let radius: CGFloat
    let fallback: Color?
    @Environment(\.laaNeedsReadingPlate) private var needsPlate
    @Environment(\.laaBubble) private var bubble
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.laaWallpaperGround) private var ground
    @Environment(\.laaForceReduceTransparency) private var forceOpaque
    @Environment(\.laaInsideChatPlate) private var insidePlate

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if insidePlate {
            content
        } else if needsPlate {
            // Standard photo mode also needs a solid reading ground. The
            // fallback tint used on paper can be translucent (system notes).
            let palette = LAAChatReadingTone.palette(dark: scheme == .dark)
            let plate = tone.plate(palette)
            if #available(iOS 26.0, *),
               LAAChatReadingTone.usesGlass(bubble, reduced: reduced || forceOpaque,
                                            increasedContrast: contrast == .increased) {
                LAAGlassClusterScope {
                    content
                        .environment(\.laaInsideChatPlate, true)
                        .transformEnvironment(\.laaForceReduceTransparency) { if tone.holdsControls { $0 = true } }
                        .background(Color(laa: plate, opacity: tone.opacity(palette, ground: ground)), in: shape)
                        .glassEffect(.clear, in: shape)
                }
            } else {
                content
                    .environment(\.laaInsideChatPlate, true)
                    .transformEnvironment(\.laaForceReduceTransparency) { if tone.holdsControls { $0 = true } }
                    .background(Color(laa: plate), in: shape)
                    .overlay {
                        shape.strokeBorder(contrast == .increased ? LAAColor.text : LAAColor.separator,
                                           lineWidth: LAAStroke.rule)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            }
        } else if let fallback {
            content.background(fallback, in: shape)
        } else {
            content
        }
    }
}

private struct LAAChatProse: ViewModifier {
    @Environment(\.laaNeedsReadingPlate) private var needsPlate
    @ViewBuilder func body(content: Content) -> some View {
        if needsPlate {
            content
                .padding(.horizontal, LAATranscriptMetrics.ownerBubblePaddingH)
                .padding(.vertical, LAATranscriptMetrics.ownerBubblePaddingV)
                .laaChatReadingSurface(.reply, radius: LAATranscriptMetrics.ownerBubbleRadius)
        } else {
            content
        }
    }
}

private struct LAAPhotoSupportingText: ViewModifier {
    @Environment(\.laaNeedsReadingPlate) private var needsPlate
    @ViewBuilder func body(content: Content) -> some View {
        if needsPlate {
            content
                .foregroundStyle(LAAColor.text)
                .padding(.horizontal, LAASpace.s8)
                .padding(.vertical, LAASpace.s4)
                .laaChatReadingSurface(.metadata, radius: LAARadius.card, fallback: LAAColor.surface)
        } else { content }
    }
}
private struct LAAGroupSurface: ViewModifier {
    @Environment(\.laaBackgroundKind) private var kind
    @ViewBuilder func body(content: Content) -> some View {
        content.laaChatReadingSurface(.reply, radius: LAARadius.card, fallback: kind == .paper ? nil : LAAColors.surface)
    }
}
private struct LAAPhotoGlassScope: ViewModifier {
    @Environment(\.laaBackgroundKind) private var kind
    func body(content: Content) -> some View { content.environment(\.laaClearGlassControls, false) }
}
private struct LAAGroupTitleGlass: ViewModifier {
    @Environment(\.laaBackgroundKind) private var kind
    @ViewBuilder func body(content: Content) -> some View {
        if kind == .photo {
            content
                .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        } else {
            content.conduitGlassSurface(cornerRadius: 20, tint: .conduitAccent.opacity(0.06))
        }
    }
}
private struct LAAToolbarGlass: ViewModifier {
    @Environment(\.laaBackgroundKind) private var kind
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), kind == .photo {
            content.background(LAAColor.surface, in: Circle())
        } else { content }
    }
}
extension View {
    @ViewBuilder
    func laaConversationBackground(enabled: Bool = true) -> some View {
        if enabled {
            modifier(LAAConversationBackgroundModifier())
        } else {
            self
        }
    }
    func laaConversationFeatures() -> some View { modifier(LAAConversationFeaturesModifier()) }
    func laaConversationBackground(opening key: LAABackgroundKey?) -> some View {
        modifier(LAAConversationBackgroundModifier(opening: true, previewKey: key))
    }
    func laaChatReadingSurface(_ tone: LAAChatReadingTone, radius: CGFloat, fallback: Color? = nil) -> some View {
        modifier(LAAChatReadingSurface(tone: tone, radius: radius, fallback: fallback))
    }
    func laaChatProse() -> some View { modifier(LAAChatProse()) }
    func laaAssistantSurface() -> some View { modifier(LAAAssistantInk(applies: true)) }
    /// The owner's soft trailing bubble.
    func laaOwnBubbleSurface() -> some View { laaTranscriptOwnerBubble() }
    func laaPhotoSupportingText() -> some View { modifier(LAAPhotoSupportingText()) }
    func laaWallpaperText(_ role: LAAWallpaperInk) -> some View { modifier(LAAWallpaperText(role: role)) }
    func laaChatControlGlass(_ tone: LAAChatReadingTone) -> some View { modifier(LAAChatControlGlass(tone: tone)) }
    func laaMessageActionRow(_ edge: Edge.Set) -> some View { modifier(LAAMessageActionRow(edge: edge)) }
    func laaGroupSurface() -> some View { modifier(LAAGroupSurface()) }
    func laaComposerGlassScope() -> some View { modifier(LAAPhotoGlassScope()) }
    func laaPhotoGlassScope() -> some View { modifier(LAAPhotoGlassScope()) }
    func laaGroupTitleGlass() -> some View { modifier(LAAGroupTitleGlass()) }
    func laaToolbarGlass() -> some View { modifier(LAAToolbarGlass()) }
}
#else
extension View {
    func laaConversationBackground(enabled: Bool = true) -> some View { self }
    func laaConversationFeatures() -> some View { self }
    func laaAssistantSurface() -> some View { self }
    func laaPhotoSupportingText() -> some View { self }
    func laaGroupSurface() -> some View { self }
    func laaComposerSurface(_ foundation: Color) -> some View {
        background(foundation, in: RoundedRectangle(cornerRadius: LAAKit.LAARadius.sheet, style: .continuous))
    }
    func laaComposerGlassScope() -> some View { self }
    func laaPhotoGlassScope() -> some View { self }
    func laaGroupTitleGlass() -> some View {
        conduitGlassSurface(cornerRadius: 20, tint: .conduitAccent.opacity(0.06))
    }
    func laaToolbarGlass() -> some View { self }
}
#endif

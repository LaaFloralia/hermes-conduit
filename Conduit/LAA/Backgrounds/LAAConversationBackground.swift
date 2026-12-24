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
        if value.kind == .paper {
            content.environment(\.laaBackgroundKind, .paper)
                .environment(\.laaBubble, value.bubble)
                .background(LAAColor.background.ignoresSafeArea())
        } else {
            content
                .environment(\.laaBackgroundKind, value.kind)
                .environment(\.laaBubble, value.bubble)
                .environment(\.laaWallpaperBrightness, LAAWallpaperReadability.brightness(value))
                .environment(\.colorScheme, value.kind == .photo ? scheme : .dark)
                .background { LAABackgroundCanvas(value: value, image: key.flatMap { store.image(for: $0) }) }
        }
    }
}

enum LAAWallpaperReadability {
    // The theme's paper remains the reading veil, but it is translucent: the
    // owner's photograph must stay visibly present instead of becoming a
    // nearly opaque flat color. Dark mode keeps a little more veil for the
    // light ink; the photo's own dim/blur controls remain beside it.
    static func brightness(_ value: LAABackground) -> Double? {
        value.kind == .photo ? value.brightestComponent * (1 - value.safeDim) : nil
    }

    static func surfaceOpacity(dark: Bool) -> Double { dark ? 0.70 : 0.58 }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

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
                                .overlay(Color.black.opacity(0.22))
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
                        Color.black.opacity(value.safeDim)
                    }
                }
                if value.kind == .photo {
                    LAAColor.surface.opacity(reduceTransparency ? 1 : LAAWallpaperReadability.surfaceOpacity(dark: scheme == .dark))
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
private struct LAAWallpaperBrightnessKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}
private struct LAABubbleKey: EnvironmentKey {
    static let defaultValue = LAABackground.Bubble.standard
}
extension EnvironmentValues {
    var laaBackgroundKind: LAABackground.Kind {
        get { self[LAABackgroundKindKey.self] }
        set { self[LAABackgroundKindKey.self] = newValue }
    }
    var laaWallpaperBrightness: Double? {
        get { self[LAAWallpaperBrightnessKey.self] }
        set { self[LAAWallpaperBrightnessKey.self] = newValue }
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
            .environment(\.laaWallpaperBrightness, LAAWallpaperReadability.brightness(value))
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
                        if value.safeDim > value.dim + 0.005 {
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

/// The glass bubbles' values (owner, 2026-11-16 07:00: "背景が少し見える
/// くらいの透明度", the owner's bubble too). Clear glass on both platforms:
/// the Mac draws no tint on regular glass in the light appearance (a grey
/// bubble under the owner's light text, 1.1:1), while clear glass takes it.
/// Tints measured on the brightest picture the dimming allows (a white
/// photo): reply 5.3:1, owner 5.1:1 on iPhone. Colours from
/// `laa-design show app`: the night surface #172627, the owner's teal
/// (`ownBubble`, light #00585E, dark #1E6B70), the paper's glass face
/// #FFFDF8 and rims #D7D5CC / rgba(236,231,220,.16).
enum LAABubbleGlass {
    /// Tint strength of the reply's glass over the dark backgrounds.
    static let replyTintDark = 0.45
    /// Tint strength of the owner's teal glass over the dark backgrounds.
    static let ownTintDark = 0.65
    /// On the paper: the reply's ivory face and the owner's teal.
    static let replyTintLight = 0.55
    static let ownTintLight = 0.92

    @available(iOS 26.0, *)
    static func glass(own: Bool, dark: Bool) -> Glass {
        if dark {
            return .clear.tint(own ? teal(dark: true).opacity(ownTintDark) : night.opacity(replyTintDark))
        }
        return .clear.tint(own ? teal(dark: false).opacity(ownTintLight) : ivory.opacity(replyTintLight))
    }

    static func rim(own: Bool, dark: Bool) -> Color {
        dark || own ? darkRim : lightRim
    }

    static let night = Color(red: 0x17 / 255, green: 0x26 / 255, blue: 0x27 / 255)
    static let ivory = Color(red: 1, green: 253 / 255, blue: 248 / 255)
    static func teal(dark: Bool) -> Color {
        dark ? Color(red: 0x1E / 255, green: 0x6B / 255, blue: 0x70 / 255)
             : Color(red: 0, green: 0x58 / 255, blue: 0x5E / 255)
    }
    static let darkRim = Color(red: 236 / 255, green: 231 / 255, blue: 220 / 255).opacity(0.16)
    static let lightRim = Color(red: 215 / 255, green: 213 / 255, blue: 204 / 255)
}
/// The transcript keeps its line widths and selection layer. Only the backing
/// changes with the conversation's setting, including the group and offline views.
enum LAAChatReadingTone {
    case owner, reply, notice, metadata

    var tint: Color {
        switch self {
        case .owner: LAAColor.subtleSurface
        case .reply: LAAColor.link
        case .notice: LAAColor.attention
        case .metadata: LAAColor.surface
        }
    }

    // Use the existing wallpaper sample, never decode an image per visible row.
    func opacity(dark: Bool, brightness: Double?) -> Double {
        let base = self == .metadata ? 0.72 : 0.58
        guard let brightness, brightness.isFinite else { return base }
        let value = min(1, max(0, brightness))
        return base + 0.14 * (dark ? value : 1 - value)
    }

    static func usesGlass(_ choice: LAABackground.Bubble, reduced: Bool, increasedContrast: Bool) -> Bool {
        choice == .glass && !reduced && !increasedContrast
    }
}

private struct LAAChatReadingSurface: ViewModifier {
    let tone: LAAChatReadingTone
    let radius: CGFloat
    let fallback: Color?
    @Environment(\.laaBubble) private var bubble
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.laaWallpaperBrightness) private var brightness
    @Environment(\.laaForceReduceTransparency) private var forceOpaque

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26.0, *),
           LAAChatReadingTone.usesGlass(bubble, reduced: reduced || forceOpaque,
                                        increasedContrast: contrast == .increased) {
            let dark = scheme == .dark
            let face = tone == .owner
                ? LAABubbleGlass.glass(own: false, dark: dark)
                : Glass.clear.tint(LAAColor.surface.opacity(tone.opacity(dark: dark, brightness: brightness)))
            content.background {
                LAAGlassClusterScope {
                    Color.clear.glassEffect(face, in: shape)
                        .overlay {
                            if tone == .reply || tone == .notice {
                                shape.fill(tone.tint.opacity(tone == .notice ? 0.10 : 0.06))
                            }
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else if let fallback {
            content.background(fallback, in: shape)
        } else if bubble == .glass {
            content.background(LAAColor.surface, in: shape)
        } else {
            content
        }
    }
}

private struct LAAChatProse: ViewModifier {
    @Environment(\.laaBubble) private var bubble
    @ViewBuilder func body(content: Content) -> some View {
        if bubble == .glass {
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
    @Environment(\.laaBackgroundKind) private var kind
    @Environment(\.laaBubble) private var bubble
    @ViewBuilder func body(content: Content) -> some View {
        if kind == .photo || bubble == .glass {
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
    func laaConversationBackground() -> some View { modifier(LAAConversationBackgroundModifier()) }
    func laaConversationFeatures() -> some View { modifier(LAAConversationFeaturesModifier()) }
    func laaOpeningBackground(_ key: LAABackgroundKey?) -> some View {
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
    func laaGroupSurface() -> some View { modifier(LAAGroupSurface()) }
    func laaComposerGlassScope() -> some View { modifier(LAAPhotoGlassScope()) }
    func laaPhotoGlassScope() -> some View { modifier(LAAPhotoGlassScope()) }
    func laaGroupTitleGlass() -> some View { modifier(LAAGroupTitleGlass()) }
    func laaToolbarGlass() -> some View { modifier(LAAToolbarGlass()) }
}
#else
extension View {
    func laaConversationBackground() -> some View { self }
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

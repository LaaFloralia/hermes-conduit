#if LAA_BUILD
import LAAKit
import SwiftUI

private enum LAAAtelierCapsuleMetrics {
    static let height: CGFloat = 36
    static let radius: CGFloat = 18

    static func chevron() -> some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 12, weight: .semibold))
            .scaleEffect(10.0 / 12.0)
            .foregroundStyle(LAAColor.secondaryText)
            .accessibilityHidden(true)
    }

    static func statusIndicator(readiness: String, cached: Bool) -> some View {
        Group {
            if cached {
                Circle()
                    .strokeBorder(LAAColor.secondaryText, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
            } else if readiness == "ready" {
                Circle()
                    .fill(LAAColor.link)
                    .frame(width: 8, height: 8)
            } else if readiness == "unknown" {
                Circle()
                    .strokeBorder(LAAColor.secondaryText, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
            } else {
                Image(systemName: "triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .scaleEffect(7.0 / 12.0)
                    .foregroundStyle(LAAColor.attention)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct LAAAtelierMediaPickerSnapshot: Identifiable {
    struct Option: Identifiable {
        let id: String
        let kind: String
        let label: String
        let subtitle: String
        let symbol: String
        let isCurrent: Bool
        let onSelect: @MainActor () -> Void
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let items: [Option]
    }

    let id = UUID()
    let groups: [Group]
}

/// Human-clear Japanese labels and "best for" guidance for Atelier engines and models,
/// replacing cryptic raw IDs (`chroma1-hd`, `wan2.2-ti2v-5b`, etc.) in the picker and trigger button.
enum LAAAtelierModelCatalog {
    struct Display: Equatable, Sendable {
        let title: String
        let subtitle: String
        let compactLabel: String
    }

    static func engineDisplay(id: String, rawLabel: String, kind: String) -> Display {
        switch (id.lowercased(), kind.lowercased()) {
        case ("google-ultra", "image"):
            return Display(
                title: "Google AI Ultra（おまかせ・標準）",
                subtitle: "定額内・高速｜自然な写真やイラスト全般の第一選択",
                compactLabel: "Nano Banana"
            )
        case ("google-ultra", "video"):
            return Display(
                title: "Google AI Ultra（Flow 動画）",
                subtitle: "定額内・高画質｜シネマティックな短尺映像制作に最適",
                compactLabel: "Flow 動画"
            )
        case ("google-ultra", "audio"):
            return Display(
                title: "Google AI Ultra（Flow Music）",
                subtitle: "定額内｜映像向けBGM・アンビエント音楽生成に最適",
                compactLabel: "Lyria 音楽"
            )
        case ("colab-ultra", "image"):
            return Display(
                title: "Colab Ultra（専用GPU・画像）",
                subtitle: "Colab無料枠CU・L4 GPU｜細密アートや自由表現向け",
                compactLabel: "Chroma1-HD"
            )
        case ("colab-ultra", "video"):
            return Display(
                title: "Colab Ultra（専用GPU・動画）",
                subtitle: "Colab無料枠CU・GPU｜オープンモデルで自由に映像生成",
                compactLabel: "Wan 2.2"
            )
        case ("colab-ultra", "upscale"):
            return Display(
                title: "Colab Ultra（GPUアップスケール）",
                subtitle: "Colab無料枠CU・GPU｜質感復元と高精細アップスケール",
                compactLabel: "Colab GPU"
            )
        case ("local", _):
            return Display(
                title: "ローカル高速拡大（Lanczos）",
                subtitle: "無料・Mac内処理｜クレジット不要で即座に解像度を拡大",
                compactLabel: "ローカル拡大"
            )
        case ("studio", _), ("astrantia", _):
            return Display(
                title: "Astrantia（Mac制作室）",
                subtitle: "MacのAstrantia本体で編集可能な資料・図解・Webを作成",
                compactLabel: "Astrantia"
            )
        default:
            let fallback = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = fallback.isEmpty ? id : fallback
            return Display(
                title: name,
                subtitle: "選択中の生成エンジンで制作",
                compactLabel: name
            )
        }
    }

    static func modelDisplay(id: String, rawLabel: String, engineID: String, kind: String) -> Display {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let labelKey = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if key.contains("chroma") || labelKey.contains("chroma") {
            return Display(
                title: "Chroma1-HD（高精細オープン画像）",
                subtitle: "細密な描写・構図や表現の自由度が高いアート向け（Colab GPU）",
                compactLabel: "Chroma1-HD"
            )
        }
        if key.contains("wan2.2") || key.contains("wan") || labelKey.contains("wan") {
            return Display(
                title: "Wan 2.2 5B（オープン動画モデル）",
                subtitle: "テキストや画像から自在に映像化（Colab GPU実行）",
                compactLabel: "Wan 2.2"
            )
        }
        if key.contains("nano") || labelKey.contains("nano banana") {
            return Display(
                title: "Nano Banana（Gemini 標準画像）",
                subtitle: "高速で自然な光・質感。日常の画像生成の第一選択（定額内）",
                compactLabel: "Nano Banana"
            )
        }
        if key.contains("omni") || labelKey.contains("omni flash") {
            return Display(
                title: "Flow Omni Flash 1.2（高速動画）",
                subtitle: "テンポ良く映像案を試せる標準シネマ生成（定額内）",
                compactLabel: "Flow Omni"
            )
        }
        if key.contains("veo") || labelKey.contains("veo") {
            return Display(
                title: "Veo 3.1 Lite（高精細動画）",
                subtitle: "滑らかなカメラワークと自然な光影の映像向け（定額内）",
                compactLabel: "Veo 3.1 Lite"
            )
        }
        if key.contains("lyria") || labelKey.contains("lyria") || labelKey.contains("flow music") {
            return Display(
                title: "Lyria（音楽・サウンド生成）",
                subtitle: "映像に合うインストBGM・環境音を作成（定額内）",
                compactLabel: "Lyria 音楽"
            )
        }
        if engineID.lowercased() == "colab-ultra" && kind == "upscale" {
            return Display(
                title: "Colab GPU 高精細アップスケール",
                subtitle: "Colab GPUで細部のディテールを補いながら高解像度化",
                compactLabel: "Colab GPU"
            )
        }
        if engineID.lowercased() == "local" || labelKey.contains("lanczos") {
            return Display(
                title: "Lanczos（高速ローカル拡大）",
                subtitle: "元の絵柄を変えずに無料で解像度を拡大",
                compactLabel: "ローカル拡大"
            )
        }
        let clean = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = clean.isEmpty ? id : clean
        let fallbackKind = kind == "video" ? "動画生成モデル" : kind == "audio" ? "音声・音楽生成モデル" : "画像生成モデル"
        return Display(title: title, subtitle: fallbackKind, compactLabel: title)
    }

    static func buttonLabel(engine: LAAAtelierCapability.Engine?, modelID: String?, kind: String) -> String {
        guard let engine else { return "生成モデル" }
        if let modelID, let model = engine.models.first(where: { $0.id == modelID }) {
            return modelDisplay(id: model.id, rawLabel: model.label, engineID: engine.id, kind: kind).compactLabel
        }
        return engineDisplay(id: engine.id, rawLabel: engine.label, kind: kind).compactLabel
    }

    static func sectionHeader(for engine: LAAAtelierCapability.Engine, kind: String) -> String {
        switch engine.id.lowercased() {
        case "google-ultra": return "Google AI Ultra（定額プラン）"
        case "colab-ultra": return "Colab Ultra（専用GPU・CU消費）"
        case "local": return "ローカル処理（無料・Mac実行）"
        case "studio", "astrantia": return "Astrantia（Mac制作室）"
        default:
            return engineDisplay(id: engine.id, rawLabel: engine.label, kind: kind).title
        }
    }

    static func footerNote(for engine: LAAAtelierCapability.Engine) -> String? {
        guard engine.readiness != "ready" else { return nil }
        let raw = engine.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty {
            return engine.readiness == "unknown"
                ? "Mac側で稼働状況を確認しています。"
                : "現在利用できません。別のモデルを選ぶか、Macで接続状態を確認してください。"
        }
        // Keep Japanese operator messages; replace cryptic English diagnostics with plain Japanese.
        let hasJapanese = raw.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        if hasJapanese { return raw }
        if raw.localizedCaseInsensitiveContains("credit") || raw.localizedCaseInsensitiveContains("quota") {
            return "クレジットまたは利用枠の上限に達しています。別のモデルを選択してください。"
        }
        if raw.localizedCaseInsensitiveContains("chrome") || raw.localizedCaseInsensitiveContains("accessibility") {
            return "MacのChromeまたはアクセシビリティ権限を確認してください。Colab Ultraはそのまま利用できます。"
        }
        return "現在利用できません。Mac側でエンジンの状態を確認してください。"
    }
}

struct LAAAtelierEnginePickerSnapshot: Identifiable {
    struct ModelRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let isSelectable: Bool
        let isCurrent: Bool
        let onSelect: @MainActor () -> Void
    }

    struct EngineSection: Identifiable {
        let id: String
        let headerTitle: String
        let title: String
        let subtitle: String
        let readiness: String
        let statusText: String
        let balanceText: String?
        let footerNote: String?
        let selectable: Bool
        let isDefaultSelected: Bool
        let models: [ModelRow]
        let onSelectEngine: @MainActor () -> Void
    }

    let id = UUID()
    let title: String
    let isCached: Bool
    let sections: [EngineSection]
}

struct LAAAtelierComposer: View {
    @Environment(\.laaDesktop) private var desktop
    @Bindable var session: LAAAtelierSession
    let snapshot: LAAStudioSnapshot
    let capability: LAAAtelierCapability
    let sourceWorks: [LAAAtelierWorkItem]
    var focused: FocusState<Bool>.Binding
    var bridgeAvailable = true
    let submit: () -> Void
    @State private var options = false
    @State private var mediaSheet: LAAAtelierMediaPickerSnapshot?
    @State private var engineSheet: LAAAtelierEnginePickerSnapshot?

    private var mode: LAAAtelierCapability.Media? { session.selectedMedia(in: capability) }
    private var engine: LAAAtelierCapability.Engine? { mode?.engines.first { $0.id == session.provider } }
    private var usesAspect: Bool { mode?.kind == "image" || mode?.kind == "video" }
    private var modelLabel: String? { engine?.models.first { $0.id == session.model }?.label }
    private var engineUnavailable: Bool {
        guard session.engineWasChosen else { return false }
        guard let engine, engine.selectable else { return true }
        return session.model.map { id in !engine.models.contains { $0.id == id && engine.selectableModel($0, kind: session.kind) } } ?? false
    }
    private var cachedCheck: String { "前回の確認（キャッシュ）" }
    private var startBlocker: LAAAtelierStartBlocker? { session.startBlocker(snapshot, bridgeAvailable: bridgeAvailable) }
    private var unavailableCopy: String { "選択したエンジンを利用できません。別のエンジンを選んでください。" }
    private var autoAspectLabel: String {
        if capability.media == nil, let legacyAspect = capability.aspects.first { return "Auto · \(legacyAspect)" }
        return "Auto"
    }
    private var source: LAAAtelierWorkItem? { sourceWorks.first { $0.asset.id == session.sourceAssetID } }
    private var targets: [String] { LAAAtelierGenerate.targets(for: source?.asset.kind ?? "") }

    private var limitedPrompt: Binding<String> {
        Binding(get: { session.prompt }, set: { value in
            if value.utf16.count <= 6000 { session.prompt = value; return }
            var remaining = 6000
            session.prompt = String(value.prefix { character in
                remaining -= String(character).utf16.count
                return remaining >= 0
            })
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            if mode?.kind == "upscale" { sourcePicker }
            if let blocker = startBlocker, let reason = blocker.reason, blocker != .receiptStorage {
                // Every disabled Start carries its reason (receipt problems have their own panel above).
                statusNotice(reason, attention: blocker.needsAttention)
                    .accessibilityIdentifier(blocker == .engineUnavailable ? "laa.atelier.engine.unavailable" : "laa.atelier.start.blocked")
            } else if engineUnavailable {
                statusNotice(unavailableCopy, attention: true)
                    .accessibilityIdentifier("laa.atelier.engine.unavailable")
            } else if snapshot.atelierChecksAreCached {
                statusNotice(cachedCheck, attention: false)
                    .accessibilityIdentifier("laa.atelier.engine.cached")
            } else if mode?.lane == "studio" {
                statusNotice("MacのAstrantiaで制作し、承認もそこで行います。", attention: false)
            }
            promptField
            controlsRow
        }
        .laaComposerGlassGroup()
        .sheet(item: $mediaSheet) { frozen in
            LAAAtelierMediaPickerSheet(snapshot: frozen) { mediaSheet = nil }
        }
        .sheet(item: $engineSheet) { frozen in
            LAAAtelierEnginePickerSheet(snapshot: frozen) { engineSheet = nil }
        }
        .onChange(of: capability, initial: true) { _, current in session.updateCapability(current) }
    }

    private var promptField: some View {
        VStack(alignment: .trailing, spacing: LAASpacing.x1) {
            TextField("", text: limitedPrompt, axis: .vertical)
                .lineLimit(desktop ? 2...6 : 1...5)
                .laaInputTextFont()
                .laaInputPlaceholder("どんな作品を作りますか？", shown: session.prompt.isEmpty)
                .accessibilityLabel(Text(verbatim: "どんな作品を作りますか？"))
                .foregroundStyle(LAAColor.text)
                .focused(focused)
                .accessibilityIdentifier("laa.atelier.prompt")
            if session.prompt.utf16.count > 5000 {
                Text(verbatim: "\(session.prompt.utf16.count) / 6,000")
                    .laaTextStyle(.secondary).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.atelier.prompt.count")
            }
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.vertical, LAASpace.s12)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .laaComposerGlass(in: LAAComposerShape.field, interactive: false)
    }

    private var controlsRow: some View {
        LAAComposerControlsRow(lineSpacing: LAAWrapRow.capsuleLineSpacing) {
            gear
            LAAWrapRow(lineSpacing: LAAWrapRow.capsuleLineSpacing) {
                mediaCapsuleButton
                engineCapsuleButton
            }
            LAAGlassActionButton(
                systemImage: "arrow.up",
                label: "Create",
                role: .send,
                enabled: startBlocker == nil,
                identifier: "laa.atelier.submit",
                action: submit
            )
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    @ViewBuilder private var mediaGlyph: some View {
        let size = LAAIconSize.inline * LAAType.platformScale
        switch mode?.kind {
        case "image": LAAIconImage(.image, size: size)
        case "video": LAAIconImage(.video, size: size)
        case "audio": LAAIconImage(.audio, size: size)
        case "upscale": LAAIconImage(.expand, size: size)
        case "document": LAAIconImage(.doc, size: size)
        case "web": LAAIconImage(.globe, size: size)
        default:
            Image(systemName: mode?.symbol ?? "photo")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    private var mediaCapsuleButton: some View {
        Button {
            Haptics.selection()
            focused.wrappedValue = false
            mediaSheet = buildMediaPickerSnapshot()
        } label: {
            HStack(spacing: 6) {
                mediaGlyph
                    .foregroundStyle(LAAColor.link)
                Text(verbatim: mode?.label ?? "Image")
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .fixedSize()
                LAAAtelierCapsuleMetrics.chevron()
            }
            .laaTextStyle(.secondary)
            .padding(.horizontal, LAASpacing.x3)
            .frame(minHeight: LAAAtelierCapsuleMetrics.height)
            .laaGlassSelection(
                step: .plain,
                tone: .stone,
                seed: 0,
                motion: .frozen(elapsed: nil, light: nil),
                cornerRadius: LAAAtelierCapsuleMetrics.radius
            )
            .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: "Media"))
        .accessibilityValue(Text(verbatim: mode?.label ?? ""))
        .accessibilityHint(Text(verbatim: "生成する種類を変更"))
        .accessibilityIdentifier("laa.atelier.media")
    }

    private var engineCapsuleButton: some View {
        let display = LAAAtelierModelCatalog.buttonLabel(engine: engine, modelID: session.model, kind: session.kind)
        let readiness = engine?.readiness ?? "unknown"
        return Button {
            Haptics.selection()
            focused.wrappedValue = false
            engineSheet = buildEnginePickerSnapshot()
        } label: {
            HStack(spacing: 6) {
                if engine != nil {
                    LAAAtelierCapsuleMetrics.statusIndicator(
                        readiness: readiness,
                        cached: snapshot.atelierChecksAreCached
                    )
                } else {
                    LAAIconImage(.model, size: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Text(verbatim: display)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                LAAAtelierCapsuleMetrics.chevron()
            }
            .laaTextStyle(.secondary)
            .padding(.horizontal, LAASpace.s12)
            .frame(minHeight: LAAAtelierCapsuleMetrics.height)
            .laaGlassSelection(
                step: .plain,
                tone: .stone,
                seed: 0,
                motion: .frozen(elapsed: nil, light: nil),
                cornerRadius: LAAAtelierCapsuleMetrics.radius
            )
            .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(mode?.engines.isEmpty != false)
        .accessibilityLabel(Text(verbatim: "生成モデル"))
        .accessibilityValue(Text(verbatim: display))
        .accessibilityHint(Text(verbatim: "生成エンジン・モデルを変更"))
        .accessibilityIdentifier("laa.atelier.engine")
    }

    private var gear: some View {
        let control = LAAChromeIconButton(
            systemName: "gearshape",
            label: "Options",
            identifier: "laa.atelier.options"
        ) {
            focused.wrappedValue = false
            options = true
        }
        .accessibilityValue(Text(verbatim: [session.aspect ?? "Auto", session.stylePack].compactMap { $0 }.joined(separator: ", ")))
        return Group {
            if desktop {
                control.popover(isPresented: $options, arrowEdge: .bottom) { optionsPanel }
            } else {
                control.sheet(isPresented: $options) {
                    optionsPanel
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
            }
        }
    }

    private var sourcePicker: some View {
        Menu {
            ForEach(sourceWorks) { item in
                Button {
                    session.sourceAssetID = item.asset.id
                    let available = LAAAtelierGenerate.targets(for: item.asset.kind)
                    if !available.contains(session.target ?? "") { session.target = "4k" }
                } label: {
                    Label { Text(verbatim: item.firstLine) } icon: { Image(systemName: item.isVideo ? "film" : "photo") }
                }
            }
        } label: {
            HStack(spacing: 6) {
                LAAIconImage(.image, size: LAAIconSize.inline * LAAType.platformScale)
                    .foregroundStyle(LAAColor.link)
                Text(verbatim: source?.firstLine ?? (sourceWorks.isEmpty ? "このプロジェクトに元作品がありません" : "元作品を選ぶ"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(sourceWorks.isEmpty ? LAAColor.secondaryText : LAAColor.text)
                LAAAtelierCapsuleMetrics.chevron()
            }
            .laaTextStyle(.secondary)
            .padding(.horizontal, LAASpacing.x3)
            .frame(minHeight: LAAAtelierCapsuleMetrics.height)
            .laaGlass(in: Capsule())
            .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(sourceWorks.isEmpty)
        .accessibilityIdentifier("laa.atelier.source")
    }

    private var optionsPanel: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    if usesAspect {
                        LAASectionHeader("Aspect")
                        LAAMacFlowLayout(spacing: LAASpacing.x1) {
                            option(autoAspectLabel, selected: session.aspect == nil, id: "aspect.auto") { session.aspect = nil }
                            ForEach(LAAAtelierGenerate.aspects.filter { capability.aspects.contains($0) }, id: \.self) { ratio in
                                option(ratio, selected: session.aspect == ratio, id: "aspect.\(ratio)") { session.aspect = ratio }
                            }
                        }
                        LAASectionHeader("Style Pack")
                        LAAMacFlowLayout(spacing: LAASpacing.x1) {
                            option("None", selected: session.stylePack == nil, id: "style.none") { session.stylePack = nil }
                            ForEach(capability.stylePacks.filter { $0.kinds.contains(session.kind) }) { pack in
                                option(pack.name, selected: session.stylePack == pack.id, id: "style.\(pack.id)") { session.stylePack = pack.id }
                            }
                        }
                    }
                    if mode?.kind == "upscale" {
                        LAASectionHeader("Upscale Target")
                        if targets.isEmpty {
                            Text(verbatim: "先に元作品を選んでください。")
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                        LAAMacFlowLayout(spacing: LAASpacing.x1) {
                            ForEach(targets, id: \.self) { target in
                                option(target.uppercased(), selected: session.target == target, id: "target.\(target)") { session.target = target }
                            }
                        }
                    }
                    LAASectionHeader("生成モデル")
                    ForEach(mode?.engines ?? []) { engine in
                        let display = LAAAtelierModelCatalog.engineDisplay(id: engine.id, rawLabel: engine.label, kind: session.kind)
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            Text(verbatim: "\(engine.mark) \(display.title) · \(readinessStatusText(engine))")
                                .laaTextStyle(.body)
                                .foregroundStyle(markColor(engine))
                            engineDetail(display.subtitle)
                            if let balanceText = formattedBalance(engine) { engineDetail(balanceText) }
                            if let note = LAAAtelierModelCatalog.footerNote(for: engine) { engineDetail(note) }
                            ForEach(engine.models) { model in
                                let modelInfo = LAAAtelierModelCatalog.modelDisplay(
                                    id: model.id, rawLabel: model.label, engineID: engine.id, kind: session.kind
                                )
                                engineDetail("・\(modelInfo.title) — \(modelInfo.subtitle)")
                            }
                        }
                        LAAListDivider()
                    }
                }
                .padding(LAASpacing.horizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: "Options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem {
                    LAACloseButton { options = false }
                        .accessibilityIdentifier("laa.atelier.options.done")
                }
            }
        }
        .tint(LAAColor.link)
        .frame(minWidth: desktop ? LAADesktopMetrics.listMinWidth : nil,
               minHeight: desktop ? LAASheetSize.picker.height : nil)
    }

    private func buildMediaPickerSnapshot() -> LAAAtelierMediaPickerSnapshot {
        let direct = capability.mediaOptions.filter { $0.lane == "direct" }.map { media in
            LAAAtelierMediaPickerSnapshot.Option(
                id: media.kind,
                kind: media.kind,
                label: media.label,
                subtitle: mediaSubtitle(media.kind),
                symbol: media.symbol,
                isCurrent: session.kind == media.kind,
                onSelect: { session.chooseKind(media.kind, capability: capability) }
            )
        }
        let studio = capability.mediaOptions.filter { $0.lane == "studio" }.map { media in
            LAAAtelierMediaPickerSnapshot.Option(
                id: media.kind,
                kind: media.kind,
                label: media.label,
                subtitle: mediaSubtitle(media.kind),
                symbol: media.symbol,
                isCurrent: session.kind == media.kind,
                onSelect: { session.chooseKind(media.kind, capability: capability) }
            )
        }
        var groups: [LAAAtelierMediaPickerSnapshot.Group] = []
        if !direct.isEmpty { groups.append(.init(id: "direct", title: "ダイレクト生成", items: direct)) }
        if !studio.isEmpty { groups.append(.init(id: "studio", title: "Astrantia（Mac）", items: studio)) }
        return .init(groups: groups)
    }

    private func buildEnginePickerSnapshot() -> LAAAtelierEnginePickerSnapshot {
        let sections = (mode?.engines ?? []).map { engine in
            let engineInfo = LAAAtelierModelCatalog.engineDisplay(id: engine.id, rawLabel: engine.label, kind: session.kind)
            let models = engine.models.map { model in
                let selectable = engine.selectable && engine.selectableModel(model, kind: session.kind)
                let modelInfo = LAAAtelierModelCatalog.modelDisplay(
                    id: model.id,
                    rawLabel: model.label,
                    engineID: engine.id,
                    kind: session.kind
                )
                return LAAAtelierEnginePickerSnapshot.ModelRow(
                    id: "\(engine.id):\(model.id)",
                    title: modelInfo.title,
                    subtitle: modelInfo.subtitle,
                    isSelectable: selectable,
                    isCurrent: session.provider == engine.id && session.model == model.id,
                    onSelect: { session.chooseEngine(engine.id, model: model.id) }
                )
            }
            return LAAAtelierEnginePickerSnapshot.EngineSection(
                id: engine.id,
                headerTitle: LAAAtelierModelCatalog.sectionHeader(for: engine, kind: session.kind),
                title: engineInfo.title,
                subtitle: engineInfo.subtitle,
                readiness: engine.readiness,
                statusText: readinessStatusText(engine),
                balanceText: formattedBalance(engine),
                footerNote: LAAAtelierModelCatalog.footerNote(for: engine),
                selectable: engine.selectable,
                isDefaultSelected: session.provider == engine.id && session.model == nil,
                models: models,
                onSelectEngine: { session.chooseEngine(engine.id) }
            )
        }
        return .init(title: "生成モデル", isCached: snapshot.atelierChecksAreCached, sections: sections)
    }

    private func mediaSubtitle(_ kind: String) -> String {
        switch kind {
        case "image": "静止画を生成"
        case "video": "動画を生成"
        case "audio": "音楽・音声を生成"
        case "upscale": "既存作品を高解像度化"
        case "document": "MacのAstrantiaで編集可能な資料を作成"
        case "diagram": "MacのAstrantiaで編集可能な図解を作成"
        case "web": "MacのAstrantiaで編集可能なWebを作成"
        default: "Astrantiaで制作"
        }
    }

    private func readinessStatusText(_ engine: LAAAtelierCapability.Engine) -> String {
        if snapshot.atelierChecksAreCached { return "キャッシュ" }
        switch engine.readiness {
        case "ready": return "利用可能"
        case "unknown": return "Macで確認"
        default: return "利用不可"
        }
    }

    private func formattedBalance(_ engine: LAAAtelierCapability.Engine) -> String? {
        if let balance = engine.balance(snapshotCached: snapshot.atelierChecksAreCached) {
            let freshness = balance.isLive ? "現在" : "前回の報告"
            return "\(balance.credits.formatted()) credits · \(freshness)"
        }
        if engine.cost?.unit == "cu", let amount = engine.cost?.balance, amount.isFinite, amount >= 0 {
            let freshness = !snapshot.atelierChecksAreCached && engine.cost?.balanceSource == "live" ? "現在" : "前回の報告"
            return "\(amount.formatted(.number.precision(.fractionLength(0...1)))) CU · \(freshness)"
        }
        return nil
    }

    private func engineTitle(_ engine: LAAAtelierCapability.Engine) -> String {
        "\(engine.mark) \(engine.label) · \(readinessStatusText(engine))"
    }

    private func markColor(_ engine: LAAAtelierCapability.Engine) -> Color {
        if snapshot.atelierChecksAreCached { return LAAColor.secondaryText }
        return engine.readiness == "ready" ? LAAColor.link : engine.readiness == "unknown" ? LAAColor.secondaryText : LAAColor.attention
    }

    private func statusNotice(_ text: String, attention: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x1) {
            if attention {
                Text(verbatim: "▲")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
            }
            Text(verbatim: text)
                .laaTextStyle(.secondary)
                .foregroundStyle(attention ? LAAColor.attention : LAAColor.secondaryText)
        }
        .padding(.horizontal, LAASpacing.x2)
    }

    private func engineDetail(_ text: String) -> some View {
        Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
    }

    private func option(_ name: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: name).studioFilterChip(selected: selected).laaControlHitTarget() }
            .buttonStyle(LAATactilePressButtonStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("laa.atelier.\(id)")
    }
}

private struct LAAAtelierMediaPickerSheet: View {
    let snapshot: LAAAtelierMediaPickerSnapshot
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(snapshot.groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            Button {
                                Haptics.selection()
                                item.onSelect()
                                onDismiss()
                            } label: {
                                HStack(spacing: LAASpacing.x3) {
                                    LAASymbol(item.symbol)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(item.isCurrent ? LAAColor.link : LAAColor.secondaryText)
                                        .frame(width: 24)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: item.label)
                                            .laaTextStyle(.body)
                                            .fontWeight(item.isCurrent ? .semibold : .regular)
                                            .foregroundStyle(LAAColor.text)
                                        Text(verbatim: item.subtitle)
                                            .laaTextStyle(.note)
                                            .foregroundStyle(LAAColor.secondaryText)
                                            .lineLimit(2)
                                    }
                                    Spacer(minLength: LAASpacing.x2)
                                    if item.isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(LAAColor.link)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(LAATactilePressButtonStyle())
                            .accessibilityIdentifier("laa.atelier.kind.\(item.kind)")
                            .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
                            .listRowBackground(LAAColor.background)
                        }
                    } header: {
                        Text(verbatim: group.title)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: "制作の種類"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem {
                    LAACloseButton(action: onDismiss)
                        .accessibilityIdentifier("laa.atelier.media.close")
                }
            }
        }
        .tint(LAAColor.link)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct LAAAtelierEnginePickerSheet: View {
    let snapshot: LAAAtelierEnginePickerSnapshot
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if snapshot.isCached {
                    Section {
                        Text(verbatim: "前回の確認結果（キャッシュ）を表示しています。オンライン接続時に最新状態へ更新されます。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .listRowBackground(LAAColor.background)
                    }
                }
                if snapshot.sections.isEmpty {
                    Section {
                        Text(verbatim: "選べる生成エンジンがありません。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .listRowBackground(LAAColor.background)
                    }
                }
                ForEach(snapshot.sections) { section in
                    Section {
                        Button {
                            // The current default row stays tappable when its engine is unavailable: close, keep the choice.
                            guard section.selectable else { onDismiss(); return }
                            Haptics.selection()
                            section.onSelectEngine()
                            onDismiss()
                        } label: {
                            HStack(spacing: LAASpacing.x3) {
                                LAAAtelierCapsuleMetrics.statusIndicator(
                                    readiness: section.readiness,
                                    cached: snapshot.isCached
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: section.title)
                                        .laaTextStyle(.body)
                                        .fontWeight(section.isDefaultSelected ? .semibold : .regular)
                                        .foregroundStyle(section.selectable || section.isDefaultSelected ? LAAColor.text : LAAColor.secondaryText)
                                    Text(verbatim: section.subtitle)
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.secondaryText)
                                        .lineLimit(2)
                                    Text(verbatim: [section.statusText, section.balanceText].compactMap { $0 }.joined(separator: " · "))
                                        .laaTextStyle(.note)
                                        .foregroundStyle(section.readiness == "blocked" ? LAAColor.attention : LAAColor.link)
                                }
                                Spacer(minLength: LAASpacing.x2)
                                if section.isDefaultSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(LAAColor.link)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(LAATactilePressButtonStyle())
                        .disabled(!section.selectable && !section.isDefaultSelected)
                        .accessibilityIdentifier("laa.atelier.provider.\(section.id)")
                        .accessibilityAddTraits(section.isDefaultSelected ? .isSelected : [])
                        .listRowBackground(LAAColor.background)

                        ForEach(section.models) { model in
                            if model.isSelectable {
                                Button {
                                    Haptics.selection()
                                    model.onSelect()
                                    onDismiss()
                                } label: {
                                    HStack(spacing: LAASpacing.x3) {
                                        Color.clear.frame(width: 8, height: 8).accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: model.title)
                                                .laaTextStyle(.body)
                                                .fontWeight(model.isCurrent ? .semibold : .regular)
                                                .foregroundStyle(LAAColor.text)
                                            Text(verbatim: model.subtitle)
                                                .laaTextStyle(.note)
                                                .foregroundStyle(LAAColor.secondaryText)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: LAASpacing.x2)
                                        if model.isCurrent {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(LAAColor.link)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(LAATactilePressButtonStyle())
                                .accessibilityAddTraits(model.isCurrent ? .isSelected : [])
                                .listRowBackground(LAAColor.background)
                            } else {
                                HStack(spacing: LAASpacing.x3) {
                                    Color.clear.frame(width: 8, height: 8).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: model.title)
                                            .laaTextStyle(.secondary)
                                            .fontWeight(.medium)
                                            .foregroundStyle(LAAColor.text)
                                        Text(verbatim: model.subtitle)
                                            .laaTextStyle(.note)
                                            .foregroundStyle(LAAColor.secondaryText)
                                            .lineLimit(2)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .listRowBackground(LAAColor.background)
                            }
                        }
                    } header: {
                        Text(verbatim: section.headerTitle)
                    } footer: {
                        if let footerNote = section.footerNote, !footerNote.isEmpty {
                            Text(verbatim: footerNote)
                                .laaTextStyle(.note)
                                .foregroundStyle(section.readiness == "blocked" ? LAAColor.attention : LAAColor.secondaryText)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: snapshot.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem {
                    LAACloseButton(action: onDismiss)
                        .accessibilityIdentifier("laa.atelier.engine.close")
                }
            }
        }
        .tint(LAAColor.link)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif

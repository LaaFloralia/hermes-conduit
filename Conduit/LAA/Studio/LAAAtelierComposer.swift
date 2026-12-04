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

private struct LAAAtelierEnginePickerSnapshot: Identifiable {
    struct ModelRow: Identifiable {
        let id: String
        let label: String
        let isSelectable: Bool
        let isCurrent: Bool
        let onSelect: @MainActor () -> Void
    }

    struct EngineSection: Identifiable {
        let id: String
        let label: String
        let readiness: String
        let statusText: String
        let balanceText: String?
        let note: String?
        let costNote: String?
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
            TextField(String("どんな作品を作りますか？"), text: limitedPrompt, axis: .vertical)
                .lineLimit(desktop ? 2...6 : 1...5)
                .laaTextStyle(.body)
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
        LAAComposerControlsRow(spacing: LAASpacing.x2) {
            gear
            LAAWrapRow(spacing: LAASpacing.x2, lineSpacing: LAASpacing.x2) {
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

    private var mediaCapsuleButton: some View {
        Button {
            Haptics.selection()
            focused.wrappedValue = false
            mediaSheet = buildMediaPickerSnapshot()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode?.symbol ?? "photo")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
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
            .contentShape(Capsule())
            .laaGlassSelection(
                step: .plain,
                tone: .stone,
                seed: 0,
                motion: .frozen(elapsed: nil, light: nil),
                cornerRadius: LAAAtelierCapsuleMetrics.radius
            )
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: "Media"))
        .accessibilityValue(Text(verbatim: mode?.label ?? ""))
        .accessibilityHint(Text(verbatim: "生成する種類を変更"))
        .accessibilityIdentifier("laa.atelier.media")
    }

    private var engineCapsuleButton: some View {
        let display = modelLabel ?? engine?.label ?? "Engine"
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
                    Image(systemName: "cpu")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(verbatim: display)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                LAAAtelierCapsuleMetrics.chevron()
            }
            .laaTextStyle(.secondary)
            .padding(.horizontal, LAASpacing.x3)
            .frame(minHeight: LAAAtelierCapsuleMetrics.height)
            .contentShape(Capsule())
            .laaGlassSelection(
                step: .plain,
                tone: .stone,
                seed: 0,
                motion: .frozen(elapsed: nil, light: nil),
                cornerRadius: LAAAtelierCapsuleMetrics.radius
            )
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(mode?.engines.isEmpty != false)
        .accessibilityLabel(Text(verbatim: "Engine"))
        .accessibilityValue(Text(verbatim: [engine.map(engineTitle), modelLabel].compactMap { $0 }.joined(separator: ", ")))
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
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: source?.firstLine ?? (sourceWorks.isEmpty ? "このプロジェクトに元作品がありません" : "元作品を選ぶ"))
                    .lineLimit(1)
                    .foregroundStyle(sourceWorks.isEmpty ? LAAColor.secondaryText : LAAColor.text)
                LAAAtelierCapsuleMetrics.chevron()
            }
            .laaTextStyle(.secondary)
            .padding(.horizontal, LAASpacing.x3)
            .frame(minHeight: LAAAtelierCapsuleMetrics.height)
            .contentShape(Capsule())
            .laaGlass(in: Capsule())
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
                    LAASectionHeader("Engines")
                    ForEach(mode?.engines ?? []) { engine in
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            Text(verbatim: engineTitle(engine))
                                .laaTextStyle(.body)
                                .foregroundStyle(markColor(engine))
                            if let balanceText = formattedBalance(engine) { engineDetail(balanceText) }
                            if let note = engine.note { engineDetail(note) }
                            if let cost = engine.cost?.note { engineDetail(cost) }
                            if !engine.checkedAt.isEmpty {
                                engineDetail("\(snapshot.atelierChecksAreCached ? cachedCheck : "確認日時"): \(engine.checkedAt)")
                            }
                            ForEach(engine.models) { engineDetail($0.label) }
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
            let models = engine.models.map { model in
                let selectable = engine.selectable && engine.selectableModel(model, kind: session.kind)
                return LAAAtelierEnginePickerSnapshot.ModelRow(
                    id: "\(engine.id):\(model.id)",
                    label: model.label,
                    isSelectable: selectable,
                    isCurrent: session.provider == engine.id && session.model == model.id,
                    onSelect: { session.chooseEngine(engine.id, model: model.id) }
                )
            }
            return LAAAtelierEnginePickerSnapshot.EngineSection(
                id: engine.id,
                label: engine.label,
                readiness: engine.readiness,
                statusText: readinessStatusText(engine),
                balanceText: formattedBalance(engine),
                note: engine.note,
                costNote: engine.cost?.note,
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
                                    Image(systemName: item.symbol)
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
                        }
                    } header: {
                        Text(verbatim: group.title)
                    }
                }
            }
            .listStyle(.insetGrouped)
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

private struct LAAAtelierEnginePickerSheet: View {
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
                    }
                }
                if snapshot.sections.isEmpty {
                    Section {
                        Text(verbatim: "選べる生成エンジンがありません。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: section.label)
                                        .laaTextStyle(.body)
                                        .fontWeight(section.isDefaultSelected ? .semibold : .regular)
                                        .foregroundStyle(section.selectable || section.isDefaultSelected ? LAAColor.text : LAAColor.secondaryText)
                                    Text(verbatim: [section.statusText, section.balanceText].compactMap { $0 }.joined(separator: " · "))
                                        .laaTextStyle(.note)
                                        .foregroundStyle(section.readiness == "blocked" ? LAAColor.attention : LAAColor.secondaryText)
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
                                            Text(verbatim: model.label)
                                                .laaTextStyle(.body)
                                                .fontWeight(model.isCurrent ? .semibold : .regular)
                                                .foregroundStyle(LAAColor.text)
                                            Text(verbatim: "モデルを指定")
                                                .laaTextStyle(.note)
                                                .foregroundStyle(LAAColor.secondaryText)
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
                            } else {
                                HStack(spacing: LAASpacing.x3) {
                                    Color.clear.frame(width: 8, height: 8).accessibilityHidden(true)
                                    Text(verbatim: model.label)
                                        .laaTextStyle(.secondary)
                                        .foregroundStyle(LAAColor.secondaryText)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    } header: {
                        Text(verbatim: section.label)
                    } footer: {
                        let lines = [section.note, section.costNote].compactMap { $0 }.filter { !$0.isEmpty }
                        if !lines.isEmpty {
                            Text(verbatim: lines.joined(separator: "\n"))
                                .laaTextStyle(.note)
                                .foregroundStyle(section.readiness == "blocked" ? LAAColor.attention : LAAColor.secondaryText)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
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

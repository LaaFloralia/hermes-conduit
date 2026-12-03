#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAAtelierComposer: View {
    @Environment(\.laaDesktop) private var desktop
    @Bindable var session: LAAAtelierSession
    let snapshot: LAAStudioSnapshot
    let capability: LAAAtelierCapability
    let sourceWorks: [LAAAtelierWorkItem]
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void
    @State private var options = false

    private var mode: LAAAtelierCapability.Media? { session.selectedMedia(in: capability) }
    private var engine: LAAAtelierCapability.Engine? { mode?.engines.first { $0.id == session.provider } }
    private var usesAspect: Bool { mode?.kind == "image" || mode?.kind == "video" }
    private var modelLabel: String? { engine?.models.first { $0.id == session.model }?.label }
    private var engineUnavailable: Bool {
        guard session.engineWasChosen else { return false }
        guard let engine, engine.selectable else { return true }
        return session.model.map { id in !engine.models.contains { $0.id == id && engine.selectableModel($0, kind: session.kind) } } ?? false
    }
    private var cachedCheck: String { localized("Last checked · cached", japanese: "前回の確認（キャッシュ）") }
    private var unavailableCopy: String { localized("Selected engine unavailable. Choose another engine.", japanese: "選択したエンジンを利用できません。別のエンジンを選んでください。") }
    private var autoAspectLabel: String {
        if capability.media == nil, let legacyAspect = capability.aspects.first { return "Auto · \(legacyAspect) on this Mac" }
        return "Auto"
    }
    private var source: LAAAtelierWorkItem? { sourceWorks.first { $0.asset.id == session.sourceAssetID } }
    private var targets: [String] { LAAAtelierGenerate.targets(for: source?.asset.kind ?? "") }
    private var verifyOnMac: String { localized("Verify on Mac", japanese: "Macで確認") }
    private func localized(_ english: String, japanese: String) -> String {
        AppLocalization.formattingLocale.language.languageCode?.identifier == "ja" ? japanese : english
    }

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
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            if mode?.kind == "upscale" { sourcePicker }
            TextField(String("どんな作品を作りますか？"), text: limitedPrompt, axis: .vertical)
                .lineLimit(desktop ? 3...6 : 2...5)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .padding(.horizontal, LAASpacing.x2)
                .padding(.vertical, LAASpacing.x2)
                .focused(focused)
                .accessibilityIdentifier("laa.atelier.prompt")
            if engineUnavailable {
                engineDetail(unavailableCopy).accessibilityIdentifier("laa.atelier.engine.unavailable")
            } else if snapshot.atelierChecksAreCached {
                engineDetail(cachedCheck).accessibilityIdentifier("laa.atelier.engine.cached")
            }
            if mode?.lane == "studio" {
                Text(verbatim: localized("Astrantia on the Mac authors this; approvals appear there.",
                                          japanese: "MacのAstrantiaで制作し、承認もそこで行います。"))
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            if session.prompt.utf16.count > 5000 {
                Text(verbatim: "\(session.prompt.utf16.count) / 6,000")
                    .laaTextStyle(.secondary).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("laa.atelier.prompt.count")
            }
            ViewThatFits(in: .horizontal) {
                controlRow(compact: false)
                controlRow(compact: true)
            }
        }
        .padding(.horizontal, LAASpacing.x2)
        .padding(.vertical, LAASpacing.x2)
        .laaComposerGlass(in: RoundedRectangle(cornerRadius: LAARadius.card), interactive: false)
        .laaComposerGlassGroup()
        .onChange(of: capability, initial: true) { _, current in session.updateCapability(current) }
    }

    private func controlRow(compact: Bool) -> some View {
        let metrics = LAAButtonMetrics.chromeIcon
        return HStack(spacing: LAASpacing.x1) {
            mediaMenu(compact: compact)
            engineMenu(compact: compact)
            Spacer(minLength: 0)
            gear
            Button(action: submit) {
                Text(verbatim: "Create").padding(.horizontal, LAASpacing.x2)
                    .foregroundStyle(LAAColor.filledButtonText)
                    .frame(minWidth: metrics.visual, minHeight: metrics.visual)
                    .background(LAAColor.filledButton, in: RoundedRectangle(cornerRadius: LAARadius.button))
                    .frame(minWidth: metrics.hit, minHeight: metrics.hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAATactilePressButtonStyle())
            .disabled(!session.canSubmit(snapshot))
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("laa.atelier.submit")
        }
    }

    private func mediaMenu(compact: Bool) -> some View {
        Menu {
            ForEach(capability.mediaOptions) { media in
                Button { session.chooseKind(media.kind, capability: capability) } label: {
                    Label { Text(verbatim: media.label) } icon: { Image(systemName: media.symbol) }
                }
                .accessibilityIdentifier("laa.atelier.kind.\(media.kind)")
            }
        } label: {
            menuLabel(compact ? nil : mode?.label ?? "Media", symbol: mode?.symbol ?? "photo.on.rectangle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityLabel(Text(verbatim: "Media"))
        .accessibilityValue(Text(verbatim: mode?.label ?? ""))
        .accessibilityIdentifier("laa.atelier.media")
    }

    private func engineMenu(compact: Bool) -> some View {
        Menu {
            ForEach(mode?.engines ?? []) { engine in
                Section {
                    Button { session.chooseEngine(engine.id) } label: {
                        if session.provider == engine.id && session.model == nil {
                            Label { Text(verbatim: engineTitle(engine)) } icon: { Image(systemName: "checkmark") }
                        } else { Text(verbatim: engineTitle(engine)) }
                    }
                    .disabled(!engine.selectable)
                    .accessibilityIdentifier("laa.atelier.provider.\(engine.id)")
                    if engine.readiness == "blocked", let note = engine.note { Text(verbatim: note) }
                    ForEach(engine.models) { model in
                        if engine.selectable && engine.selectableModel(model, kind: session.kind) {
                            Button { session.chooseEngine(engine.id, model: model.id) } label: {
                                if session.provider == engine.id && session.model == model.id {
                                    Label { Text(verbatim: model.label) } icon: { Image(systemName: "checkmark") }
                                } else { Text(verbatim: model.label) }
                            }
                        } else { Text(verbatim: model.label) }
                    }
                    if let balance = engine.balance(snapshotCached: snapshot.atelierChecksAreCached) { Text(verbatim: balanceTitle(balance)) }
                }
            }
        } label: {
            HStack(spacing: LAASpacing.x1) {
                if let engine { Text(verbatim: engine.mark).foregroundStyle(markColor(engine)) }
                menuLabel(compact ? nil : modelLabel ?? engine?.label ?? "Engine", symbol: engine == nil ? "cpu" : nil, hitTarget: false)
            }.frame(minWidth: LAAButtonMetrics.chromeIcon.hit, minHeight: LAAButtonMetrics.chromeIcon.hit)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(LAATactileButtonStyle())
        .disabled(mode?.engines.isEmpty != false)
        .accessibilityLabel(Text(verbatim: "Engine"))
        .accessibilityValue(Text(verbatim: [engine.map(engineTitle), modelLabel].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityIdentifier("laa.atelier.engine")
    }

    private func menuLabel(_ title: String?, symbol: String?, hitTarget: Bool = true) -> some View {
        HStack(spacing: LAASpacing.x1) {
            if let symbol { Image(systemName: symbol) }
            if let title { Text(verbatim: title).fixedSize() }
            Image(systemName: "chevron.down").laaTextStyle(.secondary)
        }
        .laaTextStyle(.secondary)
        .foregroundStyle(LAAColor.text)
        .frame(minWidth: hitTarget ? LAAButtonMetrics.chromeIcon.hit : nil,
               minHeight: hitTarget ? LAAButtonMetrics.chromeIcon.hit : nil)
        .contentShape(Rectangle())
    }

    private var gear: some View {
        // The composer already supplies the one glass surface behind its controls.
        let control = LAAChromeIconButton(systemName: "gearshape", label: "Options", identifier: "laa.atelier.options",
                                          onGlass: true) {
            focused.wrappedValue = false; options = true
        }
        .accessibilityValue(Text(verbatim: [session.aspect ?? "Auto", session.stylePack].compactMap { $0 }.joined(separator: ", ")))
        return Group {
            if desktop {
                control.popover(isPresented: $options, arrowEdge: .bottom) { optionsPanel }
            } else {
                control.sheet(isPresented: $options) {
                    optionsPanel.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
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
            Label { Text(verbatim: source?.firstLine ?? (sourceWorks.isEmpty ? "No source work in this project" : "Choose source work")).lineLimit(1) }
                icon: { Image(systemName: "photo.on.rectangle") }
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.link).laaControlHitTarget()
        }
        .buttonStyle(LAATactileButtonStyle())
        .disabled(sourceWorks.isEmpty)
        .accessibilityIdentifier("laa.atelier.source")
    }

    private var optionsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                HStack {
                    LAASectionHeader("Options")
                    Spacer(minLength: 0)
                    Button { options = false } label: { Text(verbatim: "Done").laaControlHitTarget() }
                        .buttonStyle(LAATactileButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("laa.atelier.options.done")
                }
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
                    if targets.isEmpty { Text(verbatim: "Choose a source work first.").laaTextStyle(.secondary) }
                    LAAMacFlowLayout(spacing: LAASpacing.x1) {
                        ForEach(targets, id: \.self) { target in
                            option(target.uppercased(), selected: session.target == target, id: "target.\(target)") { session.target = target }
                        }
                    }
                }
                LAASectionHeader("Engines")
                ForEach(mode?.engines ?? []) { engine in
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: engineTitle(engine)).laaTextStyle(.body).foregroundStyle(markColor(engine))
                        if let note = engine.note { engineDetail(note) }
                        if let cost = engine.cost?.note { engineDetail(cost) }
                        if let balance = engine.balance(snapshotCached: snapshot.atelierChecksAreCached) { engineDetail(balanceTitle(balance)) }
                        if !engine.checkedAt.isEmpty {
                            engineDetail("\(snapshot.atelierChecksAreCached ? cachedCheck : localized("Checked", japanese: "確認日時")): \(engine.checkedAt)")
                        }
                        ForEach(engine.models) { engineDetail($0.label) }
                    }
                    LAAListDivider()
                }
            }
            .padding(LAASpacing.horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: desktop ? LAADesktopMetrics.listMinWidth : nil,
               minHeight: desktop ? LAASheetSize.picker.height : nil)
        .background(LAAColor.background)
    }

    private func engineTitle(_ engine: LAAAtelierCapability.Engine) -> String {
        "\(engine.mark) \(engine.label)" + (snapshot.atelierChecksAreCached ? " · \(cachedCheck)" : engine.readiness == "unknown" ? " · \(verifyOnMac)" : "")
    }

    private func balanceTitle(_ balance: LAAAtelierCapability.Engine.Balance) -> String {
        let freshness = balance.isLive ? localized("Live", japanese: "現在") : localized("Last reported", japanese: "前回の報告")
        return "\(balance.credits.formatted()) credits · \(freshness)"
    }

    private func markColor(_ engine: LAAAtelierCapability.Engine) -> Color {
        if snapshot.atelierChecksAreCached { return LAAColor.secondaryText }
        return engine.readiness == "ready" ? LAAColor.link : engine.readiness == "unknown" ? LAAColor.secondaryText : LAAColor.attention
    }

    private func engineDetail(_ text: String) -> some View {
        Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
    }

    private func option(_ name: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: name).studioFilterChip(selected: selected).laaControlHitTarget() }
            .buttonStyle(LAATactileButtonStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("laa.atelier.\(id)")
    }
}
#endif

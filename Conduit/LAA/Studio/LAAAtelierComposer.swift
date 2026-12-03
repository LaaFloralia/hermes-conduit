#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAAtelierComposer: View {
    @Environment(\.laaDesktop) private var desktop
    @Bindable var session: LAAAtelierSession
    let snapshot: LAAStudioSnapshot
    let capability: LAAAtelierCapability
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void
    @State private var options = false

    private var limitedPrompt: Binding<String> {
        Binding(get: { session.prompt }, set: { value in
            // Use the wire limit (UTF-16 code units), without cutting a grapheme.
            if value.utf16.count <= 6000 { session.prompt = value; return }
            var remaining = 6000
            session.prompt = String(value.prefix { character in
                remaining -= String(character).utf16.count
                return remaining >= 0
            })
        })
    }

    var body: some View {
        if desktop {
            fields.padding(.bottom, LAASpacing.x2)
        } else {
            fields
                .padding(.horizontal, LAASpacing.x3)
                .padding(.vertical, LAASpacing.x2)
                .laaComposerGlass(in: RoundedRectangle(cornerRadius: LAARadius.card), interactive: false)
                .laaComposerGlassGroup()
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            TextField(String("どんな作品を作りますか？"), text: limitedPrompt, axis: .vertical)
                .lineLimit(desktop ? 3...6 : 2...5)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .padding(.horizontal, LAASpacing.x2)
                .padding(.vertical, LAASpacing.x2)
                .background(desktop ? LAAColor.subtleSurface : Color.clear,
                            in: RoundedRectangle(cornerRadius: LAARadius.medium))
                .focused(focused)
                .accessibilityIdentifier("laa.atelier.prompt")
            if session.prompt.utf16.count > 5000 {
                Text(verbatim: "\(session.prompt.utf16.count) / 6,000")
                    .laaTextStyle(.secondary).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("laa.atelier.prompt.count")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: LAASpacing.x1) { kinds; Spacer(minLength: 0); actions }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: LAASpacing.x1) { kinds }
                    HStack(spacing: LAASpacing.x1) { Spacer(minLength: 0); actions }
                }
            }
        }
    }

    private var kinds: some View {
        HStack(spacing: LAASpacing.x1) {
            kindButton("Image", id: "image")
            kindButton("Video", id: "video")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func kindButton(_ label: String, id: String) -> some View {
        Button { session.chooseKind(id, capability: capability) } label: {
            Text(verbatim: label).studioFilterChip(selected: session.kind == id, onGlass: !desktop)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.kind == id ? .isSelected : [])
        .accessibilityIdentifier("laa.atelier.kind.\(id)")
    }

    private var actions: some View {
        HStack(spacing: LAASpacing.x1) {
            Button { focused.wrappedValue = false; options = true } label: {
                Text(verbatim: session.generation(in: capability).aspect)
                    .studioFilterChip(selected: false, onGlass: !desktop)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "Options"))
            .accessibilityValue(Text(verbatim: session.generation(in: capability).aspect))
            .accessibilityIdentifier("laa.atelier.options")
            .popover(isPresented: $options, arrowEdge: .bottom) {
                optionsPanel
                    .presentationCompactAdaptation(.sheet)
            }
            Button(action: submit) { Text(verbatim: "Create") }
                .laaButton(.primary)
                .disabled(!session.canSubmit(snapshot))
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("laa.atelier.submit")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var optionsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                HStack {
                    LAASectionHeader("Options")
                    Spacer(minLength: 0)
                    Button { options = false } label: { Text(verbatim: "Done") }
                        .laaButton(.text).accessibilityIdentifier("laa.atelier.options.done")
                }
                LAASectionHeader("Aspect")
                LAAMacFlowLayout(spacing: LAASpacing.x1) {
                    ForEach(capability.aspects.filter { LAAAtelierGenerate.aspects.contains($0) }, id: \.self) { ratio in
                        let selected = session.generation(in: capability).aspect == ratio
                        Button { session.aspect = ratio } label: {
                            Text(verbatim: ratio).studioFilterChip(selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("laa.atelier.aspect.\(ratio)")
                    }
                }
                LAASectionHeader("Style Pack")
                LAAMacFlowLayout(spacing: LAASpacing.x1) {
                    styleButton("None", id: nil)
                    ForEach(capability.stylePacks.filter { $0.kinds.contains(session.kind) }) { pack in
                        styleButton(pack.name, id: pack.id)
                    }
                }
                LAASectionHeader("Provider")
                ForEach(capability.providers(for: session.kind)) { provider in
                    providerButton(provider)
                }
                if !capability.providers(for: session.kind).contains(where: \.selectable) {
                    Text(verbatim: "この形式で使える提供元をMacで確認してください。")
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
            .padding(LAASpacing.horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: desktop ? LAADesktopMetrics.listMinWidth : nil,
               minHeight: desktop ? 420 : nil)
        .background(LAAColor.background)
    }

    private func styleButton(_ name: String, id: String?) -> some View {
        Button { session.stylePack = id } label: {
            Text(verbatim: name).studioFilterChip(selected: session.stylePack == id)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.stylePack == id ? .isSelected : [])
        .accessibilityIdentifier("laa.atelier.style.\(id ?? "none")")
    }

    private func providerButton(_ provider: LAAAtelierCapability.Provider) -> some View {
        let selected = session.provider == provider.id
        return Button { session.provider = provider.id } label: {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: provider.label).laaTextStyle(.body)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                    Spacer(minLength: LAASpacing.x2)
                    Text(verbatim: provider.status).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                if let note = provider.note, !note.isEmpty {
                    Text(verbatim: note).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
            .padding(LAASpacing.x2)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .background { LAAListRowChrome(selected: selected, hovered: false) }
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!provider.selectable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.atelier.provider.\(provider.id)")
    }
}
#endif

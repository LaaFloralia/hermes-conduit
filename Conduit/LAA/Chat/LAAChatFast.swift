#if LAA_BUILD
import SwiftUI

/// What the chat composer's Fast capsule shows and offers. The value is the
/// speed Hermes reported for the chat on screen (`fast` and `service_tier`),
/// never the profile's configured tier; a choice is written for this chat
/// only (session-scoped `/fast`).
enum LAAChatFastControl {
    struct Display: Equatable {
        let speed: ModelSpeed
        /// The speeds the menu lists. Fewer than two means a press toggles
        /// 通常 ⇄ Fast; empty means the value is fixed.
        let choices: [ModelSpeed]
        /// Why it cannot be changed now, or nil.
        let lock: String?

        var on: Bool { speed != .normal }
        /// A press flips it; otherwise it opens a menu (choices, or the reason).
        var toggles: Bool { lock == nil && choices.count < 3 }
    }

    /// Nil hides the capsule: Hermes has not reported this chat's speed, or
    /// the model has no Fast to turn on.
    static func display(speed: ModelSpeed?, capability: ModelSpeedCapability?, sessionID: String?,
                        connected: Bool, writable: Bool, writing: Bool) -> Display? {
        guard let speed else { return nil }
        if let capability, !capability.fast, !capability.ultrafast, speed == .normal { return nil }
        let ultrafast = capability?.ultrafast == true || speed == .ultrafast
        let lock: String? = {
            guard sessionID != nil else { return "会話を始めると変更できます。" }
            guard connected else { return "Hermesに接続していません。" }
            guard writable else { return "この会話ではFastを変更できません。" }
            return writing ? "変更中です。" : nil
        }()
        return Display(speed: speed, choices: ultrafast ? [.normal, .fast, .ultrafast] : [.normal, .fast], lock: lock)
    }

    static func name(_ speed: ModelSpeed) -> String {
        switch speed {
        case .normal: return "Standard"
        case .fast: return "Fast"
        case .ultrafast: return "Ultrafast"
        }
    }

    /// The word on the capsule: 「Fast」 off or on, 「Ultrafast」 when it is.
    static func word(_ speed: ModelSpeed) -> String { speed == .ultrafast ? "Ultrafast" : "Fast" }

    /// The speed a press on a toggling capsule asks for.
    static func toggled(_ speed: ModelSpeed) -> ModelSpeed { speed == .normal ? .fast : .normal }

    /// The model's speed support from `model.options`, for the running model.
    static func capability(_ providers: [ProviderInfo], model: String?, provider: String?) -> ModelSpeedCapability? {
        guard let model, let provider, let row = providers.first(where: { $0.matches(provider) }) else { return nil }
        let wanted = model.lowercased()
        return row.speedCapabilities[model] ?? row.speedCapabilities.first { $0.key.lowercased() == wanted }?.value
    }
}

/// A chat whose model, effort and speed are fixed to a dedicated runtime (Muse 1
/// for contractor 薬用石鹸, restored 2026-12-07). Other employees cannot switch to it.
struct LAAChatFixedRuntime: Equatable {
    let model: String
    let provider: String
    let name: String
    let effort: String
    let speed: ModelSpeed
    let reason: String

    static let muse = LAAChatFixedRuntime(
        model: "muse", provider: "custom:laa-muse", name: "Muse", effort: "",
        speed: .normal, reason: "薬用石鹸はMuseで動きます。モデルは選べません。"
    )

    static let dots = LAAChatFixedRuntime(
        model: "dots", provider: "custom:laa-dots", name: "Dots", effort: "",
        speed: .normal, reason: "ChatGPTのDotsにテキストを送ります。機密情報は入力しないでください。"
    )

    static func of(profile: String) -> LAAChatFixedRuntime? {
        LAAStaff(profile: profile) == .monetDots ? .dots : nil
    }

    var fast: LAAChatFastControl.Display { .init(speed: speed, choices: [], lock: reason) }
}

/// Dedicated text jobs; changing this list never migrates an employee's existing schedule.
struct LAADotsRoutinesView: View {
    private struct Snapshot: Decodable {
        struct Row: Identifiable, Decodable {
            let id, name, cron: String
            let active: Bool
            let lastStatus, result: String?
            var schedule: String {
                let parts = cron.split(separator: " ")
                guard parts.count == 5, let minute = Int(parts[0]), let hour = Int(parts[1]) else { return cron }
                return (parts[4] == "1-5" ? "平日 " : "毎日 ") + String(format: "%02d:%02d JST", hour, minute)
            }
        }
        let connected: Bool
        let items: [Row]
    }

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Snapshot?
    @State private var busy = false
    @State private var title = ""
    @State private var prompt = ""
    @State private var weekdays = false
    @State private var time = Date()
    @State private var issue: String?
    private let path = "/v1/routines/dots"
    private var jst: TimeZone { TimeZone(identifier: "Asia/Tokyo") ?? .current }

    var body: some View {
        NavigationStack {
            Form {
                if let issue { Text(verbatim: issue) }
                if let snapshot {
                    if !snapshot.connected { Text(verbatim: "Dotsは未接続です。新規登録と再開は接続後に使えます。") }
                    Section {
                        TextField("Title", text: $title)
                        TextField("Task", text: $prompt, axis: .vertical)
                        DatePicker("Time · JST", selection: $time, displayedComponents: .hourAndMinute)
                            .environment(\.timeZone, jst)
                        Toggle(isOn: $weekdays) { Text(verbatim: "平日のみ") }
                        Text(verbatim: "毎日または平日の指定時刻に、入力した本文をChatGPTのDotsに送ります。機密情報は含めないでください。")
                        Button("Schedule") {
                            var calendar = Calendar(identifier: .gregorian)
                            calendar.timeZone = jst
                            let value = String(format: "%02d:%02d", calendar.component(.hour, from: time), calendar.component(.minute, from: time))
                            Task { await update(["name": title, "prompt": prompt, "time": value, "weekdays": weekdays]) }
                        }
                        .disabled(!snapshot.connected || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ForEach(snapshot.items) { row in
                        Section {
                            Text(verbatim: row.schedule)
                            if let last = row.lastStatus { Text(verbatim: last) }
                            if let result = row.result { Text(verbatim: result).textSelection(.enabled) }
                            Button(row.active ? AppLocalization.string("Pause") : AppLocalization.string("Resume")) {
                                Task { await update(["id": row.id, "active": !row.active]) }
                            }.disabled(!row.active && !snapshot.connected)
                        } header: { Text(verbatim: row.name) }
                    }
                } else if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle(Text(verbatim: "Dots · Routines"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Refresh") { Task { await update() } }.disabled(busy) }
            }
            .task { await update() }
        }
    }

    @MainActor private func update(_ fields: [String: Any]? = nil) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            if let fields {
                let response: LAABridgeResponse<Snapshot> = try await bridge.request(method: "POST", path: path,
                    jsonBody: JSONSerialization.data(withJSONObject: fields), idempotencyKey: .init())
                snapshot = response.data
                if fields["prompt"] != nil { title = ""; prompt = "" }
            } else {
                let fresh: Snapshot = try await bridge.read(path)
                snapshot = fresh
            }
        } catch {
            issue = "登録状態を確認できません。再送せず、Refreshで一覧を確認してください。"
        }
    }
}

/// The Fast capsule's face, shared by Work's session row and Chat's composer:
/// the bolt and its word on the same 36 pt glass as the model and effort.
struct LAAFastCapsuleLabel: View {
    let on: Bool
    var word = "Fast"
    var changing = false
    var pressable = true

    var body: some View {
        HStack(spacing: LAASpacing.x1) {
            if changing { Text(verbatim: "Changing").laaTextStyle(.note) }
            Image(systemName: on ? "bolt.fill" : "bolt")
                .font(.system(size: 13, weight: .semibold))
            Text(verbatim: word)
        }
        .laaTextStyle(.secondary)
        .foregroundStyle(on ? LAAColor.link : LAAColor.secondaryText)
        .padding(.horizontal, LAASpacing.x3).frame(minHeight: 36)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .conduitGlassControl(cornerRadius: 18, tint: pressable ? LAAColor.link.opacity(0.06) : .clear,
                             interactive: pressable)
    }
}

/// Chat's Fast capsule: a press toggles 通常 ⇄ Fast; with Ultrafast on offer
/// it opens the three speeds. When nothing can be chosen the menu still
/// opens and says why (owner, 2026-11-11).
struct LAAChatFastCapsule: View {
    let display: LAAChatFastControl.Display
    var changing = false
    let identifier: String
    let choose: (ModelSpeed) -> Void

    private var label: some View {
        LAAFastCapsuleLabel(on: display.on, word: LAAChatFastControl.word(display.speed),
                            changing: changing, pressable: display.lock == nil)
    }

    var body: some View {
        Group {
            if display.toggles {
                Button { choose(LAAChatFastControl.toggled(display.speed)) } label: { label }
                    .buttonStyle(.plain)
            } else {
                Menu {
                    if let lock = display.lock { LAAMenuReason(text: lock) }
                    Section {
                        ForEach(display.choices) { speed in
                            Button { choose(speed) } label: {
                                if speed == display.speed {
                                    Label { Text(verbatim: LAAChatFastControl.name(speed)) } icon: { Image(systemName: "checkmark") }
                                } else {
                                    Text(verbatim: LAAChatFastControl.name(speed))
                                }
                            }
                            .disabled(display.lock != nil || speed == display.speed)
                            .accessibilityIdentifier(identifier + "." + speed.rawValue)
                        }
                    }
                } label: { label }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .accessibilityLabel(Text(verbatim: "Fast Mode"))
        .accessibilityValue(Text(verbatim: LAAChatFastControl.name(display.speed)))
        .accessibilityHint(Text(verbatim: display.lock ?? "Change Speed"))
        .accessibilityIdentifier(identifier)
    }
}
#endif

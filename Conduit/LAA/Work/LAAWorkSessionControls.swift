#if LAA_BUILD
import SwiftUI

/// Whether the Fast pill appears and whether it may be pressed. The daemon's
/// `observedFast` says the model has a Fast value at all; the Bridge's
/// `capabilities.fast` says this session may change it.
enum LAAWorkFastControl {
    struct Display: Equatable {
        /// The value in hand: the live one while observing, else the last one.
        let value: Bool
        /// False when the daemon could not be reached, so the value is history.
        let current: Bool
        let canToggle: Bool
    }

    static func display(observing: Bool, observed: Bool?, capable: Bool?) -> Display? {
        guard let observed else { return nil }
        guard observing else { return Display(value: observed, current: false, canToggle: false) }
        return Display(value: observed, current: true, canToggle: capable == true)
    }

    static func valueText(_ display: Display) -> String {
        let state = display.value ? "On" : "Off"
        return display.current ? state : "Last Verified: " + state
    }

    static func hint(_ display: Display) -> String {
        if display.current { return display.canToggle ? "Fastの切り替え" : "開始後は変更できません" }
        return "最後に確認した値です。現在値は未確認です。"
    }
}

/// The session's model · effort and Fast pills, on the same Liquid Glass as the
/// new-session sheet. They sit in the composer's one row; only actions the
/// Bridge and its Paseo daemon advertise are interactive, and the applied
/// values come from the daemon, never from the request that started the
/// session.
struct LAAWorkSessionControls: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let session: LAAWorkSession
    let options: LAAWorkSessionOptions?
    @Binding var changing: Bool
    @Binding var changingFast: Bool
    @Binding var notice: String?
    let refresh: () async -> Void
    /// Which capsule says 変更中 while `changing`.
    @State private var changingWhat: Change = .effort
    private enum Change { case model, effort }

    private var applied: String? { LAAWorkSessionStyle.appliedModel(session, options: options) }
    private var currentEffort: String? { session.observed?.effort }
    private var currentModel: String? { session.observed?.model }
    /// The model half of the pill. The effort is its own half beside it, so
    /// it never truncates away with a long model name.
    private var modelName: String? {
        guard applied != nil else { return nil }
        return LAAWorkSessionStyle.modelName(currentModel, provider: session.observed?.provider, options: options)
            ?? LAAWorkSessionStyle.providerName(session.observed?.provider, model: currentModel)
    }
    private var mismatch: LAAWorkSessionStyle.Mismatch? { LAAWorkSessionStyle.mismatch(session, options: options) }
    /// A model the table does not list still shows its applied effort,
    /// checked and not offered, rather than an empty menu.
    private var choices: [String] {
        let listed = LAAWorkSessionStyle.effortChoices(session, options: options)
        return listed.isEmpty ? (currentEffort.map { [$0] } ?? []) : listed
    }
    /// Keep the full canonical switching catalog visible; cross-provider or
    /// policy-ineligible entries stay listed and disabled with an explicit reason
    /// rather than disappearing silently.
    private var models: [LAAWorkModelSelection.Model] {
        LAAWorkModelSelection.models(options?.switchingOptions)
    }
    /// False when the last read could not reach Paseo. The value we hold is then
    /// the last confirmed one, not the current setting.
    private var observing: Bool { session.observation?.available != false }
    private var modelText: String? { applied.map { observing ? $0 : "Last Verified: " + $0 } }
    private var stopped: Bool { ["stopped", "stop_unconfirmed"].contains(session.phase) }
    private var canChangeEffort: Bool {
        sharedLock == nil && session.capabilities?.effort == true && choices.count > 1
    }
    private var hasSwitchableModel: Bool {
        models.contains { $0.id != chosen?.id && targetProfile($0) != nil && switchDisabledReason(for: $0) == nil }
    }
    private var canChangeModel: Bool {
        sharedLock == nil && session.persistent != true && hasSwitchableModel
    }
    private var fast: LAAWorkFastControl.Display? {
        LAAWorkFastControl.display(observing: observing, observed: session.observedFast,
                                   capable: session.capabilities?.fast)
    }

    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            if let modelText, let modelName, let currentEffort { pickers(modelText, name: modelName, effort: currentEffort) }
            if let fast { fastPill(fast) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.session.settings")
    }

    /// Why nothing in a menu can be chosen, in one line, so a tap always
    /// answers instead of doing nothing (owner, 2026-11-11).
    private var sharedLock: String? {
        if !observing { return "最後に確認した値です。現在値は未確認です。" }
        if stopped { return "停止したセッションは変更できません。" }
        if changing || session.modelSwitch != nil { return "モデルを引き継ぎ中です。" }
        if session.needsDecision { return "判断に回答してから変更できます。" }
        if ["running", "starting"].contains(session.phase) { return "実行が終わってから変更できます。" }
        return nil
    }
    private var modelLock: String? {
        if let sharedLock { return sharedLock }
        if session.persistent == true { return "Persistent Sessionではモデルを変更できません。" }
        if session.capabilities?.model != true && session.capabilities?.providerSwitch != true { return "このセッションではモデルを変更できません。" }
        if !hasSwitchableModel { return "切り替えられるモデルがありません。" }
        return nil
    }
    private var effortLock: String? {
        if let sharedLock { return sharedLock }
        if session.capabilities?.effort != true { return "このセッションでは推論を変更できません。" }
        if choices.count < 2 { return "このモデルで選べる推論はこれだけです。" }
        return nil
    }

    /// Model and effort, each its own capsule and menu (LAAModelEffortPickers,
    /// also in the new-session sheet, the task form and Chat). The model menu
    /// holds one section per harness (D-21 E): the running harness first with
    /// the models a model change reaches, then the other harnesses' models,
    /// which hand the conversation over (a provider switch). What cannot be
    /// changed stays listed and disabled, with the reason at the top.
    private var ownModels: [LAAWorkModelSelection.Model] {
        models.filter { $0.provider == session.observed?.provider }
    }
    private var chosen: LAAWorkModelSelection.Model? {
        ownModels.first { $0.model == currentModel }
    }
    /// Muse stays listed, disabled with its reason, until it can run (owner,
    /// 2026-11-23), under its own harness.
    private var harnessGroups: [LAAWorkModelSelection.HarnessGroup] {
        LAAWorkModelSelection.harnesses(models, picker: options?.switchingOptions).filter { !$0.fast }
    }
    private var reportedHarness: LAAHarness? {
        LAAHarness.sessionHarness(for: session)
    }
    /// The section the session runs in: the one holding its model whose
    /// harness is the one the daemon reports (DSH's Orchestrator for a `dsh`
    /// session), else the first holding its model.
    private var currentGroup: LAAWorkModelSelection.HarnessGroup? {
        // Resolve once, not once per menu entry during pane relayout.
        guard let chosenID = chosen?.id else { return nil }
        let kind = reportedHarness?.kind
        let holding = harnessGroups.filter { group in group.models.contains { $0.id == chosenID } }
        return holding.first { $0.harness.kind == kind } ?? holding.first
    }
    /// The harness the session runs on: the session's resolved execution harness
    /// first (matching its catalog section if present), else the group's own.
    private var harness: LAAHarness? {
        if let reported = reportedHarness {
            return harnessGroups.first { $0.harness.kind == reported.kind }?.harness ?? reported
        }
        return currentGroup?.harness
    }

    private func pickers(_ modelText: String, name: String, effort: String) -> some View {
        let catalogModels = models
        let groups = LAAWorkModelSelection.harnesses(catalogModels, picker: options?.switchingOptions).filter { !$0.fast }
        let observedProvider = session.observed?.provider
        let activeChosen = catalogModels.first { $0.provider == observedProvider && $0.model == currentModel }
        let reported = reportedHarness
        let activeGroup: LAAWorkModelSelection.HarnessGroup? = {
            guard let chosenID = activeChosen?.id else { return nil }
            let kind = reported?.kind
            let holding = groups.filter { group in group.models.contains { $0.id == chosenID } }
            return holding.first { $0.harness.kind == kind } ?? holding.first
        }()
        let resolvedHarness: LAAHarness? = {
            if let reported {
                return groups.first { $0.harness.kind == reported.kind }?.harness ?? reported
            }
            return activeGroup?.harness
        }()
        let effortList = choices
        let offeredSet = LAAWorkSessionStyle.offeredEfforts(provider: observedProvider, model: currentModel, options: options)
        let activeMismatch = mismatch
        let lock = sharedLock
        let canEffort = lock == nil && session.capabilities?.effort == true && effortList.count > 1
        let canModelCap = session.capabilities?.model == true
        let canSwitchCap = session.capabilities?.providerSwitch == true
        let isPersistent = session.persistent == true
        let isChild = session.parentId != nil
        let isConfidential = session.confidential == true
        let chosenID = activeChosen?.id
        let hasSwitchable = catalogModels.contains { item in
            item.id != chosenID
                && Self.targetProfile(item, observedProvider: observedProvider, currentEffort: currentEffort,
                                      canChangeModel: canModelCap, canSwitchProvider: canSwitchCap) != nil
                && Self.switchDisabledReason(for: item, observedProvider: observedProvider, canChangeModel: canModelCap,
                                             canSwitchProvider: canSwitchCap, persistent: isPersistent,
                                             isChild: isChild, confidential: isConfidential) == nil
        }
        let resolvedModelLock: String? = {
            if let lock { return lock }
            if isPersistent { return "Persistent Sessionではモデルを変更できません。" }
            if !canModelCap && !canSwitchCap { return "このセッションではモデルを変更できません。" }
            if !hasSwitchable { return "切り替えられるモデルがありません。" }
            return nil
        }()
        let resolvedEffortLock: String? = {
            if let lock { return lock }
            if session.capabilities?.effort != true { return "このセッションでは推論を変更できません。" }
            if effortList.count < 2 { return "このモデルで選べる推論はこれだけです。" }
            return nil
        }()
        let targetIDs = groups.flatMap(\.models).map { item in
            Self.targetProfile(item, observedProvider: observedProvider, currentEffort: currentEffort,
                               canChangeModel: canModelCap, canSwitchProvider: canSwitchCap)?.id ?? ""
        }.joined(separator: ",")
        let offeredFlags = effortList.map { offeredSet.contains($0) ? "1" : "0" }.joined()
        return LAAModelEffortPickers(
            harness: resolvedHarness,
            model: currentModel, provider: observedProvider, effort: isPersistent ? nil : effort,
            name: name,
            current: observing, attention: activeMismatch != nil, changingModel: (changing && changingWhat == .model) || session.modelSwitch != nil,
            changingEffort: changing && changingWhat != .model, effortFixed: isPersistent || effortList.count < 2, identifier: "work.session",
            modelValueSuffix: activeMismatch.map { "、依頼 " + $0.requested },
            modelHint: resolvedModelLock ?? "Change Model", effortHint: resolvedEffortLock ?? "Change Effort",
            placeholder: isPersistent ? "∞" : nil,
            menuKey: [LAAWorkModelSelection.menuDigest(groups), chosenID ?? "", activeGroup?.id ?? "", currentEffort ?? "",
                      effortList.joined(separator: ","), "\(canEffort)", activeMismatch?.requested ?? "", activeMismatch?.running ?? "",
                      "\(isPersistent)\(isChild)\(isConfidential)\(canModelCap)\(canSwitchCap)",
                      offeredFlags, targetIDs]
                .joined(separator: "\u{1E}"),
            sheetBuilder: .init {
                var notices: [LAAModelPickerSnapshot.Notice] = []
                if let activeMismatch {
                    let detail = activeMismatch.seen.map { "（\($0)）" } ?? ""
                    notices.append(.init(id: "mismatch",
                                         text: "依頼 \(activeMismatch.requested) → 実行 \(activeMismatch.running)\(detail)",
                                         isAttention: true))
                }
                return LAAWorkModelSelection.pickerSnapshot(
                    groups: groups,
                    current: activeGroup,
                    chosen: activeChosen,
                    identifier: "work.session.harness",
                    notices: notices,
                    lock: resolvedModelLock,
                    handsOver: true,
                    disabled: { item in
                        !item.available || item.id == chosenID
                            || Self.targetProfile(item, observedProvider: observedProvider, currentEffort: currentEffort,
                                                  canChangeModel: canModelCap, canSwitchProvider: canSwitchCap) == nil
                            || Self.switchDisabledReason(for: item, observedProvider: observedProvider, canChangeModel: canModelCap,
                                                         canSwitchProvider: canSwitchCap, persistent: isPersistent,
                                                         isChild: isChild, confidential: isConfidential) != nil
                    },
                    disabledReason: { item in
                        Self.switchDisabledReason(for: item, observedProvider: observedProvider, canChangeModel: canModelCap,
                                                  canSwitchProvider: canSwitchCap, persistent: isPersistent,
                                                  isChild: isChild, confidential: isConfidential)
                    },
                    pick: { _, model in changeModel(model) }
                )
            }
        ) {
            if let resolvedEffortLock { LAAMenuReason(text: resolvedEffortLock) }
            Section {
                ForEach(effortList, id: \.self) { choice in
                    LAAEffortMenu.Row(effort: choice, selected: choice == currentEffort) { change(choice) }
                        .disabled(!canEffort || choice == currentEffort || !offeredSet.contains(choice))
                }
            }
        }
    }

    /// A value Paseo can apply to this model. The daemon's current value is
    /// listed even when it is not (effortChoices), but never offered.
    private func offered(_ effort: String) -> Bool {
        LAAWorkSessionStyle.offeredEfforts(provider: session.observed?.provider, model: currentModel, options: options).contains(effort)
    }

    private func targetProfile(_ model: LAAWorkModelSelection.Model) -> LAAWorkSessionOptions.Profile? {
        Self.targetProfile(model, observedProvider: session.observed?.provider, currentEffort: currentEffort,
                           canChangeModel: session.capabilities?.model == true,
                           canSwitchProvider: session.capabilities?.providerSwitch == true)
    }

    static func targetProfile(_ model: LAAWorkModelSelection.Model, observedProvider: String?, currentEffort: String?,
                              canChangeModel: Bool, canSwitchProvider: Bool) -> LAAWorkSessionOptions.Profile? {
        let allowed = (model.provider == observedProvider && canChangeModel)
            || (model.provider != observedProvider && canSwitchProvider)
        let selectable = model.profiles.filter { $0.effort.lowercased() != "max" }
        guard allowed, !selectable.isEmpty else { return nil }
        if let carried = LAAEffort.carried(currentEffort, into: selectable.map(\.effort)),
           let match = selectable.first(where: { $0.effort == carried }) {
            return match
        }
        return selectable.first
    }

    private func switchDisabledReason(for model: LAAWorkModelSelection.Model) -> String? {
        Self.switchDisabledReason(
            for: model,
            observedProvider: session.observed?.provider,
            canChangeModel: session.capabilities?.model == true,
            canSwitchProvider: session.capabilities?.providerSwitch == true,
            persistent: session.persistent == true,
            isChild: session.parentId != nil,
            confidential: session.confidential == true
        )
    }

    static func switchDisabledReason(
        for model: LAAWorkModelSelection.Model,
        observedProvider: String?,
        canChangeModel: Bool,
        canSwitchProvider: Bool,
        persistent: Bool,
        isChild: Bool,
        confidential: Bool
    ) -> String? {
        if !model.available {
            return model.profiles.compactMap(\.unavailableReason).first ?? "現在利用できません。"
        }
        if persistent {
            return "Persistent Sessionではモデルを変更できません。"
        }
        let sameProvider = model.provider == observedProvider
        if sameProvider && !canChangeModel {
            return "このセッションでは同一提供元のモデル変更に対応していません。"
        }
        if !sameProvider && !canSwitchProvider {
            return "このセッションでは提供元の途中切替に対応していません。"
        }
        let cleanProvider = model.provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanModel = model.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleanProvider == "opencode-free" || cleanProvider == "pi-openrouter" {
            return "非機密worker専用のためセッションでは使用できません。"
        }
        if cleanProvider == "pi-opencode-go" && cleanModel == "deepseek-v4.1-flash" {
            return "親セッションでは使用できません（Chat・非機密worker専用）。"
        }
        let isRestrictedOwnerManual = cleanProvider == "pi-refuseless"
            || (cleanProvider == "pi-opencode-go" && (cleanModel == "deepseek-v4.1-flash-fast" || cleanModel == "muse-ember-1.1"))
        if isRestrictedOwnerManual && isChild {
            return "子セッションでは使用できません（オーナー手動の親セッション・非機密専用）。"
        }
        if isRestrictedOwnerManual && confidential {
            return "機密セッションでは使用できません（非機密データ専用）。"
        }
        if confidential && model.nonConfidential {
            return "機密セッションでは使用できません（非機密データ専用）。"
        }
        return nil
    }

    private func changeModel(_ model: LAAWorkModelSelection.Model) {
        guard canChangeModel, switchDisabledReason(for: model) == nil, let target = targetProfile(model) else { return }
        changingWhat = .model
        changing = true
        notice = nil
        Task { @MainActor in
            defer { changing = false }
            struct Change: Encodable { let provider: String; let model: String; let effort: String }
            do {
                let _: LAAWorkSession = try await LAAWorkHTTP.write(
                    bridge, path: "/v1/sessions/\(session.id)",
                    body: JSONEncoder().encode(Change(provider: target.provider, model: target.model, effort: target.effort)),
                    key: LAABridgeIdempotencyKey(), method: "PATCH")
                await refresh()
            } catch let error as LAABridgeHTTPError {
                notice = LAAWorkHTTP.message(error)
                await refresh()
            } catch {
                notice = "モデルを変更できませんでした。"
            }
        }
    }

    /// The word is always "Fast"; the value and its freshness live in the
    /// accessibility value and hint, so the row stays 36pt tall.
    @ViewBuilder private func fastPill(_ display: LAAWorkFastControl.Display) -> some View {
        let pressable = display.canToggle && !changingFast
        if pressable {
            Button { changeFast(!display.value) } label: { fastLabel(display, pressable: true).laaControlHitTarget() }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Fast Mode"))
                .accessibilityValue(Text(verbatim: LAAWorkFastControl.valueText(display)))
                .accessibilityHint(Text(verbatim: LAAWorkFastControl.hint(display)))
                .accessibilityIdentifier("work.session.fast")
        } else {
            fastLabel(display, pressable: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Fast Mode"))
                .accessibilityValue(Text(verbatim: LAAWorkFastControl.valueText(display)))
                .accessibilityHint(Text(verbatim: LAAWorkFastControl.hint(display)))
                .accessibilityIdentifier("work.session.fast")
        }
    }

    private func fastLabel(_ display: LAAWorkFastControl.Display, pressable: Bool) -> some View {
        LAAFastCapsuleLabel(on: display.value, changing: changingFast, pressable: pressable)
    }

    private func change(_ effort: String) {
        guard !changing, effort != currentEffort else { return }
        changingWhat = .effort
        changing = true
        notice = nil
        Task { @MainActor in
            defer { changing = false }
            struct Change: Encodable { let effort: String }
            do {
                let _: LAAWorkSession = try await LAAWorkHTTP.write(
                    bridge, path: "/v1/sessions/\(session.id)",
                    body: JSONEncoder().encode(Change(effort: effort)),
                    key: LAABridgeIdempotencyKey(), method: "PATCH")
                await refresh()
            } catch let error as LAABridgeHTTPError {
                notice = LAAWorkHTTP.message(error)
                await refresh()
            } catch {
                notice = "推論設定を変更できませんでした。"
            }
        }
    }

    /// The same flow as an effort change: the request carries only the toggle,
    /// the answer is read again, and a refusal is explained in Japanese.
    private func changeFast(_ on: Bool) {
        guard !changingFast else { return }
        changingFast = true
        notice = nil
        Task { @MainActor in
            defer { changingFast = false }
            struct Change: Encodable { let fast: Bool }
            do {
                let _: LAAWorkSession = try await LAAWorkHTTP.write(
                    bridge, path: "/v1/sessions/\(session.id)",
                    body: JSONEncoder().encode(Change(fast: on)),
                    key: LAABridgeIdempotencyKey(), method: "PATCH")
                await refresh()
            } catch let error as LAABridgeHTTPError {
                notice = LAAWorkHTTP.message(error)
                await refresh()
            } catch {
                notice = "Fastを変更できませんでした。"
            }
        }
    }
}
#endif

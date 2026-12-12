#if LAA_BUILD
import SwiftUI

/// What the introduction says about each employee: a one-line motto and
/// what they take on. Taken from each role's own definition in HQ
/// (`hq/roles/<role>/SOUL.md`), shortened; nothing here adds a duty.
extension LAACopy {
    static let staffIntroDuty = "担当"
    static let staffIntroVoice = "Call Voice"
    static let staffIntroVoiceNote = "通話の声を社員ごとに設定します"
    static let staffIntroConversation = "Chat"
    static let staffIntroTurnHint = "左右になぞると回ります"
    static let conversationInfo = "Chat Info"
    static let conversationInfoContents = "背景・検索・これまでの会話・モデル"

    static func staffIntroHeaderLabel(_ name: String) -> String { name + "の紹介" }

    static func staffMotto(_ staff: LAAStaff) -> String {
        switch staff {
        case .monetDots: return "依頼した文章の調査や整理を担当する"
        case .monet, .monetUncensored: return "社長の相談相手として、計画から実行までを支える"
        case .cmo: return "読者価値と一次証跡からブランドを育てる"
        case .cfo: return "差異を説明できる数字を返す"
        case .cpo: return "何を作るかと削る非対象、完了条件を定める"
        case .cto: return "小さく直し、動作と反映を証明する"
        case .clo: return "一次条文と規約から契約と知財を守る"
        case .cso: return "再現できる所見と対処を返す"
        case .design: return "一目で伝わる見た目へ引き算で整える"
        case .researcher: return "一次情報と反証から判断を支える"
        case .reviewer: return "証拠と受入条件から品質と成長を守る"
        case .argus: return "条件とリスクから投資判断を支える"
        case .cro: return "時点と根拠を揃えて市場環境とルールを守る"
        }
    }

    static func staffDuty(_ staff: LAAStaff) -> String {
        switch staff {
        case .monetDots:
            return "ChatGPTのDotsにテキストで依頼できます。機密情報や認証情報は入力しないでください。"
        case .monet, .monetUncensored:
            return "予定・タスク、健康・習慣・学習、各部門の統括を支えます。Hortensia専任の窓口です。"
        case .cmo: return "Magnolia、SNS・記事発信、ブランド成長と反応計測の企画・運用を担います。"
        case .cfo: return "LAAの会計・資金と、社長個人の取引損益を照合します。"
        case .cpo: return "プロダクト企画、要件定義、優先順位と観測可能な受入条件を定めます。"
        case .cto: return "開発・インフラ・LAA Kitの実装と不具合修正を行い、動作と反映を証明します。"
        case .clo: return "契約・利用規約・プライバシー・知財・著作権・ライセンス境界を審査します。"
        case .cso: return "許可された対象の脆弱性・設定・秘密の露出・過大な権限を点検します。"
        case .design: return "Astrantiaの運用とデザイン方向づけ、余白・階層・ブランド一致を監査します。"
        case .researcher: return "Alstroemeriaと社内正本の整理、一次情報・出典・反証監査を担います。"
        case .reviewer: return "完了Sessionの実物を独立検証し、改善の自律判断・知見還元・アーカイブまで担います。"
        case .argus: return "Gazaniaの投資判断と24時間分析・実行監視、取引環境の計画を支えます。"
        case .cro: return "Triteleiaで市場環境リスク、外部指標の時点整合、ルール逸脱の検証記録を守ります。"
        }
    }
}

extension AppState {
    /// The employee's call voice on the engine the Mac chose last, or nil
    /// where there is none to choose: a profile with no in-app call, or
    /// Local Live, which speaks in the speech server's own voice.
    func laaEmployeeVoiceBinding(profile: String) -> Binding<String>? {
        guard let staff = LAAStaff(profile: profile), staff.supportsCalls,
              let fallback = staff.defaultCallVoice(engine: LAAStaffCallEngineStore.shared.engine) else { return nil }
        return Binding(get: { self.laaEmployeeVoice(profile: profile) ?? fallback },
                       set: { self.setLAAEmployeeVoice($0, profile: profile) })
    }
}

/// The employee's introduction, opened by tapping the mascot in a chat: the
/// mascot large enough to turn with a finger, the name and role, a motto, and
/// rows for what they do, their call voice and the conversation's own
/// information (pushed, so the chat keeps one header control).
struct LAAStaffIntroView: View {
    let profile: String
    let name: String
    var avatarURL: URL? = nil
    var status: String = ""
    var voiceSetting: Binding<String>? = nil
    var voiceSettingEnabled = true
    /// The conversation's information page; nil where there is none (a
    /// chat that has not opened yet).
    var information: AnyView? = nil
    var onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var staff: LAAStaff? { LAAStaff(profile: profile) }
    private var turns: Bool { StaffAssetResolver.bundled.resolve(profile: profile).turn != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    identity.padding(.top, LAASpacing.x3)
                    if let staff {
                        Text(verbatim: LAACopy.staffMotto(staff))
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.text)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, LAASpacing.x5)
                            .padding(.horizontal, LAASpacing.x6)
                            .accessibilityIdentifier("laa.staff.intro.motto")
                    }
                    rows.padding(.top, LAASpacing.x8)
                }
                .padding(.bottom, LAASpacing.x8)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .confirmationAction) {
                    LAACloseButton(action: onClose).accessibilityIdentifier("laa.staff.intro.close")
                }
            }
        }
        .tint(LAAColor.link)
        .laaSheetSize(.form)
        .presentationDetents([.large])
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.staff.intro")
    }

    /// The mascot on a hairline orbit: the arc says it turns, and is the
    /// brand's arc rather than a stage or a shadow.
    private var hero: some View {
        VStack(spacing: LAASpacing.x2) {
            ZStack(alignment: .bottom) {
                Ellipse()
                    .strokeBorder(LAAColor.separator, lineWidth: 1)
                    .frame(width: 196, height: 30)
                    // Through the mascot's own soft shadow, so it stands on
                    // the orbit rather than above a ring.
                    .offset(y: -22)
                    .accessibilityHidden(true)
                StaffMascotView(profile: profile, name: name, fallbackURL: avatarURL, size: 248)
            }
            .frame(height: 256)
            if turns && !reduceMotion {
                Text(verbatim: LAACopy.staffIntroTurnHint)
                    .laaTextStyle(.section)
                    .tracking(0.6)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, LAASpacing.x4)
    }

    private var identity: some View {
        VStack(spacing: LAASpacing.x2) {
            Text(verbatim: LAAChatPerson.name(name))
                .laaTextStyle(.title)
                .foregroundStyle(LAAColor.text)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let role = staff?.role {
                LAATranscriptRoleLabel(role: role)
                    .multilineTextAlignment(.center)
            }
            if !status.isEmpty {
                Text(verbatim: status)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .padding(.horizontal, LAASpacing.horizontal)
    }

    @ViewBuilder private var rows: some View {
        VStack(spacing: 0) {
            if let staff {
                LAAStaffIntroRow(label: LAACopy.staffIntroDuty) {
                    Text(verbatim: LAACopy.staffDuty(staff))
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let voiceSetting {
                LAAStaffIntroRow(label: LAACopy.staffIntroVoice) {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Picker(selection: voiceSetting) {
                            ForEach(LAAEmployeeCallVoice.choices(engine: LAAStaffCallEngineStore.shared.engine)) { voice in
                                Text(verbatim: voice.label).tag(voice.name)
                            }
                        } label: {
                            Text(verbatim: LAACopy.staffIntroVoice)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .padding(.leading, -12)
                        .disabled(!voiceSettingEnabled)
                        .accessibilityIdentifier("laa.employee.voice-setting")
                        Text(verbatim: LAACopy.staffIntroVoiceNote)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let information {
                NavigationLink {
                    information
                        .environment(\.laaDismissConversationInfo, onClose)
                        .navigationTitle(Text(verbatim: LAACopy.conversationInfo))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            LAAChromeToolbarItem(placement: .confirmationAction) {
                                LAACloseButton(action: onClose).accessibilityIdentifier("laa.staff.info.close")
                            }
                        }
                } label: {
                    LAAStaffIntroRow(label: LAACopy.staffIntroConversation) {
                        HStack(spacing: LAASpacing.x2) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: LAACopy.conversationInfo)
                                    .laaTextStyle(.body)
                                    .foregroundStyle(LAAColor.text)
                                Text(verbatim: LAACopy.conversationInfoContents)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(LAATactileButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: LAACopy.conversationInfo))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("laa.staff.intro.conversation")
            }
            Rectangle().fill(LAAColor.separator).frame(height: 0.5).accessibilityHidden(true)
        }
        .padding(.horizontal, LAASpacing.horizontal)
    }
}

/// One row of the introduction: a small spaced label on the left and the
/// content on the right, ruled above rather than boxed. At accessibility
/// text sizes the label goes above the content.
private struct LAAStaffIntroRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LAASpacing.x2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: LAASpacing.x4))
        layout {
            Text(verbatim: label)
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 64, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, LAASpacing.x4)
        .overlay(alignment: .top) {
            Rectangle().fill(LAAColor.separator).frame(height: 0.5).accessibilityHidden(true)
        }
    }
}
#endif

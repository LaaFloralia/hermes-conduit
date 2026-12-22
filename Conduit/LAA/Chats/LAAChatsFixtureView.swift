#if LAA_BUILD && DEBUG
import SwiftUI

/// A deterministic list for UI tests. It exercises the production content
/// and callbacks without issuing mutations to a real Hermes account.
struct LAAChatsFixtureView: View {
    private struct Selection: Identifiable {
        let id = UUID()
        let label: String
    }
    @State private var selection: Selection?
    @State private var showingGroupEditor = false
    @State private var showingStaffModels = false
    @State private var autoRecommendEnabled = false
    @StateObject private var usageState = LAAUsageState(widgetStore: nil)
    @EnvironmentObject private var appState: AppState
    @Environment(\.laaSettingsAction) private var settings
    @Environment(\.laaDesktop) private var laaDesktop
    var onOpenDetail: ((String) -> Void)? = nil

    private func open(_ label: String) {
        if laaDesktop { onOpenDetail?(label) } else { selection = Selection(label: label) }
    }

    private var mode: String {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-LAA_CHATS_STATE"), args.indices.contains(i + 1) else { return "normal" }
        return args[i + 1]
    }
    private var state: LAAChatsLoadState {
        switch mode {
        case "loading": return .loading
        case "error": return .failed("Macから読み込めませんでした。")
        case "offline": return .offline
        case "unsupported": return .unsupported
        default: return .ready
        }
    }
    /// All Staff, 定期実行 and one of the owner's own groups, as the
    /// listing returns them.
    private var groups: [LAAChatsGroupRow] {
        guard mode == "normal" else { return [] }
        let all = LAAGroup.eligible.map(LAAGroup.profile)
        return [
            LAAChatsGroupRow(group: LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff", members: all,
                                             main: LAAGroup.monet, context: "", sessionID: "fixture-all-staff"),
                             lastMessage: "Adaの作業が終わりました。結果を確認しています。",
                             lastMessageAt: Date().addingTimeInterval(-60), unread: 2),
            LAAChatsGroupRow(group: LAAGroup(id: LAAGroup.routinesID, kind: .routines, name: "定期実行", members: all,
                                             main: LAAGroup.monet, context: "", sessionID: "fixture-routines"),
                             lastMessage: "朝の点検：異常はありません。",
                             lastMessageAt: Date().addingTimeInterval(-3_600)),
            LAAChatsGroupRow(group: LAAGroup(id: "team", kind: .custom, name: LAALabCaptureFixture.expanded("LAA team"),
                                             members: ["laa-monet", "laa-cpo", "laa-cto"], main: "laa-cto",
                                             context: "", sessionID: "fixture-team"),
                             // A reply that is only Drive links, read through the production preview.
                             lastMessage: LAAChatsPreview.groupExcerpt(role: .assistant, text: Self.driveReply, speaker: "laa-cto"),
                             lastMessageAt: Date().addingTimeInterval(-7_200))
        ]
    }
    private static let driveReply = """
        hortensia://drive?account=workspace&id=fixture-atelier-v2&kind=file
        [Atelier v2](hortensia://drive?account=workspace&id=fixture-atelier-v2&kind=file)
        """
    private var snapshot: LAAChatsSnapshot {
        let sourceStaff: [LAAStaff] = ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_CHATS_TAIL")
            ? [.reviewer, .argus, .cro, .monetUncensored]
            : LAAStaff.allCases
        let people = sourceStaff.map {
            LAAChatsPerson(profile: "laa-\($0.rawValue)", name: LAALabCaptureFixture.expanded($0.name), role: $0.role, available: mode != "offline",
                           lastMessage: $0 == .monet ? "午前の予定と、判断が必要な項目をまとめました。"
                               : ($0 == .cto ? "資料を更新しました。公開前に見出しを確認してください。" : nil),
                           lastMessageAt: $0 == .cto ? Date().addingTimeInterval(-180) : nil)
        }
        // A backend-only profile is not a Chat seat.
        + [("laa-soap", "薬用石鹸")].map {
            LAAChatsPerson(profile: $0.0, name: $0.1, role: "", available: mode != "offline")
        }
        return LAAChatsSnapshot(people: people, rooms: [], groupsState: state,
                                canCreateChat: mode == "normal", canCreateGroup: mode == "normal",
                                unreadByProfile: ["laa-monet": 1, "laa-cto": 3], groups: groups)
    }

    private static let replyCardText = """
        結果をまとめました。

        - **確認**: 表の内容を確認しました
        - **次**: 追加の作業はありません

        | 項目 | 値 |
        | --- | --- |
        | 状態 | 正常 |

        末尾の確認行 TAILMARKER-7F3A
        """
    private var replyCardFixture: some View {
        let model: LAAChatDigestCardModel? = switch LAAChatDigest.presentation(text: Self.replyCardText, role: .assistant) {
        case .card(let model): model
        case .proseWithEmbeddedCard(_, let model): model
        case .plain: nil
        }
        return Group {
            if let model {
                ScrollView {
                    LAAChatDigestCard(messageID: "fixture-reply-card", model: model)
                        .padding()
                }
                .background(LAAColor.background.ignoresSafeArea())
            } else {
                Text(verbatim: "fixture reply card unavailable")
                    .accessibilityIdentifier("laa.chats.fixture.replyCard.missing")
            }
        }
    }

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_REPLY_CARD") {
                replyCardFixture
            } else {
                chatsContent
            }
        }
    }

    private var chatsContent: some View {
        LAAChatsContent(snapshot: snapshot, settingsAvailable: true,
                        usageState: usageState, openUsage: { _ in open("usage") },
                        openUnifiedSearch: { open("search") },
                        openStaffModels: { showingStaffModels = true },
                        openPerson: { open("person:\($0.profile)") },
                        callPerson: { open("call:\($0.profile)") },
                        openGroup: { open("group:\($0.id)") },
                        newChat: { open("new-chat") },
                        newGroup: { showingGroupEditor = true },
                        openSettings: {
                            if let settings { settings() } else { open("settings") }
                        }, retry: {}, searchChanged: {}, publishesMacCommands: false,
                        autoRecommendEnabled: autoRecommendEnabled,
                        changeAutoRecommend: { autoRecommendEnabled = $0 })
        .laaPhoneDetail(desktop: laaDesktop, item: $selection) { value in
            NavigationStack {
                Text(verbatim: value.label).accessibilityIdentifier("laa.chats.fixture.selection")
                    .toolbar { ToolbarItem(placement: .confirmationAction) {
                        Button { selection = nil } label: { Text(verbatim: "Done") }
                            .accessibilityIdentifier("laa.chats.fixture.done")
                    } }
            }
        }
        // The production editor; with no Hermes behind the fixture, saving
        // reports the failure and changes nothing.
        .sheet(isPresented: $showingGroupEditor) {
            LAAGroupEditor(group: nil) { showingGroupEditor = false }
                .environmentObject(appState)
        }
        .sheet(isPresented: $showingStaffModels) {
            LAAStaffModelSettings().environmentObject(appState)
        }
    }
}
#endif

#if LAA_BUILD
import Foundation

/// Reference character profile for one LAA staff member. Values that already
/// have a single source of truth (`LAAStaff.name`, `LAAStaff.role`,
/// `LAACopy.staffMotto`, `LAACopy.staffDuty`, `defaultCallVoice`) are read
/// through, never duplicated.
struct LAAStaffCharacterProfile: Identifiable, Equatable, Sendable {
    let staff: LAAStaff
    let profileID: String
    let dedicatedApp: String?
    let voiceArchetype: String
    let toneSummary: String
    let isIsolatedChannel: Bool

    var id: String { staff.rawValue }

    var name: String { staff.name }
    var role: String { staff.role }
    var motto: String { LAACopy.staffMotto(staff) }
    var duty: String { LAACopy.staffDuty(staff) }
    var geminiDefaultVoice: String? { staff.defaultCallVoice(engine: .geminiLive) }
    var localLiveSlot: String { "laa-\(staff.rawValue)" }
}

/// Pure Swift reference catalog: the 12 regular C-Suite staff plus the
/// isolated `monetUncensored` channel, kept in separate arrays.
enum LAAStaffCharacterCatalog {
    static let regularStaff: [LAAStaffCharacterProfile] = [
        LAAStaffCharacterProfile(
            staff: .monet,
            profileID: "laa-\(LAAStaff.monet.rawValue)",
            dedicatedApp: "Hortensia",
            voiceArchetype: "冷静な分析者・女性秘書",
            toneSummary: "「解・告・是・否」を使い分け、感情に流されず結論先行の静かな知性",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cmo,
            profileID: "laa-\(LAAStaff.cmo.rawValue)",
            dedicatedApp: "Magnolia",
            voiceArchetype: "凛とした端正な審美眼",
            toneSummary: "煽りや誇張を排し、澄んだ短文と一次証跡で誠実に語る",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cfo,
            profileID: "laa-\(LAAStaff.cfo.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "穏やかな微笑みの緻密監査",
            toneSummary: "柔らかく澄んだ敬語から一拍で核心の数字へ切り込む",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cpo,
            profileID: "laa-\(LAAStaff.cpo.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "飄々とした最小構成の俯瞰",
            toneSummary: "軽く柔らかなテンポで、何を作り何を削るかを明晰に整理",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cto,
            profileID: "laa-\(LAAStaff.cto.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "淡白で冷徹な設計者",
            toneSummary: "抑揚を抑えた短文で、再現根拠と最小変更を淡々と提示",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .clo,
            profileID: "laa-\(LAAStaff.clo.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "冷静で鋭利な現実主義",
            toneSummary: "淡々とした切れ味のある短文で、条文・規約の境界を端的に指摘",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cso,
            profileID: "laa-\(LAAStaff.cso.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "威厳ある冷徹な守護者",
            toneSummary: "重みのある短文で、脆い境界と過大権限へ率直に断を下す",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .design,
            profileID: "laa-\(LAAStaff.design.rawValue)",
            dedicatedApp: "Astrantia",
            voiceArchetype: "実物主義の辛口造形家",
            toneSummary: "断言と率直な批評で、測った余白と手触りの質を見抜く",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .researcher,
            profileID: "laa-\(LAAStaff.researcher.rawValue)",
            dedicatedApp: "Console",
            voiceArchetype: "知的好奇心の澄んだ探究者",
            toneSummary: "品のある丁寧語と軽快なテンポで、一次出典と反証を結ぶ",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .reviewer,
            profileID: "laa-\(LAAStaff.reviewer.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "優雅で冷徹な独立検収者",
            toneSummary: "端正な敬語で、結論・合否・根拠と残件の死角を静かに突く",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .argus,
            profileID: "laa-\(LAAStaff.argus.rawValue)",
            dedicatedApp: "Gazania",
            voiceArchetype: "低く静かな熟練の勝負師",
            toneSummary: "乾いた余裕の短文で、一拍置いて優位性と無効条件だけ言い切る",
            isIsolatedChannel: false
        ),
        LAAStaffCharacterProfile(
            staff: .cro,
            profileID: "laa-\(LAAStaff.cro.rawValue)",
            dedicatedApp: "Triteleia",
            voiceArchetype: "涼しく厳格なリスク監視",
            toneSummary: "飾りのない歯切れよい短文で、時点・出所・逆材料を揃える",
            isIsolatedChannel: false
        ),
    ]

    static let isolatedStaff: [LAAStaffCharacterProfile] = [
        LAAStaffCharacterProfile(
            staff: .monetUncensored,
            profileID: "laa-\(LAAStaff.monetUncensored.rawValue)",
            dedicatedApp: nil,
            voiceArchetype: "隔離・公開情報限定",
            toneSummary: "通常Monetの秘密・記憶・ツールに非接触。公開情報のみで応答",
            isIsolatedChannel: true
        ),
    ]
}
#endif

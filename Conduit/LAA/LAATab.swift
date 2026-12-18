#if LAA_BUILD

import Foundation
#if !os(watchOS)
import LAATokens
import SwiftUI
import UIKit
#endif

enum LAATab: String, CaseIterable, Identifiable {
    case chats
    case today
    case focus
    case studio
    case work
    case brain
    case source
    case usage

    static let destinations: [LAATab] = [.chats, .work, .today, .focus, .studio]

    var id: String { rawValue }

    /// The tab's name, also its navigation title.
    var title: String { LAACopy.tabTitle(self) }

    var symbol: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right"
        case .today: return "calendar"
        case .focus: return "star"
        case .studio: return "sparkles.rectangle.stack"
        case .work: return "list.bullet"
        case .brain: return "brain"
        case .source: return "photo.on.rectangle"
        case .usage: return "gauge.medium"
        }
    }

    #if !os(watchOS)
    var barArtwork: (regular: Image, selected: Image)? {
        guard self == .chats, let glyph = UIImage(named: "LAAMonetTabGlyph") else { return nil }
        let selected = UIImage(named: "LAAMonetTabGlyphFill") ?? glyph
        return (Image(uiImage: glyph).renderingMode(.template), Image(uiImage: selected).renderingMode(.template))
    }

    var icon: LAAIcon {
        switch self {
        case .chats: .chat
        case .today: .calendar
        // Reuse the closest existing Phosphor glyph so the bar stays single-system
        // until hq/design/icons/map.json defines a dedicated focus/compass/target icon.
        case .focus: .favorite
        case .studio: .studio
        case .work: .work
        case .brain: .brain
        case .source: .image
        case .usage: .usage
        }
    }
    #endif

    /// The screen opens on this tab when launched with `-laa-tab <rawValue>`.
    /// DEBUG only, for manual simulator inspection of each tab.
    static var launched: LAATab? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-laa-tab"), index + 1 < arguments.count else {
            return nil
        }
        return LAATab(rawValue: arguments[index + 1])
        #else
        return nil
        #endif
    }
}

#endif

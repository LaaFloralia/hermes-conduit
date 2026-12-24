#if LAA_BUILD
import LAAKit
import SwiftUI

/// One native glass surface for Send, Stop and attachments across the app.
/// No independently animated rim or content-dependent tint on Send.
struct LAAGlassActionButton: View {
    enum Role { case send, neutral, stop }

    let systemImage: String
    let label: String
    var role: Role = .send
    var enabled = true
    var identifier: String? = nil
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    let action: () -> Void

    static let size = LAAButtonMetrics.chromeIcon.visual
    static let touch = LAAButtonMetrics.chromeIcon.hit

    init(systemImage: String, label: String, role: Role = .send, enabled: Bool = true,
         identifier: String? = nil, glassID: String? = nil, namespace: Namespace.ID? = nil,
         action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.role = role
        self.enabled = enabled
        self.identifier = identifier
        self.glassID = glassID
        self.namespace = namespace
        self.action = action
    }

    @State private var impulse: Int = 0

    var body: some View {
        Button {
            guard enabled else { return }
            impulse &+= 1
            action()
        } label: {
            LAAGlassActionFace(systemImage: systemImage, role: role, enabled: enabled,
                               glassID: glassID, namespace: namespace, impulse: impulse)
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: label))
        .modifier(LAAOptionalIdentifier(identifier: identifier))
    }
}

/// Also used directly in Chat's compound action and the system photo picker.
struct LAAGlassActionFace: View {
    let systemImage: String
    var role: LAAGlassActionButton.Role = .neutral
    var enabled = true
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    var impulse: Int = 0
    var pressFeedback: Bool = false

    private var ink: Color {
        switch role {
        case .send: LAAColor.secondaryText
        case .neutral: enabled ? LAAColor.text : LAAColor.secondaryText
        case .stop: enabled ? LAAColor.end : LAAColor.secondaryText
        }
    }

    var body: some View {
        // A composer's "+" is the same drawing as the header's.
        LAAChromeIconSurface(icon: role == .neutral ? LAAChromeIconSurface.phosphor(for: systemImage) : nil,
                             systemName: systemImage, tint: ink, interactive: enabled,
                             tinted: role == .send, glassID: glassID, namespace: namespace,
                             impulse: impulse, sendContext: role == .send,
                             pressFeedback: pressFeedback)
    }
}
#endif

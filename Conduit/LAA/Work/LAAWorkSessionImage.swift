#if LAA_BUILD
import SwiftUI

struct LAAWorkImagePayload: Codable {
    let data: String
    let mimeType: String

    static func picture(_ attachment: Attachment) -> Self? {
        guard attachment.kind == .image, attachment.uri.hasPrefix("data:image/"),
              let comma = attachment.uri.firstIndex(of: ",") else { return nil }
        let data = String(attachment.uri[attachment.uri.index(after: comma)...])
        guard !data.isEmpty else { return nil }
        return Self(data: data, mimeType: attachment.mimeType ?? "image/jpeg")
    }
}

/// A picture of the conversation, read from the Bridge, as a thumbnail of one
/// fixed height: the same frame before and after it loads, so the transcript
/// does not jump (owner, 2026-11-12: a screenshot grew to about 950 pt). The
/// picture keeps its proportions; a very wide one is cropped at the sides. A
/// tap opens the whole picture over the screen.
struct LAAWorkSessionImage: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let sessionID: String
    let imageID: String
    @State private var image: UIImage?
    @State private var failed = false
    @State private var preview: LAAWorkImagePreview.Request?
    var body: some View {
        Group {
            if let image {
                Button { preview = .init(images: [image], index: 0) } label: {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: Self.width(image), height: Self.height)
                        .clipShape(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Attachments"))
                .accessibilityHint(Text(verbatim: "Open Fullscreen"))
                .accessibilityIdentifier("work.session.image")
            }
            else if failed { Text(verbatim: "画像が応答しません。接続を確認してください。") }
            else {
                RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous).fill(LAAColor.subtleSurface)
                    .frame(width: Self.placeholderWidth, height: Self.height)
                    .accessibilityLabel(String("Loading attachment"))
            }
        }.task(id: imageID) {
            do {
                let payload: LAAWorkImagePayload = try await bridge.read("/v1/sessions/\(sessionID)/images/\(imageID)")
                if let data = Data(base64Encoded: payload.data) { image = UIImage(data: data) }
                failed = image == nil
            } catch { failed = true }
        }
        .laaImagePreview($preview)
    }

    /// Under the owner's 280 pt cap for a tall picture, whatever it is.
    static let height: CGFloat = 240
    static let maxWidth: CGFloat = 300
    static let placeholderWidth: CGFloat = 180

    static func width(_ image: UIImage) -> CGFloat {
        guard image.size.height > 0 else { return placeholderWidth }
        return min(maxWidth, max(80, height * image.size.width / image.size.height))
    }
}
#endif

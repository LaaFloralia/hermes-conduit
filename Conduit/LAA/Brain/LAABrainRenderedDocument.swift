#if LAA_BUILD
import LAAKit
import SwiftUI
import ImageIO
import PDFKit
import UIKit

/// Presentation never mutates the Markdown source; unresolved content keeps its source visible.
struct LAABrainRenderedDocument: View {
    let note: LAABrainNote
    let files: [LAABrainFile]
    @ObservedObject var local: LAABrainLocalVault
    let isLocal: Bool
    let visited: Set<String>
    let depth: Int
    let open: (LAABrainReference) -> Void
    /// Built once by the note screen; nil keeps the per-view lookup.
    var lookup: LAABrainPathLookup? = nil

    var body: some View {
        let document = LAABrainDocument(note.text)
        let shared = lookup ?? (note.text.contains("[[") ? LAABrainPathLookup(files: files) : nil)
        let parts = document.parts(currentPath: note.path, lookup: shared)
        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
            switch part {
            case .markdown(let source):
                MarkdownText(source: source)
            case .raw(let source):
                Text(verbatim: source).laaTextStyle(.body).monospaced()
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            case .heading(let source, let title):
                if title.contains("==") {
                    LAABrainHighlight(source: title, heading: true).id(LAABrainDocument.anchorID(path: note.path, title: title))
                } else {
                    MarkdownText(source: source).id(LAABrainDocument.anchorID(path: note.path, title: title))
                }
            case .footnote(let id, let text):
                HStack(alignment: .top, spacing: LAASpacing.x2) {
                    Text(verbatim: "[\(id)]").laaTextStyle(.secondary)
                    MarkdownText(source: text)
                }.id(LAABrainDocument.footnoteID(path: note.path, id: id))
            case .highlight(let source):
                LAABrainHighlight(source: source)
            case .image(let source):
                LAABrainEmbedView(source: source, currentPath: note.path, files: files, local: local,
                                  isLocal: isLocal, visited: visited, depth: depth, maxPixelSize: 1600, open: open,
                                  lookup: shared)
            }
        }
        let gallery = parts.compactMap { part -> String? in
            guard case .image(let source) = part, let spec = LAABrainEmbedSpec.parse(source) else { return nil }
            let name = spec.target.split(separator: "#").first.map(String.init) ?? ""
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "webp"].contains(ext) ? source : nil
        }
        if isLocal && depth == 0 && !gallery.isEmpty {
            DisclosureGroup("Gallery") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: LAASpacing.x2) {
                    ForEach(Array(gallery.enumerated()), id: \.offset) { _, source in
                        LAABrainEmbedView(source: source, currentPath: note.path, files: files, local: local,
                                          isLocal: true, visited: visited, depth: depth, maxPixelSize: 512, open: open,
                                          lookup: shared)
                            .frame(maxHeight: 160).clipped()
                    }
                }
            }
        }
    }
}

/// The gallery's rows: the first image embed of every note. One lookup serves
/// every note, so the file list is read once per gallery, not once per note.
enum LAABrainGalleryRows {
    static func items(index: LAABrainIndex, files: [LAABrainFile]) -> [(file: LAABrainFile, source: String)] {
        let lookup = LAABrainPathLookup(files: files)
        return index.entries.compactMap { entry in
            // Only a note with an image embed can add a row. `parts` is the
            // expensive step (it walks and matches every line), so the whole
            // folder is filtered with one substring scan first.
            guard entry.text.contains("![") else { return nil }
            let images = LAABrainDocument(entry.text).parts(currentPath: entry.file.path, lookup: lookup)
            for part in images {
                guard case .image(let source) = part, let spec = LAABrainEmbedSpec.parse(source) else { continue }
                let name = spec.target.split(separator: "#").first.map(String.init) ?? ""
                if ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "webp"].contains(URL(fileURLWithPath: name).pathExtension.lowercased()) {
                    return (entry.file, source)
                }
            }
            return nil
        }
    }
}

/// Reuses the same attachment policy and renderer as the note, so thumbnail
/// browsing cannot read a different part of the selected vault.
struct LAABrainGalleryView: View {
    let index: LAABrainIndex
    let files: [LAABrainFile]
    @ObservedObject var local: LAABrainLocalVault
    let open: (LAABrainReference) -> Void

    private var items: [(file: LAABrainFile, source: String)] {
        LAABrainGalleryRows.items(index: index, files: files)
    }

    var body: some View {
        if items.isEmpty {
            Text(verbatim: "画像を含むノートはありません。").foregroundStyle(LAAColor.secondaryText)
        } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: LAASpacing.x3) {
                ForEach(items, id: \.file.id) { item in
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        LAABrainEmbedView(source: item.source, currentPath: item.file.path, files: files, local: local,
                                          isLocal: true, visited: [item.file.path], depth: 0, maxPixelSize: 512, open: open)
                            .frame(height: 150).clipped()
                        Button { open(LAABrainReference(file: item.file, includeInbox: true)) } label: {
                            Text(verbatim: item.file.title).lineLimit(2)
                        }.accessibilityIdentifier("laa.brain.gallery.note")
                    }
                    .padding(LAASpacing.x3).background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
                }
            }
        }
    }
}

private struct LAABrainHighlight: View {
    let source: String
    var heading = false

    private var prefix: (symbol: String?, text: String) {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        for (marker, symbol) in [("- [ ] ", "□"), ("- [x] ", "■"), ("- [X] ", "■"),
                                 ("- ", "•"), ("* ", "•"), ("+ ", "•"), ("> ", "▏")] {
            if trimmed.hasPrefix(marker) { return (symbol, String(trimmed.dropFirst(marker.count))) }
        }
        if let range = trimmed.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
            return (String(trimmed[range]).trimmingCharacters(in: .whitespaces), String(trimmed[range.upperBound...]))
        }
        return (nil, source)
    }

    var body: some View {
        // One parse per render: `prefix` and the highlight split used to run
        // twice and compile the mark pattern on every render.
        let line = prefix
        HStack(alignment: .top, spacing: LAASpacing.x2) {
            if let symbol = line.symbol { Text(verbatim: symbol).foregroundStyle(LAAColor.secondaryText) }
            Text(Self.attributed(line.text)).laaTextStyle(.body).font(heading ? .title2.bold() : nil).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static let markPattern = try! NSRegularExpression(pattern: #"==([^=\n]+)=="#)

    private static func attributed(_ text: String) -> AttributedString {
        let matches = markPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var output = AttributedString()
        var position = text.startIndex
        func fragment(_ text: String) -> AttributedString {
            (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        }
        for match in matches {
            guard let whole = Range(match.range(at: 0), in: text), let inner = Range(match.range(at: 1), in: text) else { continue }
            output += fragment(String(text[position..<whole.lowerBound]))
            var marked = fragment(String(text[inner]))
            marked.backgroundColor = LAAColor.selectionFill
            output += marked
            position = whole.upperBound
        }
        output += fragment(String(text[position...]))
        return output
    }
}

struct LAABrainEmbedView: View {
    private struct LoadKey: Equatable { let source: String; let path: String; let revision: Int; let isLocal: Bool }
    @EnvironmentObject private var bridge: LAABridgeSession
    let source: String
    let currentPath: String
    let files: [LAABrainFile]
    @ObservedObject var local: LAABrainLocalVault
    let isLocal: Bool
    let visited: Set<String>
    let depth: Int
    let maxPixelSize: Int
    let open: (LAABrainReference) -> Void
    var lookup: LAABrainPathLookup? = nil
    @State private var content: Content?
    @State private var loadedSource = ""
    @State private var loadedPath = ""
    @State private var loadedStamp: String?

    private enum Content {
        case note(LAABrainNote, LAABrainFile, String?)
        case image(UIImage)
        case pdf(Data)
        case unavailable(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            if let spec = LAABrainEmbedSpec.parse(source), spec.hasSurroundingText {
                Text(verbatim: source).laaTextStyle(.secondary).textSelection(.enabled)
            }
            switch content {
            case .none:
                ProgressView().accessibilityLabel(Text(verbatim: "Loading attachment"))
            case .note(let note, let file, let anchor):
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    Button { open(LAABrainReference(file: file, includeInbox: true, anchor: anchor)) } label: {
                        Label { Text(verbatim: file.title) } icon: { LAASymbol("doc.text") }
                    }.accessibilityIdentifier("laa.brain.embed.note")
                    LAABrainRenderedDocument(note: note, files: files, local: local, isLocal: isLocal,
                                             visited: visited.union([file.path]), depth: depth + 1, open: open,
                                             lookup: lookup)
                }.padding(LAASpacing.x3).background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.card))
            case .image(let image):
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(verbatim: LAABrainEmbedSpec.parse(source)?.target ?? "Image"))
                    .accessibilityIdentifier("laa.brain.embed.image")
            case .pdf(let data):
                LAABrainPDF(data: data).id(data).frame(height: 360)
                    .accessibilityLabel(Text(verbatim: LAABrainEmbedSpec.parse(source)?.target ?? "PDF"))
            case .unavailable(let message):
                Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                if !(LAABrainEmbedSpec.parse(source)?.hasSurroundingText ?? false) {
                    Text(verbatim: source).laaTextStyle(.secondary).monospaced().textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: LoadKey(source: source, path: currentPath, revision: isLocal ? local.revision : 0, isLocal: isLocal)) { await load() }
    }

    @MainActor private func load() async {
        let sameTarget = loadedSource == source && loadedPath == currentPath
        if !sameTarget {
            content = nil
            loadedStamp = nil
        }
        guard let spec = LAABrainEmbedSpec.parse(source) else {
            loadedSource = source; loadedPath = currentPath
            content = .unavailable("この埋め込みには対応していません。")
            return
        }
        let name = spec.target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "webp"]
        if !imageTypes.contains(ext), ext != "pdf",
           let file = (lookup ?? LAABrainPathLookup(files: files)).resolve(spec.target, currentPath: currentPath) {
            guard depth < 3, !visited.contains(file.path) else {
                loadedSource = source; loadedPath = currentPath
                content = .unavailable("埋め込みが入れ子か循環しています。ノートを直接開いてください。")
                return
            }
            do {
                let note: LAABrainNote
                if isLocal {
                    let root = try local.snapshot()
                    note = try await Task.detached(priority: .userInitiated) { try LAABrainVaultIO.note(root: root, path: file.path) }.value
                } else {
                    guard let route = LAABrainPaths.request("/v1/brain/files/" + file.id) else { throw LAABridgeError.invalidResponse }
                    note = try await LAABrainData.read(route, bridge: bridge)
                }
                try Task.checkCancellation()
                loadedSource = source; loadedPath = currentPath
                if let anchor = spec.anchor, !anchor.isEmpty {
                    guard let section = LAABrainDocument(note.text).section(anchor) else { content = .unavailable("埋め込み先の見出しが見つかりません。"); return }
                    content = .note(LAABrainNote(id: note.id, path: note.path, text: section), file, anchor)
                } else { content = .note(note, file, nil) }
            } catch is CancellationError { return }
            catch {
                loadedSource = source; loadedPath = currentPath
                content = .unavailable(LAABrainVaultError.unreadable.message)
            }
            return
        }
        guard imageTypes.contains(ext) || ext == "pdf" else {
            loadedSource = source; loadedPath = currentPath
            content = .unavailable("この埋め込みは表示できません。")
            return
        }
        guard isLocal else {
            loadedSource = source; loadedPath = currentPath
            content = .unavailable("Mac経由では添付を表示できません。")
            return
        }
        do {
            let root = try local.snapshot()
            // Avoid collapsing and re-decoding unchanged images whenever a note autosaves.
            if sameTarget, let existingStamp = loadedStamp {
                let stamp = try? await Task.detached(priority: .utility) {
                    try LAABrainVaultIO.attachmentSignature(root: root, currentPath: currentPath, target: spec.target)
                }.value
                try Task.checkCancellation()
                if stamp == existingStamp { return }
            }
            let attachment = try await Task.detached(priority: .userInitiated) {
                let payload = try LAABrainVaultIO.attachment(root: root, currentPath: currentPath, target: spec.target)
                let stamp = try? LAABrainVaultIO.attachmentSignature(root: root, currentPath: currentPath, target: spec.target)
                return (payload, stamp)
            }.value
            try Task.checkCancellation()
            loadedSource = source; loadedPath = currentPath; loadedStamp = attachment.1
            if ext == "pdf" {
                guard PDFDocument(data: attachment.0.data) != nil else { content = .unavailable("このPDFを開けませんでした。"); return }
                content = .pdf(attachment.0.data)
            } else {
                guard let source = CGImageSourceCreateWithData(attachment.0.data as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                      ] as CFDictionary) else { content = .unavailable("この画像を開けませんでした。"); return }
                content = .image(UIImage(cgImage: image))
            }
        } catch is CancellationError { return }
        catch {
            loadedSource = source; loadedPath = currentPath; loadedStamp = nil
            content = .unavailable((error as? LAABrainVaultError)?.message ?? LAABrainVaultError.unreadable.message)
        }
    }
}

private struct LAABrainPDF: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.document = PDFDocument(data: data); return view
    }
    func updateUIView(_ view: PDFView, context: Context) { }
}
#endif

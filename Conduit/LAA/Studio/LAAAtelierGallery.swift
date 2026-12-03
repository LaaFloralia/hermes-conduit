#if LAA_BUILD
import LAAKit
import Photos
import SwiftUI
import UIKit

struct LAAAtelierCover: View {
    let item: LAAAtelierWorkItem

    var body: some View {
        // Keep a tall latest piece in a quiet 16:9 frame on the phone; the
        // full uncropped asset and measured dimensions are shown in Preview.
        LAAStudioThumbnail(path: item.thumbnail, symbol: item.symbol, cornerRadius: LAARadius.photo)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
    }
}

struct LAAAtelierRecentRow: View {
    let item: LAAAtelierWorkItem
    var selected = false
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: LAASpacing.x2) {
                LAAStudioThumbnail(path: item.thumbnail, symbol: item.symbol, cornerRadius: LAARadius.small)
                    .frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: item.firstLine).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text(verbatim: summary).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: LAASpacing.x2)
                Text(verbatim: LAAStudioPresentation.relativeDate(item.stamp))
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.horizontal, LAASpacing.x3)
            .padding(.vertical, LAASpacing.x2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LAAListRowChrome(selected: selected, hovered: hovering) }
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.atelier.recent.\(item.asset.id)")
    }

    private var summary: String {
        let cost = item.creditsUsed.map { "−\($0.formatted()) credits" }
        return [item.asset.kind.capitalized, item.record?.request.generate?.aspect, item.dimensions, cost]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct LAAAtelierDetail: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    let item: LAAAtelierWorkItem
    let providerLabel: String?
    let authorizedRevision: Int
    var autoPlay = false
    @StateObject private var transfer = LAAStudioPreviewLoader()
    @State private var transferTask: Task<Void, Never>?
    @State private var export: Export?
    @State private var notice: String?
    @State private var previewDimensions: String?

    private enum Export: String, Identifiable {
        case file, share, photos
        var id: String { rawValue }
    }
    private var media: String? { item.asset.url }
    private var allowed: Set<String> { item.isVideo ? ["mp4"] : item.asset.kind == "audio" ? ["mp3"] : ["jpg", "png", "webp"] }
    private var authorized: Bool { LAAStudioData.available(bridge) && bridge.revision == authorizedRevision }
    private var canExport: Bool {
        authorized && item.asset.exportPath != nil && (item.asset.originalUrl != nil || item.asset.unavailable == nil)
    }

    var body: some View {
        Group { if authorized { content } }
            .onChange(of: authorized) { _, allowed in if !allowed { resetTransfer() } }
            .onDisappear { resetTransfer() }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                artwork
                facts
                actions
                if let notice {
                    Text(verbatim: notice).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.atelier.export.notice")
                }
            }
            .padding(LAASpacing.horizontal)
            .laaReadableWidth()
        }
        .accessibilityIdentifier("laa.atelier.preview")
        .sheet(item: $export, onDismiss: { transfer.cleanup() }) { destination in
            if authorized, let file = transfer.file {
                if destination == .share {
                    LAADriveShareSheet(items: [file], onComplete: { export = nil })
                } else {
                    LAAAtelierFileExporter(url: file) { export = nil }
                }
            }
        }
    }

    private func resetTransfer() {
        transferTask?.cancel(); transferTask = nil
        export = nil; notice = nil; previewDimensions = nil
        transfer.cleanup()
    }

    @ViewBuilder private var artwork: some View {
        if (item.isVideo || item.asset.kind == "audio"), let path = LAAStudioMedia.bridgePath(media, allowed: allowed) {
            LAAStudioPlayerView(asset: item.asset, path: path, autoPlay: autoPlay) { size in
                previewDimensions = "\(Int(size.width)) × \(Int(size.height))"
            }
                .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
        } else if item.asset.kind == "image", media != nil {
            LAAStudioFilePreview(path: media, onDimensions: { previewDimensions = $0 })
                .frame(maxWidth: .infinity, maxHeight: desktop ? 520 : nil)
                .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
        } else {
            LAAAtelierCover(item: item)
            if let unavailable = item.asset.unavailable {
                Text(verbatim: unavailable).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: item.prompt).laaTextStyle(.heading).foregroundStyle(LAAColor.text)
                .textSelection(.enabled)
            let requested = item.record?.request.generate?.aspect.map { "Requested \($0)" }
            let cost = item.creditsUsed.map { "−\($0.formatted()) credits" }
            let time = LAAStudioPresentation.relativeDate(item.stamp)
            let dimensions = item.asset.previewOnly == true ? item.dimensions.map { "Original \($0)" } : item.dimensions
            let details = [providerLabel, requested, dimensions, item.duration, cost, time.isEmpty ? nil : time]
                .compactMap { $0 }.joined(separator: " · ")
            if !details.isEmpty {
                Text(verbatim: details).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.atelier.facts")
            }
            if let disclosure = item.asset.previewExportDisclosure(dimensions: previewDimensions) {
                Text(verbatim: disclosure).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.atelier.export.previewDisclosure")
            }
        }
        .padding(.vertical, LAASpacing.x2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    private var actions: some View {
        HStack(spacing: LAASpacing.x2) {
            Button { start(desktop || item.asset.kind == "audio" ? .file : .photos) } label: {
                Label { Text(verbatim: item.asset.exportsPreview ? "Save Preview" : "Save") }
                    icon: { Image(systemName: "square.and.arrow.down") }
            }
                .laaButton(.secondary)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!canExport || transferTask != nil)
                .accessibilityIdentifier("laa.atelier.save")
            Button { start(.share) } label: {
                Label { Text(verbatim: item.asset.exportsPreview ? "Share Preview" : "Share") }
                    icon: { Image(systemName: "square.and.arrow.up") }
            }
                .laaButton(.text)
                .disabled(!canExport || transferTask != nil)
                .accessibilityIdentifier("laa.atelier.share")
            LAAChromeIconMenu(systemName: "ellipsis", label: "More", identifier: "laa.atelier.more") {
                Button(String("Copy Prompt")) { UIPasteboard.general.string = item.prompt }
                if !desktop {
                    Button(item.asset.exportsPreview ? String("Save Preview File") : String("Save File")) { start(.file) }
                        .disabled(!canExport || transferTask != nil)
                }
            }
        }
    }

    private func start(_ destination: Export) {
        guard canExport, transferTask == nil else { return }
        notice = "作品を準備しています。"
        transferTask = Task {
            defer { transferTask = nil }
            await transfer.load(path: item.asset.originalUrl ?? media, bridge: bridge, downloadName: item.asset.name)
            guard !Task.isCancelled, authorized else { transfer.cleanup(); return }
            guard let file = transfer.file else { notice = transfer.error; return }
            if destination != .photos {
                notice = nil
                export = destination
                return
            }
            defer { transfer.cleanup() }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard !Task.isCancelled, authorized else { return }
            guard access == .authorized || access == .limited else {
                notice = "写真への追加が許可されていません。設定で許可するか、ファイルに保存してください。"
                return
            }
            do {
                let type: PHAssetResourceType = item.isVideo ? .video : .photo
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: file, options: nil)
                }
                notice = "写真に保存しました。"
            } catch {
                notice = "写真に保存できませんでした。ファイルに保存してください。"
            }
        }
    }
}

private struct LAAAtelierFileExporter: UIViewControllerRepresentable {
    let url: URL
    let finished: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: @MainActor () -> Void
        init(finished: @escaping @MainActor () -> Void) { self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            Task { @MainActor in finished() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Task { @MainActor in finished() }
        }
    }
}
#endif

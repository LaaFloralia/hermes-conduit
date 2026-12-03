#if LAA_BUILD
import SwiftUI
import PDFKit
import QuickLook
import ImageIO

@MainActor
final class LAAStudioPreviewLoader: ObservableObject {
    @Published var file: URL?
    @Published var image: UIImage?
    @Published var loading = false
    @Published var error: String?
    @Published private(set) var dimensions: String?
    private var worker: Task<Downloaded, Error>?
    private var generation = UUID()

    private struct Downloaded {
        let url: URL
        let image: CGImage?
        let dimensions: String?
    }
    func load(path: String?, bridge: LAABridgeSession, downloadName: String? = nil) async {
        cleanup()
        let generation = self.generation
        error = nil
        #if DEBUG
        if LAAStudioData.fixture != nil, downloadName == nil,
           let path, let cover = LAAStudioData.fixtureCover(path: path) {
            image = cover
            return
        }
        #endif
        guard let path = LAAStudioMedia.bridgePath(path), let ext = path.split(separator: ".").last.map(String.init),
              let mime = Self.mime[ext] else { error = LAACopy.Studio.unsupported; return }
        guard LAAStudioData.available(bridge) else { return }
        loading = true
        let revision = bridge.revision
        #if DEBUG
        let fixtureData = LAAStudioData.fixture == nil ? nil : LAAStudioData.fixtureCover(path: path)?.pngData()
        #else
        let fixtureData: Data? = nil
        #endif
        let work = Task.detached(priority: .userInitiated) {
            try await Self.download(path: path, ext: ext, mime: mime, downloadName: downloadName, fixtureData: fixtureData, bridge: bridge)
        }
        worker = work
        defer { if generation == self.generation { worker = nil; loading = false } }
        do {
            let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, generation == self.generation, revision == bridge.revision, LAAStudioData.available(bridge) else {
                Self.removeFileDirectory(result.url)
                return
            }
            image = result.image.map { UIImage(cgImage: $0) }
            dimensions = result.dimensions
            file = result.url
        } catch is CancellationError { }
        catch {
            guard generation == self.generation, !Task.isCancelled, revision == bridge.revision, LAAStudioData.available(bridge) else { return }
            self.error = downloadName == nil ? "プレビューを開けません。Driveの納品を確認してください。" :
                "作品のファイルを読み取れません。接続を確認してから再試行してください。"
        }
    }

    private nonisolated static func download(path: String, ext: String, mime: String, downloadName: String?,
                                             fixtureData: Data?, bridge: LAABridgeSession) async throws -> Downloaded {
        try Task.checkCancellation()
        let limit: Int64 = (ext == "mp4" ? 256 : 128) * 1024 * 1024
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("LAAStudio-\(UUID().uuidString)", isDirectory: true)
        let stem = downloadName.map { ($0 as NSString).deletingPathExtension }
        let safeStem = stem.flatMap { $0.range(of: #"^[a-zA-Z0-9-]{1,120}$"#, options: .regularExpression) != nil ? $0 : nil }
        let destination = dir.appendingPathComponent("\(safeStem ?? "preview").\(ext)")
        var finished = false
        defer { if !finished { try? fm.removeItem(at: dir) } }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        if let fixtureData {
            try fixtureData.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            guard fm.createFile(atPath: destination.path, contents: nil,
                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
                throw LAABridgeError.invalidResponse
            }
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }
            var offset: Int64 = 0
            var total: Int64?
            repeat {
                try Task.checkCancellation()
                let timeout: TimeInterval? = path.hasPrefix("/v1/studio/media/catalog/") ? 150 : nil
                let part = try await bridge.driveRange(path: path, offset: offset, length: LAADriveContent.chunkSize, timeout: timeout)
                try Task.checkCancellation()
                guard part.total > 0, part.total <= limit, total == nil || total == part.total, part.mimeType?.lowercased() == mime,
                      !part.data.isEmpty, Int64(part.data.count) <= part.total - offset else { throw LAABridgeError.invalidResponse }
                total = part.total
                try handle.write(contentsOf: part.data)
                offset += Int64(part.data.count)
            } while offset < (total ?? 0)
            try handle.synchronize()
        }
        var image: CGImage?
        var dimensions: String?
        if downloadName == nil && ["jpg", "png", "webp"].contains(ext) {
            guard let source = CGImageSourceCreateWithURL(destination as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2400, kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw LAABridgeError.invalidResponse }
            image = thumbnail
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
                dimensions = "\(width) × \(height)"
            }
        } else if ext == "pdf" && PDFDocument(url: destination) == nil { throw LAABridgeError.invalidResponse }
        try Task.checkCancellation()
        finished = true
        return .init(url: destination, image: image, dimensions: dimensions)
    }

    func cleanup() {
        generation = UUID()
        worker?.cancel(); worker = nil
        if let file { Self.removeFileDirectory(file) }
        file = nil; image = nil; dimensions = nil; loading = false; error = nil
    }

    private nonisolated static func removeFileDirectory(_ file: URL) {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }
    private static let mime = ["jpg": "image/jpeg", "png": "image/png", "webp": "image/webp",
                               "pdf": "application/pdf", "usdz": "model/vnd.usdz+zip", "mp4": "video/mp4", "mp3": "audio/mpeg"]
}

struct LAAStudioFilePreview: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @StateObject private var loader = LAAStudioPreviewLoader()
    @State private var attempt = 0
    let path: String?
    var driveURL: String? = nil
    var onDimensions: (String?) -> Void = { _ in }
    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            if loader.loading && loader.image == nil && loader.file == nil {
                RoundedRectangle(cornerRadius: LAARadius.card).fill(LAAColor.subtleSurface).frame(height: 240)
                    .accessibilityLabel(Text(verbatim: "Loading document")).accessibilityIdentifier("laa.studio.document.loading")
            }
            if let image = loader.image { Image(uiImage: image).resizable().scaledToFit() }
            else if let file = loader.file, file.pathExtension == "pdf" {
                LAAStudioPDFView(url: file).frame(minHeight: 520)
            } else if let file = loader.file, file.pathExtension == "usdz" {
                LAAStudioQuickLook(url: file).frame(minHeight: 520)
            }
            if let error = loader.error {
                Text(verbatim: error).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                if LAAStudioMedia.bridgePath(path) != nil {
                    Button { attempt += 1 } label: { Text(verbatim: LAACopy.Studio.retry).frame(minHeight: LAASpacing.minimumTouchTarget) }
                }
                if let url = LAAStudioMedia.driveURL(driveURL) {
                    Link(destination: url) { Label { Text(verbatim: "Open in Drive") } icon: { Image(systemName: "arrow.up.right.square") }.frame(minHeight: LAASpacing.minimumTouchTarget) }
                }
            }
        }.task(id: "\(path ?? "")-\(attempt)-\(bridge.revision)") { await loader.load(path: path, bridge: bridge) }
            .onChange(of: loader.dimensions, initial: true) { _, size in onDimensions(size) }
            .onDisappear { loader.cleanup() }
    }
}

private struct LAAStudioPDFView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.document = PDFDocument(url: url); return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

private struct LAAStudioQuickLook: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let view = QLPreviewController(); view.dataSource = context.coordinator; return view
    }
    func updateUIViewController(_ view: QLPreviewController, context: Context) {
        if context.coordinator.url != url { context.coordinator.url = url; view.reloadData() }
    }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
#endif

#if LAA_BUILD
import Combine
import CryptoKit
import Foundation
import ImageIO
import UIKit

struct LAABackgroundKey: Codable, Hashable {
    enum Surface: String, Codable { case chat, group }
    let dashboard: UUID
    let profile: String
    let conversation: String
    let surface: Surface

    var fileID: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct LAABackground: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case paper, tealNight, ink, photo }
    /// How the conversation draws its message bubbles: the opaque surfaces
    /// (`standard`) or Liquid Glass (owner, 2026-11-16). Saved with the
    /// background, per conversation.
    enum Bubble: String, Codable, CaseIterable { case standard, glass }
    /// How a photo background fits the screen (`auto` adapts portrait vs landscape like iOS Wallpaper).
    enum FitMode: String, Codable, CaseIterable { case auto, fit, fill }
    var kind: Kind = .paper
    var dim: Double = 0
    var blur: Double = 0
    /// Maximum encoded RGB component in the saved photo, in sRGB. It is a
    /// conservative bound on every pixel, including bright coloured pixels.
    var brightestComponent: Double = 1
    /// The photo's darkest region, a cell about a glyph wide, in encoded sRGB:
    /// what dark ink is judged against, as light ink is against the brightest
    /// pixel. Nil until sampled; the store samples an older record once.
    var darkestRegion: Double? = nil
    var photoID: String? = nil
    /// The bubbles the owner chose in the sheet; nil follows the background.
    var bubbleChoice: Bubble? = nil
    var fitMode: FitMode = .auto
    var photoScale: Double = 1.0
    var photoOffsetY: Double = 0.0

    /// The bubbles drawn: the owner's choice, otherwise Liquid Glass over a
    /// picture and the standard bubbles elsewhere (owner, 2026-11-16 07:00).
    var bubble: Bubble { bubbleChoice ?? (kind == .photo ? .glass : .standard) }

    private enum CodingKeys: String, CodingKey {
        case kind, dim, blur, brightestComponent, darkestRegion
        case photoID, bubbleChoice, bubble, fitMode, photoScale, photoOffsetY
    }

    init(kind: Kind = .paper, dim: Double = 0, blur: Double = 0, brightestComponent: Double = 1,
         darkestRegion: Double? = nil, photoID: String? = nil, bubbleChoice: Bubble? = nil,
         fitMode: FitMode = .auto, photoScale: Double = 1.0, photoOffsetY: Double = 0.0) {
        self.kind = kind; self.dim = dim; self.blur = blur
        self.brightestComponent = brightestComponent; self.photoID = photoID; self.bubbleChoice = bubbleChoice
        self.darkestRegion = darkestRegion
        self.fitMode = fitMode; self.photoScale = photoScale; self.photoOffsetY = photoOffsetY
    }

    /// Records saved before the choice have no `bubbleChoice` and follow the
    /// background. The first glass build (2611151632) wrote `bubble` on every
    /// save, so only its `glass` records a choice; its `standard` and an
    /// unknown value follow the background too.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        dim = try container.decode(Double.self, forKey: .dim)
        blur = try container.decode(Double.self, forKey: .blur)
        brightestComponent = try container.decode(Double.self, forKey: .brightestComponent)
        darkestRegion = (try? container.decodeIfPresent(Double.self, forKey: .darkestRegion)) ?? nil
        photoID = try container.decodeIfPresent(String.self, forKey: .photoID)
        if let choice = try? container.decodeIfPresent(Bubble.self, forKey: .bubbleChoice) {
            bubbleChoice = choice
        } else if (try? container.decodeIfPresent(Bubble.self, forKey: .bubble)) == .glass {
            bubbleChoice = .glass
        }
        fitMode = (try? container.decodeIfPresent(FitMode.self, forKey: .fitMode)) ?? .auto
        photoScale = (try? container.decodeIfPresent(Double.self, forKey: .photoScale)) ?? 1.0
        photoOffsetY = (try? container.decodeIfPresent(Double.self, forKey: .photoOffsetY)) ?? 0.0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(dim, forKey: .dim)
        try container.encode(blur, forKey: .blur)
        try container.encode(brightestComponent, forKey: .brightestComponent)
        try container.encodeIfPresent(darkestRegion, forKey: .darkestRegion)
        try container.encodeIfPresent(photoID, forKey: .photoID)
        try container.encodeIfPresent(bubbleChoice, forKey: .bubbleChoice)
        try container.encode(fitMode, forKey: .fitMode)
        try container.encode(photoScale, forKey: .photoScale)
        try container.encode(photoOffsetY, forKey: .photoOffsetY)
    }

    var safeDim: Double {
        kind == .photo ? max(dim.clamped(to: 0...0.6), Self.minimumDim(brightestComponent)) : 0
    }

    /// The black drawn over the photo. The automatic part keeps light ink
    /// legible, so only the dark appearance needs it: under dark ink it only
    /// greyed the picture (owner's 7:45 capture, 2026-12-25).
    func appliedDim(dark: Bool) -> Double {
        guard kind == .photo else { return 0 }
        return dark ? safeDim : (dim.isFinite ? dim.clamped(to: 0...0.6) : 0)
    }

    static func minimumDim(_ maxComponent: Double) -> Double {
        let component = maxComponent.clamped(to: 0...1)
        guard component > 0 else { return 0 }
        // Leave room for 8-bit rounding while meeting the 4.5:1 floor.
        let limit = 1.055 * pow((1.05 / 4.6 - 0.05), 1 / 2.4) - 0.055
        return max(0, min(1, 1 - limit / component))
    }

    mutating func normalize() {
        dim = dim.isFinite ? dim.clamped(to: 0...0.6) : 0
        blur = blur.isFinite ? blur.clamped(to: 0...20) : 0
        brightestComponent = brightestComponent.isFinite ? brightestComponent.clamped(to: 0...1) : 1
        darkestRegion = darkestRegion.flatMap { $0.isFinite ? $0.clamped(to: 0...1) : nil }
        photoScale = photoScale.isFinite ? photoScale.clamped(to: 0.5...3.0) : 1.0
        photoOffsetY = photoOffsetY.isFinite ? photoOffsetY.clamped(to: -0.5...0.5) : 0.0
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, self)) }
}

/// Each setting and its local photo belong to a single dashboard/profile/id.
/// The hash prevents a server-provided id from becoming a filesystem path.
@MainActor
final class LAABackgroundStore: ObservableObject {
    private struct Record: Codable {
        let key: LAABackgroundKey
        let background: LAABackground
    }
    static let shared = LAABackgroundStore()
    @Published private(set) var revision = 0
    private let directory: URL
    private var settingCache: [LAABackgroundKey: LAABackground] = [:]
    private var imageCache: [String: UIImage] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LAAConversationBackgrounds", isDirectory: true)
        if FileManager.default.fileExists(atPath: self.directory.path) {
            try? excludeFromBackup()
        }
    }

    private func isValidPhotoID(_ id: String?) -> Bool {
        guard let id, id.count == 64, id.allSatisfy({ "0123456789abcdef".contains($0) }) else { return false }
        return true
    }

    private func photoURL(_ id: String) -> URL {
        directory.appendingPathComponent(id + ".jpg")
    }

    func setting(for key: LAABackgroundKey) -> LAABackground {
        if let cached = settingCache[key] {
            if cached.kind == .photo {
                if let photoID = cached.photoID, isValidPhotoID(photoID),
                   FileManager.default.fileExists(atPath: photoURL(photoID).path) {
                    return cached
                }
                if let photoID = cached.photoID { imageCache.removeValue(forKey: photoID) }
                let fallback = LAABackground(bubbleChoice: cached.bubbleChoice)
                settingCache[key] = fallback
                return fallback
            }
            return cached
        }
        guard let data = try? Data(contentsOf: settingURL(key)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.key == key else {
            let fallback = LAABackground()
            settingCache[key] = fallback
            return fallback
        }
        var value = record.background
        value.normalize()
        if value.kind == .photo && image(named: value.photoID) == nil {
            let fallback = LAABackground(bubbleChoice: value.bubbleChoice)
            settingCache[key] = fallback
            return fallback
        }
        if value.kind == .photo, value.darkestRegion == nil, let photo = image(named: value.photoID)?.cgImage {
            // A photo saved before the sample: read it once and keep it.
            value.darkestRegion = LAABackgroundPhoto.darkestRegion(photo)
            try? JSONEncoder().encode(Record(key: key, background: value)).write(to: settingURL(key), options: .atomic)
        }
        settingCache[key] = value
        return value
    }

    func image(for key: LAABackgroundKey) -> UIImage? {
        let value = setting(for: key)
        guard value.kind == .photo else { return nil }
        return image(named: value.photoID)
    }

    private func image(named id: String?) -> UIImage? {
        guard let id, isValidPhotoID(id) else { return nil }
        let url = photoURL(id)
        if let cached = imageCache[id] {
            if FileManager.default.fileExists(atPath: url.path) { return cached }
            imageCache.removeValue(forKey: id)
            return nil
        }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        imageCache[id] = image
        return image
    }

    func save(_ value: LAABackground, for key: LAABackgroundKey) throws {
        try ensureDirectory()
        var normalized = value
        normalized.normalize()
        if normalized.kind != .photo { normalized.photoID = nil }
        if normalized.kind == .photo && image(named: normalized.photoID) == nil { throw LAABackgroundError.missingPhoto }
        try JSONEncoder().encode(Record(key: key, background: normalized)).write(to: settingURL(key), options: .atomic)
        settingCache[key] = normalized
        revision += 1
        try removeUnreferencedPhotos()
    }

    func savePhoto(_ data: Data, for key: LAABackgroundKey, dim: Double, blur: Double,
                   fitMode: LAABackground.FitMode? = nil, photoScale: Double? = nil, photoOffsetY: Double? = nil) throws {
        let photo = try LAABackgroundPhoto.prepare(data)
        try ensureDirectory()
        let existing = setting(for: key)
        let photoID = SHA256.hash(data: photo.data).map { String(format: "%02x", $0) }.joined()
        try photo.data.write(to: photoURL(photoID), options: .atomic)
        if let decoded = UIImage(data: photo.data) {
            imageCache[photoID] = decoded
        }
        do {
            try save(LAABackground(kind: .photo, dim: dim, blur: blur, brightestComponent: photo.maxComponent,
                                   darkestRegion: photo.darkestRegion, photoID: photoID,
                                   bubbleChoice: existing.bubbleChoice,
                                   fitMode: fitMode ?? existing.fitMode,
                                   photoScale: photoScale ?? existing.photoScale,
                                   photoOffsetY: photoOffsetY ?? existing.photoOffsetY), for: key)
        } catch {
            try? removeUnreferencedPhotos()
            throw error
        }
    }

    func removeAll(dashboardID: UUID) throws {
        settingCache = settingCache.filter { $0.key.dashboard != dashboardID }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        defer { revision += 1 }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.key.dashboard == dashboardID else { continue }
            try FileManager.default.removeItem(at: url)
        }
        try removeUnreferencedPhotos()
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try excludeFromBackup()
    }

    private func excludeFromBackup() throws {
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func removeUnreferencedPhotos() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var references = Set<String>()
        for url in files where url.pathExtension == "json" {
            let data = try Data(contentsOf: url)
            guard let record = try? JSONDecoder().decode(Record.self, from: data) else { return }
            let value = record.background
            if value.kind == .photo, let id = value.photoID { references.insert(id) }
        }
        for url in files where url.pathExtension == "jpg" {
            let id = url.deletingPathExtension().lastPathComponent
            guard isValidPhotoID(id), !references.contains(id) else { continue }
            imageCache.removeValue(forKey: id)
            try FileManager.default.removeItem(at: url)
        }
    }

    private func settingURL(_ key: LAABackgroundKey) -> URL { directory.appendingPathComponent(key.fileID + ".json") }
}

enum LAABackgroundError: Error { case invalidPhoto, missingPhoto }

enum LAABackgroundPhoto {
    static func prepare(_ data: Data) throws -> (data: Data, maxComponent: Double, darkestRegion: Double) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.84),
              let saved = UIImage(data: jpeg)?.cgImage else { throw LAABackgroundError.invalidPhoto }
        let width = saved.width, height = saved.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw LAABackgroundError.invalidPhoto }
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw LAABackgroundError.invalidPhoto
            }
            context.draw(saved, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var brightest: UInt8 = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            brightest = max(brightest, pixels[index], pixels[index + 1], pixels[index + 2])
        }
        return (jpeg, Double(brightest) / 255, darkestRegion(saved))
    }

    /// The darkest cell of the photo drawn 32 cells across its shorter side:
    /// about 14 pt each on a 440 pt screen, the ground one glyph sits on.
    /// Read when a photo is saved or first loaded, never per visible row.
    /// An unreadable photo counts as black, the hardest ground for dark ink.
    static func darkestRegion(_ photo: CGImage) -> Double {
        let shorter = min(photo.width, photo.height)
        guard shorter > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return 0 }
        let step = max(1, Double(shorter) / 32)
        let width = max(1, Int((Double(photo.width) / step).rounded()))
        let height = max(1, Int((Double(photo.height) / step).rounded()))
        var cells = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = cells.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        return stride(from: 0, to: cells.count, by: 4).map { index in
            (0.2126 * Double(cells[index]) + 0.7152 * Double(cells[index + 1]) + 0.0722 * Double(cells[index + 2])) / 255
        }.min() ?? 0
    }
}
#endif

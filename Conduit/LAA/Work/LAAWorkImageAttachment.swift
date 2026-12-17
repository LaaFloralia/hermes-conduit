import ImageIO
import UIKit

/// How a picture goes up to a Work Session: a JPEG of at most `maxBytes`
/// (four fit the Bridge's 4 MiB image budget, `bridge/src/sessions/service.mjs`
/// parseImages) with its longest side at most 1600 px. Quality, then size, steps
/// down until it fits, so an ordinary iPhone screenshot or photo goes up as
/// picked and the owner is never asked to shrink it (req_4eeb67a53042).
///
/// A picked file is decoded straight to that size from its bytes (ImageIO
/// thumbnail, orientation applied): a 48 MP photo never becomes a full-size
/// bitmap in memory, and the work runs off the main thread.
enum LAAWorkImageAttachment {
    /// Pictures one message carries (the Bridge refuses a fifth).
    static let maxPictures = 4
    /// One picture's JPEG bytes: four fit the Bridge's 4 MiB budget.
    static let maxBytes = 900_000
    /// Longest sides tried in turn, largest first.
    static let sides: [CGFloat] = [1600, 1280, 1024, 800, 640]
    /// JPEG qualities tried at each side.
    static let qualities: [CGFloat] = [0.7, 0.55, 0.4]

    enum Failure: Error, Equatable {
        /// The bytes aren't a picture ImageIO reads.
        case unreadable
        /// Not even the smallest step fits (never seen with a real picture).
        case tooLarge
        /// The message already carries `maxPictures`.
        case tooMany
    }

    static func message(_ failure: Failure) -> String {
        switch failure {
        case .unreadable: return "画像を読み込めませんでした。JPEG・PNG・HEICの画像を選んでください。"
        case .tooLarge: return "画像を送れる大きさ（1枚900KB）まで縮められませんでした。別の画像を選んでください。"
        case .tooMany: return "画像は1回に\(maxPictures)枚までです。"
        }
    }

    /// Whether `text` is one of these refusals.
    static func isRefusal(_ text: String) -> Bool {
        [Failure.unreadable, .tooLarge, .tooMany].contains { message($0) == text }
    }

    /// The upload JPEG for a picked file's bytes.
    static func jpeg(fromData data: Data, maxBytes: Int = maxBytes) -> Result<Data, Failure> {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return .failure(.unreadable) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let longest = max(width, height)
        // Never enlarged: a small picture keeps its own size.
        let first = longest > 0 ? min(sides[0], CGFloat(longest)) : sides[0]
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(first.rounded()),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .failure(.unreadable)
        }
        guard let jpeg = jpeg(from: UIImage(cgImage: thumbnail, scale: 1, orientation: .up), maxBytes: maxBytes) else {
            return .failure(.tooLarge)
        }
        return .success(jpeg)
    }

    /// The upload JPEG for a picture already in memory (pasted, or drawn).
    /// The renderer works at scale 1: at the screen's scale an iPhone
    /// screenshot came out three times the cap and was refused.
    static func jpeg(from image: UIImage, maxBytes: Int = maxBytes) -> Data? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longest = max(pixels.width, pixels.height)
        guard longest > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        var tried = Set<Int>()
        for cap in sides {
            let side = min(cap, longest)
            guard tried.insert(Int(side.rounded())).inserted else { continue }
            let factor = side / longest
            let size = CGSize(width: max(1, (pixels.width * factor).rounded()), height: max(1, (pixels.height * factor).rounded()))
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                // laa-design:allow hard-colour jpeg-upload-matte (JPEG has no alpha: the upload is flattened on white; never drawn as app UI)
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in qualities {
                if let data = resized.jpegData(compressionQuality: quality), data.count <= maxBytes { return data }
            }
        }
        return nil
    }
}

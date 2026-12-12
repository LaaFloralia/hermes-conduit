#!/usr/bin/env swift
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

// Measures per-staff alpha bounds (alpha > 24/255) across >=12 evenly spaced
// frames of `<name>-thinking-512.mov` and the still `<name>-avatar-512.png`,
// computes median height/centerX/bottom, and either writes or verifies
// `Conduit/LAA/Staff/StaffArtMetrics.swift`.
//
// Usage:
//   swift scripts/laa/staff_3d/measure_art_bounds.swift --write [assetsDir] [--out path]
//   swift scripts/laa/staff_3d/measure_art_bounds.swift --check [assetsDir] [--out path]

struct ArtBox {
    let height: Double
    let centerX: Double
    let bottom: Double
}

struct MeasuredStaff {
    let rawValue: String
    let still: ArtBox
    let thinking: ArtBox
    let sampleCount: Int

    var scale: Double {
        guard thinking.height > 0 else { return 1.0 }
        return min(1.6, max(1.0, still.height / thinking.height))
    }

    var offsetX: Double {
        still.centerX - (0.5 + (thinking.centerX - 0.5) * scale)
    }

    var offsetY: Double {
        still.bottom - (0.5 + (thinking.bottom - 0.5) * scale)
    }

    var compensatedHeight: Double {
        thinking.height * scale
    }

    var compensatedBottom: Double {
        0.5 + (thinking.bottom - 0.5) * scale + offsetY
    }

    var heightErrorFraction: Double {
        guard still.height > 0 else { return 0 }
        return (compensatedHeight - still.height) / still.height
    }

    var bottomErrorFraction: Double {
        compensatedBottom - still.bottom
    }
}

let orderedStaff: [String] = [
    "monet",
    "cmo",
    "cfo",
    "cpo",
    "cto",
    "clo",
    "cso",
    "design",
    "researcher",
    "reviewer",
    "argus",
    "cro",
    "monet-uncensored",
    "monet-dots",
]

let alphaThreshold: UInt8 = 24
let sampleFrames = 16
let maxHeightError = 0.03
let maxBottomError = 0.015

func round6(_ v: Double) -> Double {
    (v * 1_000_000.0).rounded() / 1_000_000.0
}

func format6(_ v: Double) -> String {
    let r = round6(v)
    return String(format: "%.6f", r == 0 ? 0.0 : r)
}

func measureImage(_ cg: CGImage) -> ArtBox? {
    let w = cg.width
    let h = cg.height
    guard w > 0, h > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &buf,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

    var minX = w
    var maxX = -1
    var minY = h
    var maxY = -1
    for y in 0..<h {
        let row = y * w * 4
        for x in 0..<w {
            if buf[row + x * 4 + 3] > alphaThreshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    guard maxX >= minX, maxY >= minY else { return nil }
    let height = Double(maxY - minY + 1) / Double(h)
    let centerX = (Double(minX) + Double(maxX + 1)) * 0.5 / Double(w)
    let bottom = Double(maxY + 1) / Double(h)
    return ArtBox(height: round6(height), centerX: round6(centerX), bottom: round6(bottom))
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    let count = sorted.count
    guard count > 0 else { return 0 }
    if count % 2 == 1 {
        return round6(sorted[count / 2])
    }
    return round6((sorted[count / 2 - 1] + sorted[count / 2]) * 0.5)
}

func loadDurationSeconds(_ asset: AVURLAsset) -> Double? {
    let sem = DispatchSemaphore(value: 0)
    var result: Double?
    Task.detached {
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds > 0 {
                result = seconds
            }
        }
        sem.signal()
    }
    sem.wait()
    return result
}

func extractFrame(_ generator: AVAssetImageGenerator, at time: CMTime) -> CGImage? {
    let sem = DispatchSemaphore(value: 0)
    var image: CGImage?
    generator.generateCGImageAsynchronously(for: time) { cg, _, _ in
        image = cg
        sem.signal()
    }
    sem.wait()
    return image
}

func measureStaff(_ rawValue: String, in assetsRoot: URL) -> MeasuredStaff? {
    let dir = assetsRoot.appendingPathComponent(rawValue, isDirectory: true)
    let stillURL = dir.appendingPathComponent("\(rawValue)-avatar-512.png")
    let thinkingURL = dir.appendingPathComponent("\(rawValue)-thinking-512.mov")

    guard let source = CGImageSourceCreateWithURL(stillURL as CFURL, nil),
          let stillCG = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let stillBox = measureImage(stillCG) else {
        fputs("error: failed to read still \(stillURL.path)\n", stderr)
        return nil
    }

    guard FileManager.default.fileExists(atPath: thinkingURL.path) else {
        fputs("error: missing thinking clip \(thinkingURL.path)\n", stderr)
        return nil
    }

    let asset = AVURLAsset(url: thinkingURL)
    guard let duration = loadDurationSeconds(asset) else {
        fputs("error: invalid duration for \(thinkingURL.path)\n", stderr)
        return nil
    }

    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero

    var heights: [Double] = []
    var centerXs: [Double] = []
    var bottoms: [Double] = []

    for i in 0..<sampleFrames {
        let fraction = Double(i) / Double(sampleFrames)
        let t = CMTime(seconds: duration * fraction, preferredTimescale: 600)
        if let cg = extractFrame(generator, at: t), let box = measureImage(cg) {
            heights.append(box.height)
            centerXs.append(box.centerX)
            bottoms.append(box.bottom)
        }
    }

    guard heights.count >= 12 else {
        fputs("error: sampled only \(heights.count) frames for \(rawValue) (need >= 12)\n", stderr)
        return nil
    }

    let thinkingBox = ArtBox(
        height: median(heights),
        centerX: median(centerXs),
        bottom: median(bottoms)
    )
    return MeasuredStaff(rawValue: rawValue, still: stillBox, thinking: thinkingBox, sampleCount: heights.count)
}

func renderSwiftFile(_ entries: [MeasuredStaff]) -> String {
    var lines: [String] = []
    lines.append("#if LAA_BUILD")
    lines.append("import Foundation")
    lines.append("")
    lines.append("// Generated by scripts/laa/staff_3d/measure_art_bounds.swift --write")
    lines.append("// Do not edit by hand; re-run the generator after changing staff still or thinking clips.")
    lines.append("")
    lines.append("/// Normalized alpha-bounds box (alpha > 24/255) within a square mascot frame (0...1).")
    lines.append("struct LAAStaffArtBox: Equatable, Sendable {")
    lines.append("    let height: Double")
    lines.append("    let centerX: Double")
    lines.append("    let bottom: Double")
    lines.append("}")
    lines.append("")
    lines.append("/// Visual transform applied to the thinking video layer so its character matches")
    lines.append("/// the still's height and bottom-center without changing layout frame or hit testing.")
    lines.append("/// Apply `.scaleEffect(scale, anchor: .center)` then `.offset(x: offsetX * size, y: offsetY * size)`.")
    lines.append("struct LAAStaffArtCompensation: Equatable, Sendable {")
    lines.append("    let scale: Double")
    lines.append("    let offsetX: Double")
    lines.append("    let offsetY: Double")
    lines.append("")
    lines.append("    static let identity = LAAStaffArtCompensation(scale: 1.0, offsetX: 0.0, offsetY: 0.0)")
    lines.append("}")
    lines.append("")
    lines.append("/// Per-staff measured still and thinking clip alpha bounds, plus derived compensation.")
    lines.append("struct LAAStaffArtMetrics: Equatable, Sendable {")
    lines.append("    let still: LAAStaffArtBox")
    lines.append("    let thinking: LAAStaffArtBox")
    lines.append("")
    lines.append("    static let minScale: Double = 1.0")
    lines.append("    static let maxScale: Double = 1.6")
    lines.append("")
    lines.append("    var scale: Double {")
    lines.append("        guard thinking.height > 0 else { return 1.0 }")
    lines.append("        let raw = still.height / thinking.height")
    lines.append("        return min(Self.maxScale, max(Self.minScale, raw))")
    lines.append("    }")
    lines.append("")
    lines.append("    var compensation: LAAStaffArtCompensation {")
    lines.append("        let s = scale")
    lines.append("        let offsetX = still.centerX - (0.5 + (thinking.centerX - 0.5) * s)")
    lines.append("        let offsetY = still.bottom - (0.5 + (thinking.bottom - 0.5) * s)")
    lines.append("        return LAAStaffArtCompensation(scale: s, offsetX: offsetX, offsetY: offsetY)")
    lines.append("    }")
    lines.append("")
    lines.append("    var compensatedHeight: Double {")
    lines.append("        thinking.height * scale")
    lines.append("    }")
    lines.append("")
    lines.append("    var compensatedBottom: Double {")
    lines.append("        let comp = compensation")
    lines.append("        return 0.5 + (thinking.bottom - 0.5) * comp.scale + comp.offsetY")
    lines.append("    }")
    lines.append("")
    lines.append("    /// Measured metrics keyed by `LAAStaff.rawValue`.")
    lines.append("    static let table: [String: LAAStaffArtMetrics] = [")
    for entry in entries {
        lines.append("        \"\(entry.rawValue)\": LAAStaffArtMetrics(")
        lines.append("            still: LAAStaffArtBox(height: \(format6(entry.still.height)), centerX: \(format6(entry.still.centerX)), bottom: \(format6(entry.still.bottom))),")
        lines.append("            thinking: LAAStaffArtBox(height: \(format6(entry.thinking.height)), centerX: \(format6(entry.thinking.centerX)), bottom: \(format6(entry.thinking.bottom)))")
        lines.append("        ),")
    }
    lines.append("    ]")
    lines.append("")
    lines.append("    static func metrics(for rawValue: String) -> LAAStaffArtMetrics? {")
    lines.append("        table[rawValue]")
    lines.append("    }")
    lines.append("")
    lines.append("    /// Returns the thinking compensation for a staff raw value when a thinking clip")
    lines.append("    /// is playing; returns `.identity` (scale 1, zero offset) when no thinking clip plays.")
    lines.append("    static func compensation(for rawValue: String, isThinkingClip: Bool) -> LAAStaffArtCompensation {")
    lines.append("        guard isThinkingClip, let metrics = table[rawValue] else { return .identity }")
    lines.append("        return metrics.compensation")
    lines.append("    }")
    lines.append("")
    lines.append("    /// Returns the thinking compensation for a Hermes profile (`laa-<rawValue>`).")
    lines.append("    static func compensation(forProfile profile: String, isThinkingClip: Bool) -> LAAStaffArtCompensation {")
    lines.append("        guard isThinkingClip else { return .identity }")
    lines.append("        let normalized = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()")
    lines.append("        guard normalized.hasPrefix(\"laa-\") else { return .identity }")
    lines.append("        return compensation(for: String(normalized.dropFirst(4)), isThinkingClip: true)")
    lines.append("    }")
    lines.append("}")
    lines.append("#endif")
    lines.append("")
    return lines.joined(separator: "\n")
}

// MARK: - CLI

enum Mode {
    case write
    case check
}

let args = Array(CommandLine.arguments.dropFirst())
var mode: Mode?
var assetsDir = "docs/laa/assets/staff"
var outPath = "Conduit/LAA/Staff/StaffArtMetrics.swift"

var idx = 0
while idx < args.count {
    let arg = args[idx]
    switch arg {
    case "--write":
        mode = .write
        idx += 1
    case "--check":
        mode = .check
        idx += 1
    case "--out":
        guard idx + 1 < args.count else {
            fputs("error: --out requires a path\n", stderr)
            exit(2)
        }
        outPath = args[idx + 1]
        idx += 2
    default:
        if arg.hasPrefix("-") {
            fputs("error: unknown option \(arg)\n", stderr)
            exit(2)
        }
        assetsDir = arg
        idx += 1
    }
}

guard let selectedMode = mode else {
    fputs("usage: swift scripts/laa/staff_3d/measure_art_bounds.swift (--write|--check) [assetsDir] [--out path]\n", stderr)
    exit(2)
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let assetsURL = URL(fileURLWithPath: assetsDir, relativeTo: cwd).standardizedFileURL
let outURL = URL(fileURLWithPath: outPath, relativeTo: cwd).standardizedFileURL

var measured: [MeasuredStaff] = []
for rawValue in orderedStaff {
    guard let entry = measureStaff(rawValue, in: assetsURL) else {
        exit(1)
    }
    measured.append(entry)
}

let generated = renderSwiftFile(measured)

var toleranceFailed = false
print("staff\tstillH\tthinkH\tscale\toffX\toffY\thErr%\tbotErr%\tsamples\tstatus")
for m in measured {
    let hErrPct = m.heightErrorFraction * 100.0
    let botErrPct = m.bottomErrorFraction * 100.0
    let ok = abs(m.heightErrorFraction) <= maxHeightError && abs(m.bottomErrorFraction) <= maxBottomError
    if !ok { toleranceFailed = true }
    let status = ok ? "PASS" : "FAIL"
    print(String(
        format: "%@\t%.4f\t%.4f\t%.4f\t%+.4f\t%+.4f\t%+.2f%%\t%+.2f%%\t%d\t%@",
        m.rawValue, m.still.height, m.thinking.height, m.scale, m.offsetX, m.offsetY,
        hErrPct, botErrPct, m.sampleCount, status
    ))
}

switch selectedMode {
case .write:
    do {
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try generated.write(to: outURL, atomically: true, encoding: .utf8)
        print("Wrote \(outURL.path)")
    } catch {
        fputs("error: could not write \(outURL.path): \(error)\n", stderr)
        exit(1)
    }
    if toleranceFailed {
        fputs("error: one or more staff exceeded tolerance (±3.0% height or ±1.5% bottom)\n", stderr)
        exit(1)
    }
case .check:
    guard let existing = try? String(contentsOf: outURL, encoding: .utf8) else {
        fputs("error: missing generated table at \(outURL.path); run --write\n", stderr)
        exit(1)
    }
    if existing != generated {
        fputs("error: \(outURL.path) is stale; re-run with --write\n", stderr)
        exit(1)
    }
    if toleranceFailed {
        fputs("error: one or more staff exceeded tolerance (±3.0% height or ±1.5% bottom)\n", stderr)
        exit(1)
    }
    print("OK: \(outURL.path) is up to date and all \(measured.count) staff are within tolerance.")
}

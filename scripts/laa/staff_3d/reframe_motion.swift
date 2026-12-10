import AVFoundation
import CoreGraphics
import Foundation

// Re-frames each <id>-thinking-512.mov / <id>-research-512.mov so the mascot's rest silhouette
// (frame 1) matches the idle loop's frame 1 (size and position), without leaving the asset-bar
// inscribed circle (alpha > 16, 1.5 px margin) in any frame.
//
// usage: reframe <assets/staff> <outDir> [plan|render]
//   plan   : print and save plan.json only
//   render : also write <outDir>/<id>/<id>-<clip>-512.mov (ffmpeg hevc_videotoolbox, same
//            settings as scripts/laa/staff_3d/matte_loop.py: alpha_quality 0.9, q:v 62, hvc1)
// Frames are handled as premultiplied BGRA end to end (the bytes the decoder returns are the
// premultiplied bytes the original pipeline encoded), so resampling does not fringe.
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let outDir = URL(fileURLWithPath: CommandLine.arguments[2])
let render = CommandLine.arguments.count > 3 && CommandLine.arguments[3] == "render"
let only = CommandLine.arguments.count > 4 ? Set(CommandLine.arguments[4].split(separator: ",").map(String.init)) : nil
let staff = ["monet", "monet-uncensored", "argus", "cfo", "cio", "cos", "cso", "cto", "researcher", "design", "reviewer"]
let N = 512

struct Frame { var bytes: [UInt8] } // BGRA premultiplied, N*N*4, top-down
func decode(_ url: URL) async -> [Frame] {
    let a = AVURLAsset(url: url)
    guard let track = try? await a.loadTracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: a) else { return [] }
    let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    o.alwaysCopiesSampleData = false
    reader.add(o); reader.startReading()
    var out: [Frame] = []
    while let sb = o.copyNextSampleBuffer() {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        precondition(w == N && h == N)
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        var bytes = [UInt8](repeating: 0, count: N * N * 4)
        for y in 0..<N { for i in 0..<(N * 4) { bytes[y * N * 4 + i] = base[y * bpr + i] } }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        out.append(Frame(bytes: bytes))
    }
    return out
}
struct Box { var x0, y0, x1, y1: Double; var w: Double { x1 - x0 }; var h: Double { y1 - y0 } }
func body(_ f: Frame) -> Box { // px units, alpha > 128 (excludes soft contact shadow)
    var x0 = N, y0 = N, x1 = -1, y1 = -1
    for y in 0..<N { for x in 0..<N where f.bytes[(y * N + x) * 4 + 3] > 128 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
    return Box(x0: Double(x0), y0: Double(y0), x1: Double(x1 + 1), y1: Double(y1 + 1))
}
func hull(_ fs: [Frame]) -> [(Double, Double)] {
    var mask = [Bool](repeating: false, count: N * N)
    for f in fs { for i in 0..<(N * N) where f.bytes[i * 4 + 3] > 16 { mask[i] = true } }
    var pts: [(Double, Double)] = []
    for y in 0..<N { // leftmost/rightmost per row, pixel corners
        var l = -1, r = -1
        for x in 0..<N where mask[y * N + x] { if l < 0 { l = x }; r = x }
        if l >= 0 { pts += [(Double(l), Double(y)), (Double(l), Double(y + 1)), (Double(r + 1), Double(y)), (Double(r + 1), Double(y + 1))] }
    }
    pts.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    func cross(_ o: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double { (a.0 - o.0) * (b.1 - o.1) - (a.1 - o.1) * (b.0 - o.0) }
    var lower: [(Double, Double)] = [], upper: [(Double, Double)] = []
    for p in pts { while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }; lower.append(p) }
    for p in pts.reversed() { while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }; upper.append(p) }
    return Array(lower.dropLast() + upper.dropLast())
}
// Transform: out = in * s + (tx, ty), px units.
func fits(_ h: [(Double, Double)], _ s: Double, _ tx: Double, _ ty: Double) -> Bool {
    let c = Double(N) / 2, r = c - 1.5
    for (x, y) in h { let X = x * s + tx - c, Y = y * s + ty - c; if X * X + Y * Y > r * r { return false } }
    return true
}
func err(_ cb: Box, _ ib: Box, _ s: Double, _ tx: Double, _ ty: Double) -> Double {
    max(abs(cb.x0 * s + tx - ib.x0), abs(cb.x1 * s + tx - ib.x1), abs(cb.y0 * s + ty - ib.y0), abs(cb.y1 * s + ty - ib.y1))
}
func plan(_ cb: Box, _ ib: Box, _ h: [(Double, Double)]) -> (Double, Double, Double, Double) {
    let target = (ib.h / cb.h + ib.w / cb.w) / 2
    var best = (1.0, 0.0, 0.0, err(cb, ib, 1, 0, 0)) // keep as is
    var s = target
    while s >= 1.0 {
        // centre-aligned translation, then a spiral of offsets ordered by error
        let tx0 = (ib.x0 + ib.x1) / 2 - (cb.x0 + cb.x1) / 2 * s
        let ty0 = (ib.y0 + ib.y1) / 2 - (cb.y0 + cb.y1) / 2 * s
        var cands: [(Double, Double, Double)] = []
        for iy in -96...96 { for ix in -96...96 {
            let tx = tx0 + Double(ix) * 0.5, ty = ty0 + Double(iy) * 0.5
            let e = err(cb, ib, s, tx, ty)
            if e < best.3 { cands.append((e, tx, ty)) }
        } }
        cands.sort { $0.0 < $1.0 }
        for (e, tx, ty) in cands where fits(h, s, tx, ty) { if e < best.3 { best = (s, tx, ty, e) }; break }
        s -= 0.0025
    }
    return best
}
func transform(_ f: Frame, _ s: Double, _ tx: Double, _ ty: Double) -> [UInt8] {
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let provider = CGDataProvider(data: Data(f.bytes) as CFData)!
    let img = CGImage(width: N, height: N, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: N * 4, space: cs, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    var out = [UInt8](repeating: 0, count: N * N * 4)
    out.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: N, height: N, bitsPerComponent: 8, bytesPerRow: N * 4, space: cs, bitmapInfo: info.rawValue)!
        ctx.interpolationQuality = .high
        // CG origin is bottom-left; our top-down (x, y) -> CG (x, N - y)
        let w = Double(N) * s
        ctx.draw(img, in: CGRect(x: tx, y: Double(N) - ty - w, width: w, height: w))
    }
    // corners must stay exactly transparent
    return out
}

var rows: [[String: Any]] = []
for name in staff where only == nil || only!.contains(name) {
    let dir = root.appendingPathComponent(name)
    let idle = await decode(dir.appendingPathComponent("\(name)-idle-512.mov"))
    let ib = body(idle[0])
    for kind in ["thinking", "research"] {
        let src = dir.appendingPathComponent("\(name)-\(kind)-512.mov")
        let fs = await decode(src)
        let cb = body(fs[0])
        let h = hull(fs)
        let (s, tx, ty, e) = plan(cb, ib, h)
        let e0 = err(cb, ib, 1, 0, 0)
        let target = (ib.h / cb.h + ib.w / cb.w) / 2
        print(String(format: "%@\t%@\tframes=%d\ttarget=%.4f\tscale=%.4f (%.1f%% of target)\ttx=%.1f ty=%.1f\tboxErr %.1f -> %.1f px", name, kind, fs.count, target, s, s / target * 100, tx, ty, e0, e))
        rows.append(["staff": name, "clip": kind, "frames": fs.count, "targetScale": target, "scale": s, "tx": tx, "ty": ty, "boxErrBeforePx": e0, "boxErrAfterPx": e, "changed": s != 1.0 || tx != 0 || ty != 0])
        guard render, s != 1.0 || tx != 0 || ty != 0 else { continue }
        let od = outDir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: od, withIntermediateDirectories: true)
        let raw = od.appendingPathComponent("\(name)-\(kind).bgra")
        var data = Data(capacity: fs.count * N * N * 4)
        for f in fs { data.append(contentsOf: transform(f, s, tx, ty)) }
        try! data.write(to: raw)
        let mov = od.appendingPathComponent("\(name)-\(kind)-512.mov")
        // matte_loop.py's q:v 62 first; step down until the loop meets asset-bar's 450 KB (440 KB kept as headroom).
        var q = 62, bytes = 0
        repeat {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
            p.standardInput = FileHandle.nullDevice
            p.arguments = ["-nostdin", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(N)x\(N)", "-framerate", "24", "-i", raw.path,
                           "-c:v", "hevc_videotoolbox", "-alpha_quality", "0.9", "-q:v", "\(q)", "-tag:v", "hvc1", "-pix_fmt", "bgra", mov.path]
            try! p.run(); p.waitUntilExit()
            precondition(p.terminationStatus == 0, "ffmpeg failed for \(name) \(kind)")
            bytes = (try? FileManager.default.attributesOfItem(atPath: mov.path)[.size] as? Int) ?? 0
            if bytes > 440 * 1024 { q -= 2 }
        } while bytes > 440 * 1024 && q >= 30
        print("  encoded \(name)-\(kind) q:v=\(q) \(bytes / 1024) KB")
        rows[rows.count - 1]["qv"] = q
        rows[rows.count - 1]["bytes"] = bytes
        if ProcessInfo.processInfo.environment["KEEP_RAW"] == nil { try? FileManager.default.removeItem(at: raw) }
    }
}
try! FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: outDir.appendingPathComponent("plan.json"))

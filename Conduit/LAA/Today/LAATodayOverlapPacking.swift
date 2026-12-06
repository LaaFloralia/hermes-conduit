#if LAA_BUILD
import Foundation

// MARK: - Overlap Packing Engine (SPEC.md section D)

/// Minimal time-interval input for `LAATodayOverlapPacking`.
/// Kept Foundation-only so host tests compile without SwiftUI or LAAKit.
struct LAATodayOverlapItem: Equatable, Sendable {
    let id: String
    /// Minutes from local midnight (`0...1440`).
    let startMinutes: Double
    /// Minutes from local midnight (`startMinutes...1440`).
    let endMinutes: Double
    /// Secondary deterministic tiebreaker (defaults to `id`; views pass display title).
    let sortKey: String

    init(id: String, startMinutes: Double, endMinutes: Double, sortKey: String? = nil) {
        self.id = id
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.sortKey = sortKey ?? id
    }
}

/// Pure geometric rectangle in timeline canvas coordinates (`x` relative to canvas left edge).
struct LAATodayBlockRect: Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var minX: Double { x }
    var maxX: Double { x + width }
    var minY: Double { y }
    var maxY: Double { y + height }

    /// True when two rectangles overlap with positive area (touching edges do not intersect).
    func intersects(_ other: LAATodayBlockRect, epsilon: Double = 1e-6) -> Bool {
        minX + epsilon < other.maxX
            && other.minX + epsilon < maxX
            && minY + epsilon < other.maxY
            && other.minY + epsilon < maxY
    }
}

/// One piecewise-linear time-to-Y segment of the day axis.
struct LAATodayTimelineSegment: Equatable, Sendable {
    let startMinutes: Double
    let endMinutes: Double
    let yStart: Double
    let yEnd: Double
    let isWrapped: Bool
    let isStretched: Bool

    var pointsPerMinute: Double {
        let span = endMinutes - startMinutes
        guard span > 0 else { return 0 }
        return (yEnd - yStart) / span
    }
}

/// Merged vertical bracket drawn in the gutter gap next to stretched or wrapped spans.
struct LAATodayTimelineRail: Equatable, Sendable {
    let yStart: Double
    let yEnd: Double
}

/// Time span of a wrapped overlap cluster (no inner hour lines; start/end times printed at rail ends).
struct LAATodayTimelineWrappedSpan: Equatable, Sendable {
    let startMinutes: Double
    let endMinutes: Double
    let yStart: Double
    let yEnd: Double
}

/// Placed block output from `LAATodayOverlapPacking`.
struct LAATodayPackedBlock: Identifiable, Equatable, Sendable {
    let id: String
    let startMinutes: Double
    let endMinutes: Double
    /// Zero-based column within the block's cluster row (`0 ..< columnCount`).
    let column: Int
    /// Total columns shared by this row (`1 ... effectiveColumns`, always `<= maxColumns`).
    let columnCount: Int
    /// Zero-based row within the cluster (`0` for side-by-side clusters).
    let row: Int
    /// Total rows in the cluster (`1` for side-by-side clusters, `>= 2` for wrapped clusters).
    let rowCount: Int
    /// True when this block belongs to a wrapped cluster (positions are grid rows, not time-true).
    let isWrapped: Bool
    /// Top Y position on the stretched timeline (includes `topInset` and `blockVerticalInset`).
    let y: Double
    /// Block height in points (always `>= minBlockHeight`).
    let height: Double

    /// Horizontal `(x, width)` relative to the canvas left edge (no narrow fallback below packed column count).
    func horizontalFrame(canvasWidth: Double, columnGap: Double = LAATodayOverlapPacking.defaultColumnGap) -> (x: Double, width: Double) {
        let cols = max(1, columnCount)
        let width = max(0, (canvasWidth - columnGap * Double(cols - 1)) / Double(cols))
        let x = Double(column) * (width + columnGap)
        return (x, width)
    }

    /// Full block rectangle in canvas-local coordinates.
    func rect(canvasWidth: Double, columnGap: Double = LAATodayOverlapPacking.defaultColumnGap) -> LAATodayBlockRect {
        let horizontal = horizontalFrame(canvasWidth: canvasWidth, columnGap: columnGap)
        return LAATodayBlockRect(x: horizontal.x, y: y, width: horizontal.width, height: height)
    }
}

/// Piecewise-linear time axis mapping minutes from midnight (`0...1440`) to vertical Y coordinates.
struct LAATodayTimelineScale: Equatable, Sendable {
    let dayStartMinutes: Double
    let dayEndMinutes: Double
    let topInset: Double
    let bottomInset: Double
    let basePointsPerHour: Double
    let segments: [LAATodayTimelineSegment]
    let rails: [LAATodayTimelineRail]
    let wrappedSpans: [LAATodayTimelineWrappedSpan]

    var totalHeight: Double {
        (segments.last?.yEnd ?? topInset) + bottomInset
    }

    /// Maps any minute value along `[dayStartMinutes, dayEndMinutes]` monotonically to a Y coordinate.
    func y(for minutes: Double) -> Double {
        guard !segments.isEmpty else { return topInset }
        if minutes <= dayStartMinutes { return segments[0].yStart }
        if minutes >= dayEndMinutes { return segments[segments.count - 1].yEnd }
        for seg in segments {
            if minutes >= seg.startMinutes && minutes <= seg.endMinutes {
                let span = seg.endMinutes - seg.startMinutes
                guard span > 0 else { return seg.yStart }
                let fraction = (minutes - seg.startMinutes) / span
                return seg.yStart + fraction * (seg.yEnd - seg.yStart)
            }
        }
        return segments[segments.count - 1].yEnd
    }

    /// True when `minutes` lies strictly inside a wrapped cluster span.
    func isInsideWrappedSegment(_ minutes: Double) -> Bool {
        wrappedSpans.contains { span in
            minutes > span.startMinutes + 1e-6 && minutes < span.endMinutes - 1e-6
        }
    }

    /// True when `minutes` coincides with the start or end edge of a wrapped cluster.
    func isWrappedEdge(_ minutes: Double) -> Bool {
        wrappedSpans.contains { span in
            abs(minutes - span.startMinutes) < 1e-6 || abs(minutes - span.endMinutes) < 1e-6
        }
    }

    /// Sorted list of gutter tick minutes: whole hours plus wrapped-span edges, excluding ticks strictly inside wrapped spans.
    func gutterTickMinutes() -> [Double] {
        var ticks: [Double] = []
        let firstHour = Int(ceil(dayStartMinutes / 60.0)) * 60
        let lastHour = Int(floor(dayEndMinutes / 60.0)) * 60
        if firstHour <= lastHour {
            var minute = firstHour
            while minute <= lastHour {
                ticks.append(Double(minute))
                minute += 60
            }
        }
        for span in wrappedSpans {
            ticks.append(span.startMinutes)
            ticks.append(span.endMinutes)
        }
        let unique = LAATodayOverlapPacking.deduplicateSorted(ticks.sorted())
        return unique.filter { !isInsideWrappedSegment($0) }
    }
}

/// Complete packing result shared by Schedule D and Routine D.
struct LAATodayOverlapPlan: Equatable, Sendable {
    let effectiveColumns: Int
    let blocks: [LAATodayPackedBlock]
    let scale: LAATodayTimelineScale
}

/// Pure overlap packer implementing SPEC.md section D:
/// - Caps columns to `min(maxColumns, floor((canvasWidth + gap) / (minBlockWidth + gap)))`
/// - Wraps any cluster whose peak concurrency exceeds `effectiveColumns` into full-width grid rows
/// - Locally stretches time segments so every block keeps `minBlockHeight` (44pt) without overlapping or hiding items
enum LAATodayOverlapPacking {
    static let minutesPerDay: Double = 24 * 60
    static let defaultBasePointsPerHour: Double = 64
    static let defaultMinBlockHeight: Double = 44
    static let defaultMinBlockWidth: Double = 150
    static let defaultColumnGap: Double = 4
    static let defaultRowGap: Double = 4
    static let defaultBlockVerticalInset: Double = 1
    static let defaultTopInset: Double = 12
    static let defaultBottomInset: Double = 12
    static let defaultRailStretchRatio: Double = 1.25

    /// Computes how many columns fit cleanly at `minBlockWidth` without exceeding `maxColumns`.
    static func effectiveColumns(
        canvasWidth: Double?,
        maxColumns: Int,
        minBlockWidth: Double = defaultMinBlockWidth,
        columnGap: Double = defaultColumnGap
    ) -> Int {
        let cap = max(1, maxColumns)
        guard let canvasWidth, canvasWidth > 0, minBlockWidth > 0 else { return cap }
        let fitting = Int(floor((canvasWidth + columnGap) / (minBlockWidth + columnGap)))
        return max(1, min(cap, fitting))
    }

    /// Formats integer minutes from midnight as zero-padded `HH:mm` (or `24:00` at day end).
    static func formatClock(_ minutes: Double) -> String {
        let rounded = max(0, min(Int(minutesPerDay), Int(minutes.rounded())))
        if rounded == Int(minutesPerDay) { return "24:00" }
        return String(format: "%02d:%02d", rounded / 60, rounded % 60)
    }

    /// Packs `items` into non-overlapping columns/rows and builds the piecewise time scale.
    static func pack(
        items: [LAATodayOverlapItem],
        maxColumns: Int,
        canvasWidth: Double? = nil,
        minBlockHeight: Double = defaultMinBlockHeight,
        minBlockWidth: Double = defaultMinBlockWidth,
        basePointsPerHour: Double = defaultBasePointsPerHour,
        columnGap: Double = defaultColumnGap,
        rowGap: Double = defaultRowGap,
        blockVerticalInset: Double = defaultBlockVerticalInset,
        topInset: Double = defaultTopInset,
        bottomInset: Double = defaultBottomInset,
        dayStartMinutes: Double = 0,
        dayEndMinutes: Double = minutesPerDay,
        railStretchRatio: Double = defaultRailStretchRatio
    ) -> LAATodayOverlapPlan {
        let dayStart = min(dayStartMinutes, dayEndMinutes)
        let dayEnd = max(dayStartMinutes + 1, dayEndMinutes)
        let cols = effectiveColumns(
            canvasWidth: canvasWidth,
            maxColumns: maxColumns,
            minBlockWidth: minBlockWidth,
            columnGap: columnGap
        )
        let basePerMinute = max(0.01, basePointsPerHour) / 60.0
        let verticalInset = max(0, blockVerticalInset)
        let minHeight = max(1, minBlockHeight)
        let requiredSpanHeight = minHeight + 2 * verticalInset + 1e-6

        // Normalize and sort deterministically: start ascending, longer first, sortKey ascending, id ascending.
        let normalized: [LAATodayOverlapItem] = items
            .map { item in
                let rawStart = max(dayStart, min(dayEnd, item.startMinutes))
                let rawEnd = max(dayStart, min(dayEnd, item.endMinutes))
                let clampedStart: Double
                let clampedEnd: Double
                if rawEnd > rawStart + 1e-6 {
                    clampedStart = rawStart
                    clampedEnd = rawEnd
                } else if rawStart < dayEnd - 1e-6 {
                    clampedStart = rawStart
                    clampedEnd = min(dayEnd, rawStart + 1)
                } else {
                    clampedStart = max(dayStart, dayEnd - 1)
                    clampedEnd = dayEnd
                }
                return LAATodayOverlapItem(
                    id: item.id,
                    startMinutes: clampedStart,
                    endMinutes: clampedEnd,
                    sortKey: item.sortKey
                )
            }
            .sorted { lhs, rhs in
                if abs(lhs.startMinutes - rhs.startMinutes) > 1e-9 {
                    return lhs.startMinutes < rhs.startMinutes
                }
                let lhsDuration = lhs.endMinutes - lhs.startMinutes
                let rhsDuration = rhs.endMinutes - rhs.startMinutes
                if abs(lhsDuration - rhsDuration) > 1e-9 {
                    return lhsDuration > rhsDuration
                }
                if lhs.sortKey != rhs.sortKey {
                    return lhs.sortKey < rhs.sortKey
                }
                return lhs.id < rhs.id
            }

        // Partition into maximal transitive overlap clusters (strict `<` so back-to-back items stay separate).
        var clusters: [[LAATodayOverlapItem]] = []
        var currentCluster: [LAATodayOverlapItem] = []
        var currentTail: Double = dayStart
        for item in normalized {
            if !currentCluster.isEmpty && item.startMinutes < currentTail - 1e-9 {
                currentCluster.append(item)
                currentTail = max(currentTail, item.endMinutes)
            } else {
                if !currentCluster.isEmpty {
                    clusters.append(currentCluster)
                }
                currentCluster = [item]
                currentTail = item.endMinutes
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        // Identify wrapped clusters (peak concurrency > effectiveColumns) vs side-by-side clusters.
        struct WrappedClusterInfo {
            let clusterIndex: Int
            let startMinutes: Double
            let endMinutes: Double
            let items: [LAATodayOverlapItem]
        }

        var isWrappedCluster = Array(repeating: false, count: clusters.count)
        var wrappedInfos: [WrappedClusterInfo] = []
        var plainItems: [LAATodayOverlapItem] = []

        for (index, cluster) in clusters.enumerated() {
            let peak = peakConcurrency(of: cluster)
            if peak > cols {
                isWrappedCluster[index] = true
                let spanStart = cluster.map(\.startMinutes).min() ?? dayStart
                let spanEnd = cluster.map(\.endMinutes).max() ?? dayEnd
                wrappedInfos.append(WrappedClusterInfo(
                    clusterIndex: index,
                    startMinutes: spanStart,
                    endMinutes: spanEnd,
                    items: cluster
                ))
            } else {
                plainItems.append(contentsOf: cluster)
            }
        }

        // Build cut points along [dayStart, dayEnd].
        var rawCuts: [Double] = [dayStart, dayEnd]
        let firstHour = Int(ceil(dayStart / 60.0)) * 60
        let lastHour = Int(floor(dayEnd / 60.0)) * 60
        if firstHour <= lastHour {
            var hourMinute = firstHour
            while hourMinute <= lastHour {
                rawCuts.append(Double(hourMinute))
                hourMinute += 60
            }
        }
        for item in normalized {
            rawCuts.append(item.startMinutes)
            rawCuts.append(item.endMinutes)
        }
        let cuts = deduplicateSorted(rawCuts.sorted())

        // Build piecewise-linear time segments.
        var segments: [LAATodayTimelineSegment] = []
        var wrappedSpans: [LAATodayTimelineWrappedSpan] = []
        var yCursor = topInset
        var cutIndex = 0

        while cutIndex < cuts.count - 1 {
            let a = cuts[cutIndex]
            let b = cuts[cutIndex + 1]
            if let wrapped = wrappedInfos.first(where: { $0.startMinutes <= a + 1e-9 && a < $0.endMinutes - 1e-9 }) {
                let rows = Int(ceil(Double(wrapped.items.count) / Double(cols)))
                let natural = (wrapped.endMinutes - wrapped.startMinutes) * basePerMinute
                let needed = Double(rows) * minHeight + Double(max(0, rows - 1)) * rowGap + 2 * verticalInset + 1e-6
                let height = max(natural, needed)
                let seg = LAATodayTimelineSegment(
                    startMinutes: wrapped.startMinutes,
                    endMinutes: wrapped.endMinutes,
                    yStart: yCursor,
                    yEnd: yCursor + height,
                    isWrapped: true,
                    isStretched: true
                )
                segments.append(seg)
                wrappedSpans.append(LAATodayTimelineWrappedSpan(
                    startMinutes: wrapped.startMinutes,
                    endMinutes: wrapped.endMinutes,
                    yStart: yCursor,
                    yEnd: yCursor + height
                ))
                yCursor += height
                if let endCutIndex = cuts.firstIndex(where: { abs($0 - wrapped.endMinutes) < 1e-9 }) {
                    cutIndex = endCutIndex
                } else {
                    cutIndex += 1
                }
                continue
            }

            // Time-true segment: stretch only as much as needed by active short plain items.
            var rate = basePerMinute
            for item in plainItems {
                if item.startMinutes <= a + 1e-9 && b <= item.endMinutes + 1e-9 {
                    let duration = max(1e-6, item.endMinutes - item.startMinutes)
                    rate = max(rate, requiredSpanHeight / duration)
                }
            }
            let height = (b - a) * rate
            let stretched = rate >= basePerMinute * railStretchRatio - 1e-9
            segments.append(LAATodayTimelineSegment(
                startMinutes: a,
                endMinutes: b,
                yStart: yCursor,
                yEnd: yCursor + height,
                isWrapped: false,
                isStretched: stretched
            ))
            yCursor += height
            cutIndex += 1
        }

        // Merge adjacent stretched-segment rails.
        var rails: [LAATodayTimelineRail] = []
        for seg in segments where seg.isStretched {
            if let last = rails.last, abs(last.yEnd - seg.yStart) < 0.5 {
                rails[rails.count - 1] = LAATodayTimelineRail(yStart: last.yStart, yEnd: seg.yEnd)
            } else {
                rails.append(LAATodayTimelineRail(yStart: seg.yStart, yEnd: seg.yEnd))
            }
        }

        let scale = LAATodayTimelineScale(
            dayStartMinutes: dayStart,
            dayEndMinutes: dayEnd,
            topInset: topInset,
            bottomInset: bottomInset,
            basePointsPerHour: basePointsPerHour,
            segments: segments,
            rails: rails,
            wrappedSpans: wrappedSpans
        )

        // Place blocks for each cluster.
        var placed: [LAATodayPackedBlock] = []
        placed.reserveCapacity(normalized.count)

        for (index, cluster) in clusters.enumerated() {
            if isWrappedCluster[index] {
                let spanStart = cluster.map(\.startMinutes).min() ?? dayStart
                let spanEnd = cluster.map(\.endMinutes).max() ?? dayEnd
                let y0 = scale.y(for: spanStart)
                let y1 = scale.y(for: spanEnd)
                let rowCount = max(1, Int(ceil(Double(cluster.count) / Double(cols))))
                let rowHeight = (y1 - y0 - 2 * verticalInset - Double(max(0, rowCount - 1)) * rowGap) / Double(rowCount)
                for (itemIndex, item) in cluster.enumerated() {
                    let row = itemIndex / cols
                    let col = itemIndex % cols
                    let inRow = min(cols, cluster.count - row * cols)
                    let blockY = y0 + verticalInset + Double(row) * (rowHeight + rowGap)
                    placed.append(LAATodayPackedBlock(
                        id: item.id,
                        startMinutes: item.startMinutes,
                        endMinutes: item.endMinutes,
                        column: col,
                        columnCount: inRow,
                        row: row,
                        rowCount: rowCount,
                        isWrapped: true,
                        y: blockY,
                        height: rowHeight
                    ))
                }
            } else {
                var laneEnds: [Double] = []
                var assigned: [(item: LAATodayOverlapItem, lane: Int)] = []
                for item in cluster {
                    if let freeLane = laneEnds.firstIndex(where: { $0 <= item.startMinutes + 1e-9 }) {
                        laneEnds[freeLane] = item.endMinutes
                        assigned.append((item, freeLane))
                    } else {
                        let lane = laneEnds.count
                        laneEnds.append(item.endMinutes)
                        assigned.append((item, lane))
                    }
                }
                let totalColumns = max(1, laneEnds.count)
                for entry in assigned {
                    let y0 = scale.y(for: entry.item.startMinutes)
                    let y1 = scale.y(for: entry.item.endMinutes)
                    let blockY = y0 + verticalInset
                    let blockHeight = max(minHeight, y1 - y0 - 2 * verticalInset)
                    placed.append(LAATodayPackedBlock(
                        id: entry.item.id,
                        startMinutes: entry.item.startMinutes,
                        endMinutes: entry.item.endMinutes,
                        column: entry.lane,
                        columnCount: totalColumns,
                        row: 0,
                        rowCount: 1,
                        isWrapped: false,
                        y: blockY,
                        height: blockHeight
                    ))
                }
            }
        }

        return LAATodayOverlapPlan(effectiveColumns: cols, blocks: placed, scale: scale)
    }

    private static func peakConcurrency(of cluster: [LAATodayOverlapItem]) -> Int {
        guard !cluster.isEmpty else { return 0 }
        let points = deduplicateSorted(cluster.map(\.startMinutes).sorted())
        var peak = 1
        for point in points {
            let count = cluster.reduce(0) { partial, item in
                partial + ((item.startMinutes <= point + 1e-9 && point < item.endMinutes - 1e-9) ? 1 : 0)
            }
            if count > peak { peak = count }
        }
        return peak
    }

    static func deduplicateSorted(_ values: [Double], epsilon: Double = 1e-9) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(values.count)
        for value in values {
            if let last = result.last, abs(last - value) <= epsilon { continue }
            result.append(value)
        }
        return result
    }
}

// MARK: - Timeline Category Colour Math & Routine Slots (SPEC.md section C)

/// Platform-neutral sRGB colour triple (`0...1`), Foundation-only for host testing.
struct LAATimelineRGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
    }

    init?(hexString: String) {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6, let value = UInt32(stripped, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    var hexString: String {
        let r = Int((min(1, max(0, red)) * 255.0).rounded())
        let g = Int((min(1, max(0, green)) * 255.0).rounded())
        let b = Int((min(1, max(0, blue)) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Alpha-composites `self` over an opaque `background` in sRGB space (matching CSS `color-mix(in srgb, ...)`).
    func mixed(over background: LAATimelineRGB, alpha: Double) -> LAATimelineRGB {
        let a = min(1, max(0, alpha))
        let inv = 1.0 - a
        return LAATimelineRGB(
            red: red * a + background.red * inv,
            green: green * a + background.green * inv,
            blue: blue * a + background.blue * inv
        )
    }

    /// WCAG 2.1 relative luminance.
    var luminance: Double {
        let r = LAATimelineColorMath.srgbToLinear(red)
        let g = LAATimelineColorMath.srgbToLinear(green)
        let b = LAATimelineColorMath.srgbToLinear(blue)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// WCAG 2.1 contrast ratio against `other`.
    func contrast(with other: LAATimelineRGB) -> Double {
        let a = luminance
        let b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// Resolved opaque block colours computed over a theme set's `surface` role.
struct LAATimelineResolvedColors: Equatable, Sendable {
    let bar: LAATimelineRGB
    let tint: LAATimelineRGB
    let recededTint: LAATimelineRGB
    let border: LAATimelineRGB
}

/// Fixed 8-slot Routine category palette (SPEC.md section C).
/// Presets map deterministically to warm/cool alternating slots (`s1...s6`);
/// arbitrary user periods hash stably via FNV-1a-32 over trimmed NFC UTF-8 bytes.
enum LAARoutineCategorySlot: Int, CaseIterable, Equatable, Hashable, Sendable {
    case s1 = 0 // ochre,  h=88,  起床後
    case s2 = 1 // teal,   h=200, 午前
    case s3 = 2 // clay,   h=48,  昼
    case s4 = 3 // moss,   h=135, 午後
    case s5 = 4 // indigo, h=272, 夜
    case s6 = 5 // mauve,  h=325, 就寝前
    case s7 = 6 // blue,   h=238, custom
    case s8 = 7 // rose,   h=8,   custom

    var id: String {
        "s\(rawValue + 1)"
    }

    var hueDegrees: Double {
        switch self {
        case .s1: 88
        case .s2: 200
        case .s3: 48
        case .s4: 135
        case .s5: 272
        case .s6: 325
        case .s7: 238
        case .s8: 8
        }
    }

    var presetPeriod: String? {
        switch self {
        case .s1: "起床後"
        case .s2: "午前"
        case .s3: "昼"
        case .s4: "午後"
        case .s5: "夜"
        case .s6: "就寝前"
        case .s7, .s8: nil
        }
    }

    /// Computes FNV-1a 32-bit hash over UTF-8 bytes of the trimmed, NFC-normalized label.
    static func fnv1a32(_ label: String) -> UInt32 {
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        var hash: UInt32 = 0x811C9DC5
        for byte in normalized.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x01000193
        }
        return hash
    }

    /// Maps any Routine `period` string deterministically to one of the 8 fixed slots.
    static func slot(for period: String) -> LAARoutineCategorySlot {
        let normalized = period.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        switch normalized {
        case "起床後": return .s1
        case "午前": return .s2
        case "昼": return .s3
        case "午後": return .s4
        case "夜": return .s5
        case "就寝前": return .s6
        default:
            let index = Int(fnv1a32(normalized) % UInt32(allCases.count))
            return allCases[index]
        }
    }

    /// Computes the SPEC.md C bar colour for this slot in light or dark mode.
    func barRGB(isDark: Bool) -> LAATimelineRGB {
        LAATimelineColorMath.bar(hueDegrees: hueDegrees, inputChroma: 1.0, isDark: isDark)
    }

    /// Resolves bar, tint, receded tint, and border over the active theme set's `surface`.
    func resolve(surface: LAATimelineRGB, isDark: Bool) -> LAATimelineResolvedColors {
        LAATimelineColorMath.resolve(bar: barRGB(isDark: isDark), surface: surface, isDark: isDark)
    }
}

/// Pure OKLCH harmonisation matching `hq/design/specimens/hortensia-refresh/palette.py`.
/// Keeps the input hue, fixes lightness per mode, compresses chroma into the safe band,
/// and mixes opaque tints/borders over the theme set's `surface`.
enum LAATimelineColorMath {
    static let neutralChromaThreshold: Double = 0.02
    static let chromaFullReference: Double = 0.20

    static let lightLightness: Double = 0.46
    static let lightChromaMin: Double = 0.035
    static let lightChromaMax: Double = 0.105
    static let lightTintAlpha: Double = 0.10
    static let lightBorderAlpha: Double = 0.34
    static let lightRecededAlpha: Double = 0.05

    static let darkLightness: Double = 0.78
    static let darkChromaMin: Double = 0.035
    static let darkChromaMax: Double = 0.095
    static let darkTintAlpha: Double = 0.14
    static let darkBorderAlpha: Double = 0.40
    static let darkRecededAlpha: Double = 0.07

    static func srgbToLinear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    static func linearToSRGB(_ channel: Double) -> Double {
        channel <= 0.0031308 ? 12.92 * channel : 1.055 * pow(max(0, channel), 1.0 / 2.4) - 0.055
    }

    static func oklab(from rgb: LAATimelineRGB) -> (L: Double, a: Double, b: Double) {
        let r = srgbToLinear(rgb.red)
        let g = srgbToLinear(rgb.green)
        let b = srgbToLinear(rgb.blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            L: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    static func oklch(from rgb: LAATimelineRGB) -> (L: Double, C: Double, h: Double) {
        let lab = oklab(from: rgb)
        let c = hypot(lab.a, lab.b)
        var h = atan2(lab.b, lab.a) * 180.0 / Double.pi
        if h < 0 { h += 360.0 }
        return (lab.L, c, h)
    }

    static func oklchToLinear(L: Double, C: Double, hueDegrees: Double) -> (r: Double, g: Double, b: Double) {
        let radians = hueDegrees * Double.pi / 180.0
        let a = C * cos(radians)
        let b = C * sin(radians)
        let lRoot = L + 0.3963377774 * a + 0.2158037573 * b
        let mRoot = L - 0.1055613458 * a - 0.0638541728 * b
        let sRoot = L - 0.0894841775 * a - 1.2914855480 * b
        let l = lRoot * lRoot * lRoot
        let m = mRoot * mRoot * mRoot
        let s = sRoot * sRoot * sRoot
        return (
            r: 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            g: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            b: -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    static func inSRGBGamut(L: Double, C: Double, hueDegrees: Double) -> Bool {
        let lin = oklchToLinear(L: L, C: C, hueDegrees: hueDegrees)
        let lo = -1e-4
        let hi = 1.0 + 1e-4
        return lin.r >= lo && lin.r <= hi
            && lin.g >= lo && lin.g <= hi
            && lin.b >= lo && lin.b <= hi
    }

    /// Computes the harmonised bar sRGB colour for a hue and input chroma in light or dark mode.
    static func bar(hueDegrees: Double, inputChroma: Double, isDark: Bool) -> LAATimelineRGB {
        let targetL = isDark ? darkLightness : lightLightness
        let cMin = isDark ? darkChromaMin : lightChromaMin
        let cMax = isDark ? darkChromaMax : lightChromaMax
        var chroma = cMin + (cMax - cMin) * min(1.0, max(0.0, inputChroma) / chromaFullReference)
        while chroma > 0 && !inSRGBGamut(L: targetL, C: chroma, hueDegrees: hueDegrees) {
            chroma -= 0.001
        }
        let lin = oklchToLinear(L: targetL, C: max(0, chroma), hueDegrees: hueDegrees)
        return LAATimelineRGB(
            red: linearToSRGB(lin.r),
            green: linearToSRGB(lin.g),
            blue: linearToSRGB(lin.b)
        )
    }

    /// Harmonises a calendar hex colour into a bar sRGB colour, or returns `nil` when neutral (use `textMuted`).
    static func harmonise(hexString: String?, isDark: Bool) -> LAATimelineRGB? {
        guard let hexString, let rgb = LAATimelineRGB(hexString: hexString) else { return nil }
        let lch = oklch(from: rgb)
        guard lch.C >= neutralChromaThreshold else { return nil }
        return bar(hueDegrees: lch.h, inputChroma: lch.C, isDark: isDark)
    }

    /// Mixes opaque block tint, receded tint, and border over `surface` from a bar colour.
    static func resolve(bar: LAATimelineRGB, surface: LAATimelineRGB, isDark: Bool) -> LAATimelineResolvedColors {
        let tintAlpha = isDark ? darkTintAlpha : lightTintAlpha
        let recededAlpha = isDark ? darkRecededAlpha : lightRecededAlpha
        let borderAlpha = isDark ? darkBorderAlpha : lightBorderAlpha
        return LAATimelineResolvedColors(
            bar: bar,
            tint: bar.mixed(over: surface, alpha: tintAlpha),
            recededTint: bar.mixed(over: surface, alpha: recededAlpha),
            border: bar.mixed(over: surface, alpha: borderAlpha)
        )
    }
}
#endif

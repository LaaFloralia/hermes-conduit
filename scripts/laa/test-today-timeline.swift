#if LAA_BUILD
import Foundation

@main struct TodayTimelineTests {
    static func main() {
        testFiveAtSameStart()
        testTwelveMixedOverlapping()
        testThirtyMinuteBackToBack()
        testItemEndingAtMidnight()
        testRoutineCategoryMapping()
        testPaletteHarmonisationAndContrast()
        print("today timeline tests: all passed")
    }

    private static func verifyPlanInvariants(
        _ plan: LAATodayOverlapPlan,
        expectedCount: Int,
        maxColumns: Int,
        canvasWidth: Double,
        minWidth: Double = 150,
        minHeight: Double = 44,
        label: String
    ) {
        precondition(plan.blocks.count == expectedCount, "\(label): expected \(expectedCount) blocks, got \(plan.blocks.count)")
        precondition(plan.effectiveColumns <= maxColumns, "\(label): effectiveColumns exceeds maxColumns")

        let rects = plan.blocks.map { $0.rect(canvasWidth: canvasWidth) }
        for (index, block) in plan.blocks.enumerated() {
            let rect = rects[index]
            precondition(block.columnCount >= 1 && block.columnCount <= maxColumns, "\(label): invalid columnCount \(block.columnCount)")
            precondition(block.column >= 0 && block.column < block.columnCount, "\(label): invalid column \(block.column)")
            precondition(block.row >= 0 && block.row < block.rowCount, "\(label): invalid row \(block.row)")
            precondition(rect.width >= minWidth - 1e-6, "\(label): block \(block.id) width \(rect.width) < \(minWidth)")
            precondition(rect.height >= minHeight - 1e-6, "\(label): block \(block.id) height \(rect.height) < \(minHeight)")
            precondition(rect.minX >= -1e-6 && rect.maxX <= canvasWidth + 1e-6, "\(label): block \(block.id) out of horizontal bounds")
            precondition(rect.minY >= 0 && rect.maxY <= plan.scale.totalHeight + 1e-6, "\(label): block \(block.id) out of vertical bounds")
        }

        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                precondition(!rects[i].intersects(rects[j]),
                             "\(label): blocks \(plan.blocks[i].id) and \(plan.blocks[j].id) intersect: \(rects[i]) vs \(rects[j])")
            }
        }

        // Hour y values must be strictly monotonic from 00:00 through 24:00.
        var previousY = -Double.infinity
        for hour in 0...24 {
            let y = plan.scale.y(for: Double(hour * 60))
            precondition(y.isFinite && y > previousY, "\(label): non-monotonic hour \(hour): \(y) <= \(previousY)")
            previousY = y
        }
    }

    private static func testFiveAtSameStart() {
        let items: [LAATodayOverlapItem] = [
            LAATodayOverlapItem(id: "e5", startMinutes: 600, endMinutes: 660, sortKey: "週次レビュー"),
            LAATodayOverlapItem(id: "e2", startMinutes: 600, endMinutes: 645, sortKey: "歯科の予約"),
            LAATodayOverlapItem(id: "e1", startMinutes: 600, endMinutes: 660, sortKey: "学校の面談"),
            LAATodayOverlapItem(id: "e4", startMinutes: 600, endMinutes: 650, sortKey: "英語レッスン"),
            LAATodayOverlapItem(id: "e3", startMinutes: 600, endMinutes: 660, sortKey: "資料の読み込み"),
        ]

        // Prompt canvas width: 440 - 52 - 8 - 16 = 364, plus SPEC.md 440pt (344) and 390pt (310).
        for width in [440.0 - 52.0 - 8.0 - 16.0, 344.0, 310.0] {
            let plan = LAATodayOverlapPacking.pack(items: items, maxColumns: 2, canvasWidth: width)
            verifyPlanInvariants(plan, expectedCount: 5, maxColumns: 2, canvasWidth: width, label: "5@same-start iphone w=\(width)")
            precondition(plan.effectiveColumns == 2, "5@same-start: expected 2 columns on iPhone width \(width)")
            precondition(plan.blocks.allSatisfy(\.isWrapped), "5@same-start: all 5 blocks must wrap")
            precondition(plan.blocks.map(\.row) == [0, 0, 1, 1, 2], "5@same-start: expected rows [0,0,1,1,2]")
            precondition(plan.blocks.map(\.columnCount) == [2, 2, 2, 2, 1], "5@same-start: last row shares full width")
            precondition(plan.scale.wrappedSpans.count == 1, "5@same-start: one wrapped span")
            precondition(!plan.scale.rails.isEmpty, "5@same-start: stretched rail present")
            precondition(plan.scale.isInsideWrappedSegment(630), "5@same-start: 10:30 inside wrapped span")
            precondition(!plan.scale.isInsideWrappedSegment(600) && !plan.scale.isInsideWrappedSegment(660),
                         "5@same-start: edges are not strictly inside wrapped span")
        }

        // Mac 3-column cap.
        let macPlan = LAATodayOverlapPacking.pack(items: items, maxColumns: 3, canvasWidth: 544)
        verifyPlanInvariants(macPlan, expectedCount: 5, maxColumns: 3, canvasWidth: 544, label: "5@same-start mac")
        precondition(macPlan.effectiveColumns == 3, "5@same-start mac: expected 3 columns")
        precondition(macPlan.blocks.map(\.row) == [0, 0, 0, 1, 1], "5@same-start mac: expected 2 rows (3 + 2)")
        precondition(macPlan.blocks.map(\.columnCount) == [3, 3, 3, 2, 2], "5@same-start mac: last row shares full width")

        // Deterministic ordering independent of input order.
        let reversed = LAATodayOverlapPacking.pack(items: items.reversed(), maxColumns: 2, canvasWidth: 364)
        let forward = LAATodayOverlapPacking.pack(items: items, maxColumns: 2, canvasWidth: 364)
        precondition(reversed == forward, "5@same-start: packing must be deterministic")
        precondition(forward.blocks.map(\.id) == ["e1", "e3", "e5", "e4", "e2"],
                     "5@same-start: expected start, longer-first, sortKey/id order, got \(forward.blocks.map(\.id))")

        print("overlap 5@same-start: ok")
    }

    private static func testTwelveMixedOverlapping() {
        let items: [LAATodayOverlapItem] = [
            // Standalone early item (45m)
            LAATodayOverlapItem(id: "m01", startMinutes: 450, endMinutes: 495),
            // Short standalone item (15m -> local stretch)
            LAATodayOverlapItem(id: "m02", startMinutes: 525, endMinutes: 540),
            // 5-at-once cluster at 10:00 (wraps on iPhone 2-col and Mac 3-col)
            LAATodayOverlapItem(id: "m03", startMinutes: 600, endMinutes: 660),
            LAATodayOverlapItem(id: "m04", startMinutes: 600, endMinutes: 660),
            LAATodayOverlapItem(id: "m05", startMinutes: 600, endMinutes: 650),
            LAATodayOverlapItem(id: "m06", startMinutes: 600, endMinutes: 645),
            LAATodayOverlapItem(id: "m07", startMinutes: 600, endMinutes: 620),
            // 3-item overlapping chain at 12:00-13:45 (wraps on iPhone 2-col, side-by-side on Mac 3-col)
            LAATodayOverlapItem(id: "m08", startMinutes: 720, endMinutes: 780),
            LAATodayOverlapItem(id: "m09", startMinutes: 750, endMinutes: 810),
            LAATodayOverlapItem(id: "m10", startMinutes: 765, endMinutes: 825),
            // 2-item side-by-side pair at 15:00-16:00 (2 cols on both iPhone & Mac)
            LAATodayOverlapItem(id: "m11", startMinutes: 900, endMinutes: 960),
            LAATodayOverlapItem(id: "m12", startMinutes: 915, endMinutes: 945),
        ]

        let iphoneWidth = 440.0 - 52.0 - 8.0 - 16.0
        let iphonePlan = LAATodayOverlapPacking.pack(items: items, maxColumns: 2, canvasWidth: iphoneWidth)
        verifyPlanInvariants(iphonePlan, expectedCount: 12, maxColumns: 2, canvasWidth: iphoneWidth, label: "12 mixed iphone")

        let macPlan = LAATodayOverlapPacking.pack(items: items, maxColumns: 3, canvasWidth: 544)
        verifyPlanInvariants(macPlan, expectedCount: 12, maxColumns: 3, canvasWidth: 544, label: "12 mixed mac")
        // On Mac 3-col, the 3-item chain fits side-by-side without wrapping.
        let chainMac = macPlan.blocks.filter { ["m08", "m09", "m10"].contains($0.id) }
        precondition(chainMac.allSatisfy { !$0.isWrapped && $0.columnCount == 3 }, "12 mixed mac: 3-item chain fits in 3 side-by-side columns")
        // On iPhone 2-col, the 3-item chain has peak concurrency 3 (at 12:45) > 2 so it wraps.
        let chainIphone = iphonePlan.blocks.filter { ["m08", "m09", "m10"].contains($0.id) }
        precondition(chainIphone.allSatisfy(\.isWrapped), "12 mixed iphone: 3-item chain wraps under 2-col cap")
        // The 2-item pair stays side-by-side on iPhone.
        let pairIphone = iphonePlan.blocks.filter { ["m11", "m12"].contains($0.id) }
        precondition(pairIphone.allSatisfy { !$0.isWrapped && $0.columnCount == 2 }, "12 mixed iphone: 2-item pair stays side-by-side")

        // Verify fine-grained 1-minute monotonicity across the entire 24-hour axis.
        var lastY = -Double.infinity
        for minute in 0...1440 {
            let y = iphonePlan.scale.y(for: Double(minute))
            precondition(y.isFinite && y > lastY, "12 mixed: non-monotonic at minute \(minute)")
            lastY = y
        }

        print("overlap 12 mixed: ok")
    }

    private static func testThirtyMinuteBackToBack() {
        let items = [
            LAATodayOverlapItem(id: "b1", startMinutes: 540, endMinutes: 570), // 09:00-09:30
            LAATodayOverlapItem(id: "b2", startMinutes: 570, endMinutes: 600), // 09:30-10:00
            LAATodayOverlapItem(id: "b3", startMinutes: 600, endMinutes: 630), // 10:00-10:30
        ]
        let width = 440.0 - 52.0 - 8.0 - 16.0

        // When base scale already accommodates 30 min >= minBlockHeight + 2 (e.g. 96 pt/hr -> 48pt), zero stretch occurs.
        let unstretched = LAATodayOverlapPacking.pack(
            items: items,
            maxColumns: 2,
            canvasWidth: width,
            minBlockHeight: 44,
            basePointsPerHour: 96
        )
        verifyPlanInvariants(unstretched, expectedCount: 3, maxColumns: 2, canvasWidth: width, label: "30m back-to-back unstretched")
        precondition(unstretched.blocks.allSatisfy { $0.column == 0 && $0.columnCount == 1 && $0.row == 0 && !$0.isWrapped },
                     "30m back-to-back must never merge or wrap")
        precondition(unstretched.scale.rails.isEmpty, "30m back-to-back at 96pt/hr must have no stretched rails")
        precondition(abs((unstretched.scale.y(for: 600) - unstretched.scale.y(for: 540)) - 96.0) < 1e-4,
                     "30m back-to-back at 96pt/hr must preserve exact base scale")

        // At SPEC base 64 pt/hr (30m natural = 32pt < 44pt), back-to-back items stay separate (no wrap/overlap)
        // and stretch locally to >= 44pt while empty hours stay strictly unstretched at 64pt/hr.
        let specScaled = LAATodayOverlapPacking.pack(
            items: items,
            maxColumns: 2,
            canvasWidth: width,
            minBlockHeight: 44,
            basePointsPerHour: 64
        )
        verifyPlanInvariants(specScaled, expectedCount: 3, maxColumns: 2, canvasWidth: width, label: "30m back-to-back spec 64pt/hr")
        precondition(specScaled.blocks.allSatisfy { $0.column == 0 && $0.columnCount == 1 && $0.row == 0 && !$0.isWrapped },
                     "30m back-to-back at 64pt/hr must stay separate single-column blocks")
        precondition(abs((specScaled.scale.y(for: 540) - specScaled.scale.y(for: 480)) - 64.0) < 1e-4,
                     "unscheduled 08:00-09:00 must stay unstretched at 64pt/hr")

        // Back-to-back 45-minute items at SPEC base 64 pt/hr (natural 48pt >= 46pt) have zero stretch.
        let backToBack45 = LAATodayOverlapPacking.pack(
            items: [
                LAATodayOverlapItem(id: "q1", startMinutes: 540, endMinutes: 585),
                LAATodayOverlapItem(id: "q2", startMinutes: 585, endMinutes: 630),
            ],
            maxColumns: 2,
            canvasWidth: width,
            minBlockHeight: 44,
            basePointsPerHour: 64
        )
        verifyPlanInvariants(backToBack45, expectedCount: 2, maxColumns: 2, canvasWidth: width, label: "45m back-to-back spec 64pt/hr")
        precondition(backToBack45.scale.rails.isEmpty, "45m back-to-back at 64pt/hr must have no stretch")
        precondition(abs((backToBack45.scale.y(for: 630) - backToBack45.scale.y(for: 540)) - 96.0) < 1e-4,
                     "45m back-to-back at 64pt/hr must match natural 90-minute height (96pt)")
    }

    private static func testItemEndingAtMidnight() {
        let width = 440.0 - 52.0 - 8.0 - 16.0
        let items = [
            LAATodayOverlapItem(id: "late-1", startMinutes: 1410, endMinutes: 1440), // 23:30-24:00
            LAATodayOverlapItem(id: "late-2", startMinutes: 1430, endMinutes: 1440), // 23:50-24:00
        ]
        let plan = LAATodayOverlapPacking.pack(items: items, maxColumns: 2, canvasWidth: width)
        verifyPlanInvariants(plan, expectedCount: 2, maxColumns: 2, canvasWidth: width, label: "ending at 24:00")
        precondition(plan.scale.y(for: 1440) > plan.scale.y(for: 1380), "24:00 must sit strictly below 23:00")
        precondition(LAATodayOverlapPacking.formatClock(1440) == "24:00", "clock format at 1440 must be 24:00")

        // Single short item ending at 24:00 must remain >= 44pt high and inside totalHeight.
        let singleLate = LAATodayOverlapPacking.pack(
            items: [LAATodayOverlapItem(id: "late-short", startMinutes: 1430, endMinutes: 1440)],
            maxColumns: 2,
            canvasWidth: width
        )
        verifyPlanInvariants(singleLate, expectedCount: 1, maxColumns: 2, canvasWidth: width, label: "short ending at 24:00")
    }

    private static func testRoutineCategoryMapping() {
        let presets: [(String, LAARoutineCategorySlot)] = [
            ("起床後", .s1),
            ("午前", .s2),
            ("昼", .s3),
            ("午後", .s4),
            ("夜", .s5),
            ("就寝前", .s6),
        ]
        var presetSlots = Set<LAARoutineCategorySlot>()
        for (period, expected) in presets {
            let actual = LAARoutineCategorySlot.slot(for: period)
            precondition(actual == expected, "preset \(period) mapped to \(actual), expected \(expected)")
            precondition(LAARoutineCategorySlot.slot(for: "  \(period)\n") == expected, "trimmed preset \(period) mismatch")
            presetSlots.insert(actual)
        }
        precondition(presetSlots.count >= 4, "presets must map to at least 4 distinct slots, got \(presetSlots.count)")

        // SPEC.md section C exact FNV-1a-32 test vectors.
        let vectors: [(String, UInt32, LAARoutineCategorySlot)] = [
            ("健康", 217_410_606, .s7),
            ("通院", 4_229_307_086, .s7),
            ("家事", 905_622_959, .s8),
            ("学習", 3_184_667_553, .s2),
            ("趣味", 607_747_179, .s4),
        ]
        for (label, expectedHash, expectedSlot) in vectors {
            let hash = LAARoutineCategorySlot.fnv1a32(label)
            precondition(hash == expectedHash, "FNV-1a(\(label)) = \(hash), expected \(expectedHash)")
            let slot = LAARoutineCategorySlot.slot(for: label)
            precondition(slot == expectedSlot, "slot(\(label)) = \(slot), expected \(expectedSlot)")
            // Stability across repeated calls.
            for _ in 0..<10 {
                precondition(LAARoutineCategorySlot.slot(for: label) == expectedSlot, "unstable slot for \(label)")
            }
        }
        // NFC normalization stability (decomposed vs precomposed kana with dakuten).
        let precomposed = "がくしゅう"
        let decomposed = precomposed.decomposedStringWithCanonicalMapping
        precondition(LAARoutineCategorySlot.slot(for: precomposed) == LAARoutineCategorySlot.slot(for: decomposed),
                     "NFC normalization must keep decomposed and precomposed labels identical")
    }

    private static func testPaletteHarmonisationAndContrast() {
        // Exact SPEC.md section C slot bar hex values.
        let expectedSlots: [(LAARoutineCategorySlot, String, String)] = [
            (.s1, "#6E5400", "#D1B46E"),
            (.s2, "#016569", "#64CACF"),
            (.s3, "#86431C", "#EAA582"),
            (.s4, "#3D6523", "#9DC588"),
            (.s5, "#445392", "#A2B4F5"),
            (.s6, "#754178", "#D7A3D9"),
            (.s7, "#005F8A", "#7BC0ED"),
            (.s8, "#873C4D", "#EC9EAC"),
        ]
        for (slot, lightHex, darkHex) in expectedSlots {
            precondition(slot.barRGB(isDark: false).hexString == lightHex,
                         "slot \(slot.id) light = \(slot.barRGB(isDark: false).hexString), expected \(lightHex)")
            precondition(slot.barRGB(isDark: true).hexString == darkHex,
                         "slot \(slot.id) dark = \(slot.barRGB(isDark: true).hexString), expected \(darkHex)")
        }

        // Exact SPEC.md section C Schedule calendar harmonisation examples.
        let scheduleExamples: [(String, String?, String?)] = [
            ("#039BE5", "#205E84", "#88BFE6"),
            ("#33B679", "#256646", "#8CC7A5"),
            ("#E67C73", "#7F4540", "#E4A59E"),
            ("#D50000", "#893E34", "#EEA094"),
            ("#616161", nil, nil),
        ]
        for (input, lightHex, darkHex) in scheduleExamples {
            precondition(LAATimelineColorMath.harmonise(hexString: input, isDark: false)?.hexString == lightHex,
                         "harmonise(\(input), light) mismatch")
            precondition(LAATimelineColorMath.harmonise(hexString: input, isDark: true)?.hexString == darkHex,
                         "harmonise(\(input), dark) mismatch")
        }

        // Verify WCAG contrast floors on LAA light and dark surfaces.
        let laaLightSurface = LAATimelineRGB(hexString: "#FFFDF8")!
        let laaLightText = LAATimelineRGB(hexString: "#213536")!
        let laaLightMuted = LAATimelineRGB(hexString: "#596968")!
        let laaDarkSurface = LAATimelineRGB(hexString: "#172627")!
        let laaDarkText = LAATimelineRGB(hexString: "#ECE7DC")!
        let laaDarkMuted = LAATimelineRGB(hexString: "#A8B7B4")!

        for slot in LAARoutineCategorySlot.allCases {
            let light = slot.resolve(surface: laaLightSurface, isDark: false)
            precondition(laaLightText.contrast(with: light.tint) >= 7.0, "\(slot.id) light text contrast")
            precondition(laaLightMuted.contrast(with: light.tint) >= 4.5, "\(slot.id) light muted contrast")
            precondition(light.bar.contrast(with: light.tint) >= 3.0, "\(slot.id) light bar contrast")

            let dark = slot.resolve(surface: laaDarkSurface, isDark: true)
            precondition(laaDarkText.contrast(with: dark.tint) >= 7.0, "\(slot.id) dark text contrast")
            precondition(laaDarkMuted.contrast(with: dark.tint) >= 4.5, "\(slot.id) dark muted contrast")
            precondition(dark.bar.contrast(with: dark.tint) >= 3.0, "\(slot.id) dark bar contrast")
        }
    }
}
#endif

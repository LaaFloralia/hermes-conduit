#if LAA_BUILD
import LAAKit
import SwiftUI

/// All labels and day boundaries belong to Fukuoka, even when the device is abroad.
struct LAAWeatherForecast: View {
    typealias Weather = LAAFukuokaWeather
    let reading: Weather.Reading
    let now: Date
    @Environment(\.laaPalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var temperatureSize = 56.0
    @ScaledMetric(relativeTo: .body) private var hourWidth = 54.0
    @ScaledMetric(relativeTo: .body) private var symbolSize = 20.0

    private var calendar: Calendar { Weather.fukuokaCalendar }

    var body: some View {
        let hours = reading.hours(on: now)
        let days = reading.week(from: now)
        VStack(alignment: .leading, spacing: LAASpace.s24) {
            current(today: days.first { calendar.isDate($0.date, inSameDayAs: now) })
            if !hours.isEmpty {
                hourly(hours)
            }
            if !days.isEmpty {
                week(days)
            }
            if hours.isEmpty || days.count < 7 {
                Text(verbatim: "下に引いて予報を更新")
                    .font(.footnote).foregroundStyle(palette.textMuted)
            }
        }
        .foregroundStyle(palette.text)
        .environment(\.timeZone, Weather.fukuokaTimeZone)
    }

    private func degrees(_ value: Double) -> String { "\(Int(value.rounded()))°" }
    private func chance(_ value: Double) -> String { "\(Int((min(1, max(0, value)) * 100).rounded()))%" }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(palette.accent)
            .accessibilityHidden(true)
    }

    private func current(today: Weather.Day?) -> some View {
        let fresh = reading.isFresh(now: now, maxAge: LAAFukuokaWeatherRefreshCoordinator.maxAge)
            && calendar.isDate(reading.fetchedAt, inSameDayAs: now)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: LAASpace.s16))
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            layout {
                HStack(spacing: LAASpace.s12) {
                    symbol(reading.symbolName).font(.system(size: temperatureSize * 0.8, weight: .light))
                    Text(verbatim: reading.temperatureCelsius.map(degrees) ?? "—")
                        .font(.system(size: temperatureSize, weight: .light))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                }
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: reading.conditionLabel).font(.headline)
                    if let feels = reading.apparentTemperatureCelsius {
                        Text(verbatim: "体感 \(degrees(feels))").foregroundStyle(palette.textMuted)
                    }
                    if let today {
                        Text(verbatim: "最高 \(degrees(today.highCelsius))   最低 \(degrees(today.lowCelsius))")
                    }
                }
                .font(.subheadline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: LAASpace.s4) {
                if !fresh { Text(verbatim: "前回の取得") }
                Text(reading.fetchedAt, format: .dateTime.month().day().hour().minute())
                if fresh { Text(verbatim: "更新") }
            }
            .font(.caption).foregroundStyle(palette.textMuted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.weather.detail")
    }

    private func heading(_ title: String) -> some View {
        Text(verbatim: title).font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func hourly(_ hours: [Weather.Hour]) -> some View {
        let present = calendar.component(.hour, from: now)
        let start = hours.first { calendar.component(.hour, from: $0.date) >= present } ?? hours.last
        return VStack(alignment: .leading, spacing: LAASpace.s12) {
            HStack {
                heading("今日の時間別予報")
                Spacer()
                if hours.count > 5 {
                    Image(systemName: "arrow.left.and.right")
                        .font(.caption).foregroundStyle(palette.textMuted)
                        .accessibilityHidden(true)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: LAASpace.s4) {
                        ForEach(hours, id: \.date) { hour in
                            let number = calendar.component(.hour, from: hour.date)
                            let label = "\(number)時"
                            VStack(spacing: LAASpace.s8) {
                                Text(verbatim: label).font(.caption.weight(.medium))
                                    .foregroundStyle(number == present ? palette.accent : palette.textMuted)
                                symbol(hour.symbolName).font(.system(size: symbolSize)).frame(height: symbolSize * 1.25)
                                Text(verbatim: degrees(hour.temperatureCelsius)).font(.body.weight(.medium))
                                Text(verbatim: chance(hour.precipitationChance)).font(.caption).foregroundStyle(palette.accent)
                            }
                            .monospacedDigit()
                            .containerRelativeFrame(.horizontal) { length, _ in
                                let gap = CGFloat(LAASpace.s4)
                                let count = max(1, ((length + gap) / (hourWidth + gap)).rounded(.down))
                                return (length + gap) / count - gap
                            }
                            .padding(.vertical, LAASpace.s8)
                            .background(number == present ? palette.wash : .clear, in: RoundedRectangle(cornerRadius: LAARadius.small))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "\(number == present ? "現在、" : "")\(label)、\(hour.conditionLabel)、\(degrees(hour.temperatureCelsius))、降水確率 \(chance(hour.precipitationChance))"))
                            .id(hour.date)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .accessibilityIdentifier("laa.weather.hourly")
                .onChange(of: start?.date, initial: true) { _, date in
                    if let date { proxy.scrollTo(date, anchor: .leading) }
                }
            }
        }
    }

    private func week(_ days: [Weather.Day]) -> some View {
        let low = days.map(\.lowCelsius).min() ?? 0
        let high = days.map(\.highCelsius).max() ?? low
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack {
                heading("週間予報")
                Spacer()
                Text(verbatim: "降水確率・最低 / 最高").font(.caption).foregroundStyle(palette.textMuted)
            }
            ForEach(days, id: \.date) { day in
                Divider().overlay(palette.rule)
                let weekday = ["日", "月", "火", "水", "木", "金", "土"][calendar.component(.weekday, from: day.date) - 1]
                let label = calendar.isDate(day.date, inSameDayAs: now) ? "今日" : "\(weekday)曜"
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: LAASpace.s12))
                layout {
                    HStack(spacing: LAASpace.s12) {
                        Text(verbatim: label).font(.subheadline.weight(.medium))
                        symbol(day.symbolName).font(.system(size: symbolSize)).frame(width: symbolSize * 1.6)
                        Text(verbatim: chance(day.precipitationChance)).font(.caption)
                            .foregroundStyle(palette.accent).frame(minWidth: hourWidth * 0.75, alignment: .trailing)
                    }
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: degrees(day.lowCelsius)).foregroundStyle(palette.textMuted)
                            .frame(minWidth: hourWidth * 0.7, alignment: .trailing)
                        temperatureBar(day, low: low, high: high)
                        Text(verbatim: degrees(day.highCelsius)).frame(minWidth: hourWidth * 0.7, alignment: .trailing)
                    }
                    .font(.subheadline)
                }
                .monospacedDigit()
                .frame(minHeight: symbolSize * 1.25)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(label)、\(day.conditionLabel)、降水確率 \(chance(day.precipitationChance))、最低 \(degrees(day.lowCelsius))、最高 \(degrees(day.highCelsius))"))
                .accessibilityIdentifier("laa.weather.day.\(calendar.component(.day, from: day.date))")
            }
        }
    }

    /// Shared domain across the week. A day with no spread is still a visible point.
    private func temperatureBar(_ day: Weather.Day, low: Double, high: Double) -> some View {
        GeometryReader { proxy in
            let track = proxy.size.width
            let span = high - low
            let from = span > 0 ? (day.lowCelsius - low) / span : 0.5
            let to = span > 0 ? (day.highCelsius - low) / span : 0.5
            let width = min(track, max(proxy.size.height, track * (to - from)))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: LAASpace.s4).fill(palette.rule)
                RoundedRectangle(cornerRadius: LAASpace.s4).fill(palette.accent)
                    .frame(width: width)
                    .offset(x: min(track - width, max(0, track * (from + to) / 2 - width / 2)))
            }
        }
        .frame(height: LAASpace.s4)
    }
}
#endif

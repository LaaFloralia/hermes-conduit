#if LAA_BUILD
import XCTest
import WeatherKit
@testable import Conduit

final class LAAFukuokaWeatherTests: XCTestCase {
    func testStoreRoundTripFreshnessAndAttributionCache() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-fukuoka-weather-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LAAFukuokaWeatherStore(directory: directory)
        XCTAssertNil(store.read())

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = LAAFukuokaWeather.reading(
            condition: .partlyCloudy,
            symbolName: "cloud.sun.fill",
            temperatureCelsius: 18.5,
            isDaylight: true,
            fetchedAt: now
        )
        XCTAssertEqual(reading.conditionLabel, "一部晴れ")
        XCTAssertEqual(reading.symbolName, "cloud.sun.fill")
        XCTAssertEqual(reading.accessibilityLabel, "福岡市の天気、一部晴れ")
        XCTAssertTrue(store.write(reading))
        XCTAssertEqual(store.read(), reading)
        XCTAssertTrue(reading.isFresh(now: now.addingTimeInterval(1799), maxAge: 1800))
        XCTAssertFalse(reading.isFresh(now: now.addingTimeInterval(1800), maxAge: 1800))

        let attr = LAAFukuokaWeather.Attribution(
            serviceName: "Apple Weather",
            legalPageURL: LAAFukuokaWeather.attributionFallbackURL,
            legalAttributionText: "Weather data provided by Apple Weather."
        )
        XCTAssertTrue(store.writeAttribution(attr))
        XCTAssertEqual(store.readAttribution(), attr)
        XCTAssertEqual(store.attributionLegalURL(), attr.legalPageURL)
        let mark = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertTrue(store.writeAttributionMark(mark, dark: true))
        XCTAssertEqual(store.readAttributionMark(dark: true), mark)
        XCTAssertNil(store.readAttributionMark(dark: false))
    }

    func testConditionLabelsCoverEveryWeatherKitCase() {
        for condition in WeatherCondition.allCases {
            XCTAssertFalse(LAAFukuokaWeather.label(for: condition).isEmpty, "missing label for \(condition)")
        }
        XCTAssertEqual(LAAFukuokaWeather.label(for: .clear), "快晴")
        XCTAssertEqual(LAAFukuokaWeather.label(for: .rain), "雨")
        XCTAssertEqual(LAAFukuokaWeather.label(for: .snow), "雪")
        XCTAssertEqual(LAAFukuokaWeather.label(for: .thunderstorms), "雷雨")
        XCTAssertEqual(LAAFukuokaWeather.cityName, "福岡市")
        XCTAssertEqual(LAAFukuokaWeather.latitude, 33.5902, accuracy: 0.0001)
        XCTAssertEqual(LAAFukuokaWeather.longitude, 130.4017, accuracy: 0.0001)
    }

    func testExtendedReadingRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-fukuoka-weather-extended-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LAAFukuokaWeatherStore(directory: directory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = LAAFukuokaWeather.reading(
            condition: .rain,
            symbolName: "cloud.rain.fill",
            temperatureCelsius: 14,
            isDaylight: false,
            fetchedAt: now,
            apparentTemperatureCelsius: 12.5,
            hourly: [
                LAAFukuokaWeather.Hour(
                    date: fukuokaDate(2026, 12, 26, 12),
                    symbolName: "cloud.rain.fill",
                    conditionLabel: "雨",
                    temperatureCelsius: 14,
                    precipitationChance: 0.8
                )
            ],
            daily: [
                LAAFukuokaWeather.Day(
                    date: fukuokaDate(2026, 12, 26, 0),
                    symbolName: "cloud.rain.fill",
                    conditionLabel: "雨",
                    lowCelsius: 10,
                    highCelsius: 16,
                    precipitationChance: 0.7
                )
            ]
        )
        XCTAssertTrue(reading.hasForecastData)
        XCTAssertTrue(store.write(reading))
        XCTAssertEqual(store.read(), reading)
    }

    func testHoursOnFukuokaCalendarDayBoundariesSortingAndDeduping() {
        let now = fukuokaDate(2026, 12, 26, 12)
        let start = fukuokaDate(2026, 12, 26, 0)
        let nextStart = fukuokaDate(2026, 12, 27, 0)
        let yesterdayLast = fukuokaDate(2026, 12, 25, 23, 59, 59)
        let todayLate = fukuokaDate(2026, 12, 26, 23)
        let tomorrowEarly = fukuokaDate(2026, 12, 27, 6)

        func hour(_ date: Date, _ temperature: Double) -> LAAFukuokaWeather.Hour {
            LAAFukuokaWeather.Hour(
                date: date,
                symbolName: "cloud.fill",
                conditionLabel: "くもり",
                temperatureCelsius: temperature,
                precipitationChance: 0.2
            )
        }

        let reading = LAAFukuokaWeather.Reading(
            conditionRaw: "Cloudy",
            symbolName: "cloud.fill",
            conditionLabel: "くもり",
            temperatureCelsius: 10,
            isDaylight: true,
            fetchedAt: now,
            apparentTemperatureCelsius: 9,
            hourly: [
                hour(tomorrowEarly, 7),
                hour(todayLate, 8),
                hour(start, 5),
                hour(yesterdayLast, 4),
                hour(nextStart, 6),
                hour(now, 9),
                hour(now, 9.5)
            ],
            daily: nil
        )

        let today = reading.hours(on: now)
        XCTAssertEqual(today.map(\.date), [start, now, todayLate])
        XCTAssertEqual(today.map(\.temperatureCelsius), [5, 9, 8])
        XCTAssertEqual(reading.hours(on: start).map(\.date), [start, now, todayLate])
        XCTAssertEqual(reading.hours(on: fukuokaDate(2026, 12, 26, 0, 30)).map(\.date), [start, now, todayLate])
        XCTAssertEqual(reading.hours(on: nextStart.addingTimeInterval(-1)).map(\.date), [start, now, todayLate])
        XCTAssertEqual(reading.hours(on: yesterdayLast).map(\.date), [yesterdayLast])
        XCTAssertEqual(reading.hours(on: nextStart).map(\.date), [nextStart, tomorrowEarly])
        XCTAssertEqual(reading.hours(on: tomorrowEarly).map(\.date), [nextStart, tomorrowEarly])
        XCTAssertTrue(LAAFukuokaWeather.Reading.placeholder.hours(on: now).isEmpty)
    }

    func testWeekFromFukuokaCalendarDayBoundariesSortingAndDeduping() {
        let now = fukuokaDate(2026, 12, 26, 12)
        let start = fukuokaDate(2026, 12, 26, 0)
        let day2 = fukuokaDate(2026, 12, 27, 0)
        let day3 = fukuokaDate(2026, 12, 28, 0)
        let day4 = fukuokaDate(2026, 12, 29, 0)
        let day5 = fukuokaDate(2026, 12, 30, 0)
        let day6 = fukuokaDate(2026, 12, 31, 0)
        let day7 = fukuokaDate(2027, 1, 1, 0)
        let day8 = fukuokaDate(2027, 1, 2, 0)
        let day9 = fukuokaDate(2027, 1, 3, 0)
        let yesterday = fukuokaDate(2026, 12, 25, 0)
        let yesterdayUTC = fukuokaDate(2026, 12, 25, 9)

        func day(_ date: Date, _ low: Double) -> LAAFukuokaWeather.Day {
            LAAFukuokaWeather.Day(
                date: date,
                symbolName: "cloud.fill",
                conditionLabel: "くもり",
                lowCelsius: low,
                highCelsius: low + 5,
                precipitationChance: 0.3
            )
        }

        let reading = LAAFukuokaWeather.Reading(
            conditionRaw: "Cloudy",
            symbolName: "cloud.fill",
            conditionLabel: "くもり",
            temperatureCelsius: 10,
            isDaylight: true,
            fetchedAt: now,
            apparentTemperatureCelsius: 9,
            hourly: nil,
            daily: [
                day(day9, 9),
                day(day8, 8),
                day(day7, 7),
                day(day6, 6),
                day(day5, 5),
                day(day4, 4),
                day(day3, 3),
                day(day3, 3.5),
                day(day2, 2),
                day(start, 1),
                day(yesterdayUTC, 0.5),
                day(yesterday, 0)
            ]
        )

        let week = reading.week(from: now)
        XCTAssertEqual(week.map(\.date), [start, day2, day3, day4, day5, day6, day7])
        XCTAssertEqual(week.map(\.lowCelsius), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(reading.week(from: start).map(\.date), [start, day2, day3, day4, day5, day6, day7])
        XCTAssertEqual(reading.week(from: day2.addingTimeInterval(-1)).map(\.date), [start, day2, day3, day4, day5, day6, day7])
        XCTAssertEqual(reading.week(from: day2).map(\.date), [day2, day3, day4, day5, day6, day7, day8])
        XCTAssertEqual(reading.week(from: day8).map(\.date), [day8, day9])
        XCTAssertTrue(LAAFukuokaWeather.Reading.placeholder.week(from: now).isEmpty)
    }

    func testLegacyCacheRoundTripAndFreshLegacyUpgrade() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-fukuoka-weather-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LAAFukuokaWeatherStore(directory: directory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let legacy = LegacyReading(
            conditionRaw: "Cloudy",
            symbolName: "cloud.fill",
            conditionLabel: "くもり",
            temperatureCelsius: 12.5,
            isDaylight: true,
            fetchedAt: now
        )
        let fileURL = try writeLegacy(legacy, to: directory)

        let decoded = try XCTUnwrap(store.read())
        XCTAssertEqual(decoded.conditionRaw, legacy.conditionRaw)
        XCTAssertEqual(decoded.symbolName, legacy.symbolName)
        XCTAssertEqual(decoded.conditionLabel, legacy.conditionLabel)
        XCTAssertEqual(decoded.temperatureCelsius, legacy.temperatureCelsius)
        XCTAssertEqual(decoded.isDaylight, legacy.isDaylight)
        XCTAssertEqual(decoded.fetchedAt, legacy.fetchedAt)
        XCTAssertNil(decoded.apparentTemperatureCelsius)
        XCTAssertNil(decoded.hourly)
        XCTAssertNil(decoded.daily)
        XCTAssertFalse(decoded.hasForecastData)
        XCTAssertTrue(decoded.isFresh(now: now.addingTimeInterval(60), maxAge: 1800))

        // Re-encoding the extended model still reads as the legacy shape.
        XCTAssertTrue(store.write(decoded))
        let rewritten = try Data(contentsOf: fileURL)
        XCTAssertEqual(try JSONDecoder().decode(LegacyReading.self, from: rewritten), legacy)

        // A fresh legacy cache is not reused; the coordinator fetches an upgrade.
        let upgraded = LAAFukuokaWeather.reading(
            condition: .cloudy,
            symbolName: "cloud.fill",
            temperatureCelsius: 12.5,
            isDaylight: true,
            fetchedAt: now.addingTimeInterval(60),
            apparentTemperatureCelsius: 11,
            hourly: [
                LAAFukuokaWeather.Hour(
                    date: fukuokaDate(2026, 12, 26, 12),
                    symbolName: "cloud.fill",
                    conditionLabel: "くもり",
                    temperatureCelsius: 12,
                    precipitationChance: 0.4
                )
            ],
            daily: [
                LAAFukuokaWeather.Day(
                    date: fukuokaDate(2026, 12, 26, 0),
                    symbolName: "cloud.fill",
                    conditionLabel: "くもり",
                    lowCelsius: 8,
                    highCelsius: 15,
                    precipitationChance: 0.5
                )
            ]
        )
        let coordinator = LAAFukuokaWeatherRefreshCoordinator()
        let upgradedResult = await coordinator.refresh(
            force: false,
            now: now.addingTimeInterval(60),
            store: store
        ) { store, _ in
            store.write(upgraded)
            return upgraded
        }
        XCTAssertEqual(upgradedResult, upgraded)
        XCTAssertEqual(store.read(), upgraded)
        XCTAssertTrue(upgraded.hasForecastData)

        // A fresh extended cache is reused without fetching.
        let cachedResult = await coordinator.refresh(
            force: false,
            now: now.addingTimeInterval(120),
            store: store
        ) { _, _ in
            XCTFail("fresh extended cache should not fetch")
            return nil
        }
        XCTAssertEqual(cachedResult, upgraded)
    }

    func testFreshLegacyCacheUpgradeSharesSingleFlight() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-fukuoka-weather-flight-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LAAFukuokaWeatherStore(directory: directory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let legacy = LegacyReading(
            conditionRaw: "Cloudy",
            symbolName: "cloud.fill",
            conditionLabel: "くもり",
            temperatureCelsius: 12.5,
            isDaylight: true,
            fetchedAt: now
        )
        _ = try writeLegacy(legacy, to: directory)
        let upgraded = LAAFukuokaWeather.reading(
            condition: .cloudy,
            symbolName: "cloud.fill",
            temperatureCelsius: 12.5,
            isDaylight: true,
            fetchedAt: now.addingTimeInterval(60),
            apparentTemperatureCelsius: 11,
            hourly: [],
            daily: []
        )
        let coordinator = LAAFukuokaWeatherRefreshCoordinator()
        let counter = FetchCounter()
        async let first = coordinator.refresh(
            force: false,
            now: now.addingTimeInterval(60),
            store: store
        ) { store, _ in
            _ = await counter.increment()
            try? await Task.sleep(nanoseconds: 50_000_000)
            store.write(upgraded)
            return upgraded
        }
        async let second = coordinator.refresh(
            force: false,
            now: now.addingTimeInterval(60),
            store: store
        ) { store, _ in
            _ = await counter.increment()
            try? await Task.sleep(nanoseconds: 50_000_000)
            store.write(upgraded)
            return upgraded
        }
        let firstResult = await first
        let secondResult = await second
        XCTAssertEqual(firstResult, upgraded)
        XCTAssertEqual(secondResult, upgraded)
        let fetchCount = await counter.count
        XCTAssertEqual(fetchCount, 1)
    }

    private func fukuokaDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0,
        _ second: Int = 0
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return LAAFukuokaWeather.fukuokaCalendar.date(from: components)!
    }

    private func writeLegacy(_ legacy: LegacyReading, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(LAAFukuokaWeatherStore.readingFilename)
        try JSONEncoder().encode(legacy).write(to: fileURL)
        return fileURL
    }
}

private struct LegacyReading: Codable, Equatable {
    let conditionRaw: String
    let symbolName: String
    let conditionLabel: String
    let temperatureCelsius: Double?
    let isDaylight: Bool
    let fetchedAt: Date
}

private actor FetchCounter {
    private(set) var count = 0

    func increment() -> Int {
        count += 1
        return count
    }
}
#endif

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
}
#endif

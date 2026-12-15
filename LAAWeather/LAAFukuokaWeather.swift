import CoreLocation
import Foundation
import WeatherKit

/// Fukuoka City weather displayed icon-only in the Chat tab header and the
/// Fukuoka weather widget. All shared state lives in the App Group container
/// so the app and the widget extension exchange one reading and one official
/// Apple Weather attribution cache.
enum LAAFukuokaWeather {
    static let cityName = "福岡市"
    /// Fukuoka City hall (33.5902 N, 130.4017 E).
    static let latitude = 33.5902
    static let longitude = 130.4017
    static let fallbackSymbolName = "cloud.fill"
    static let attributionFallbackURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!

    /// A WeatherKit current-conditions reading persisted for the app and widget.
    struct Reading: Codable, Equatable, Sendable {
        let conditionRaw: String
        let symbolName: String
        let conditionLabel: String
        let temperatureCelsius: Double?
        let isDaylight: Bool
        let fetchedAt: Date

        var accessibilityLabel: String {
            "\(cityName)の天気、\(conditionLabel)"
        }

        func isFresh(now: Date = Date(), maxAge: TimeInterval) -> Bool {
            now.timeIntervalSince(fetchedAt) < maxAge
        }

        static let placeholder = Reading(
            conditionRaw: "Clear",
            symbolName: "sun.max.fill",
            conditionLabel: "快晴",
            temperatureCelsius: 22,
            isDaylight: true,
            fetchedAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// The Apple Weather attribution returned by WeatherKit. The official
    /// mark images are cached separately in the App Group.
    struct Attribution: Codable, Equatable, Sendable {
        let serviceName: String
        let legalPageURL: URL
        let legalAttributionText: String
    }

    static func reading(condition: WeatherCondition, symbolName: String, temperatureCelsius: Double?, isDaylight: Bool, fetchedAt: Date) -> Reading {
        Reading(
            conditionRaw: condition.rawValue,
            symbolName: symbolName,
            conditionLabel: label(for: condition),
            temperatureCelsius: temperatureCelsius,
            isDaylight: isDaylight,
            fetchedAt: fetchedAt
        )
    }

    /// Japanese condition wording for VoiceOver and the attribution sheet.
    static func label(for condition: WeatherCondition) -> String {
        switch condition {
        case .blizzard: return "吹雪"
        case .blowingDust: return "砂塵"
        case .blowingSnow: return "地吹雪"
        case .breezy: return "風が強い"
        case .clear: return "快晴"
        case .cloudy: return "くもり"
        case .drizzle: return "霧雨"
        case .flurries: return "時々雪"
        case .foggy: return "霧"
        case .freezingDrizzle: return "着氷性の霧雨"
        case .freezingRain: return "着氷性の雨"
        case .frigid: return "極寒"
        case .hail: return "ひょう"
        case .haze: return "もや"
        case .heavyRain: return "大雨"
        case .heavySnow: return "大雪"
        case .hot: return "猛暑"
        case .hurricane: return "ハリケーン"
        case .isolatedThunderstorms: return "所々で雷雨"
        case .mostlyClear: return "晴れ"
        case .mostlyCloudy: return "薄曇り"
        case .partlyCloudy: return "一部晴れ"
        case .rain: return "雨"
        case .scatteredThunderstorms: return "雷雨"
        case .sleet: return "みぞれ"
        case .smoky: return "煙霧"
        case .snow: return "雪"
        case .strongStorms: return "強い嵐"
        case .sunFlurries: return "晴れ時々雪"
        case .sunShowers: return "晴れ時々雨"
        case .thunderstorms: return "雷雨"
        case .tropicalStorm: return "熱帯低気圧"
        case .windy: return "強風"
        case .wintryMix: return "雨と雪"
        @unknown default: return "天気"
        }
    }

    static var fukuokaLocation: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }
}

/// File-backed store in the App Group container shared by the app and widget.
struct LAAFukuokaWeatherStore: Sendable {
    let directory: URL?

    static let readingFilename = "fukuoka-weather-v1.json"
    static let attributionFilename = "fukuoka-weather-attribution-v1.json"
    static let lightMarkFilename = "fukuoka-weather-mark-light.png"
    static let darkMarkFilename = "fukuoka-weather-mark-dark.png"

    init(directory: URL?) {
        self.directory = directory
    }

    /// Mirrors `WidgetSnapshotStore.appGroup` without depending on the
    /// widgets folder, which the notification extension does not compile.
    static var appGroup: String {
        if let value = (Bundle.main.object(forInfoDictionaryKey: "ConduitLauncherAppGroup") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           value.hasPrefix("group.") {
            return value
        }
        #if LAA_BUILD
        return "group.com.laa-inc.laa.launcher"
        #else
        return "group.com.milim.relay.launcher"
        #endif
    }

    static var production: LAAFukuokaWeatherStore {
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroup
        )
        return LAAFukuokaWeatherStore(directory: container)
    }

    private func fileURL(_ name: String) -> URL? {
        directory?.appendingPathComponent(name, isDirectory: false)
    }

    func read() -> LAAFukuokaWeather.Reading? {
        guard let url = fileURL(Self.readingFilename),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LAAFukuokaWeather.Reading.self, from: data)
    }

    @discardableResult
    func write(_ reading: LAAFukuokaWeather.Reading) -> Bool {
        guard let url = fileURL(Self.readingFilename) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(reading)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func readAttribution() -> LAAFukuokaWeather.Attribution? {
        guard let url = fileURL(Self.attributionFilename),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LAAFukuokaWeather.Attribution.self, from: data)
    }

    @discardableResult
    func writeAttribution(_ attribution: LAAFukuokaWeather.Attribution) -> Bool {
        guard let url = fileURL(Self.attributionFilename) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(attribution)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func attributionMarkURL(dark: Bool) -> URL? {
        fileURL(dark ? Self.darkMarkFilename : Self.lightMarkFilename)
    }

    func readAttributionMark(dark: Bool) -> Data? {
        guard let url = attributionMarkURL(dark: dark) else { return nil }
        return try? Data(contentsOf: url)
    }

    @discardableResult
    func writeAttributionMark(_ data: Data, dark: Bool) -> Bool {
        guard let url = attributionMarkURL(dark: dark) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func attributionLegalURL() -> URL {
        readAttribution()?.legalPageURL ?? LAAFukuokaWeather.attributionFallbackURL
    }
}

/// Serializes WeatherKit refreshes per process. WeatherKit is free-tier rate
/// limited, so the app header and widget reuse a reading for 30 minutes and
/// concurrent requests share one in-flight fetch.
actor LAAFukuokaWeatherRefreshCoordinator {
    static let shared = LAAFukuokaWeatherRefreshCoordinator()
    static let maxAge: TimeInterval = 30 * 60

    private var inFlight: Task<LAAFukuokaWeather.Reading?, Never>?

    func refresh(force: Bool = false, now: Date = Date()) async -> LAAFukuokaWeather.Reading? {
        let store = LAAFukuokaWeatherStore.production
        if !force, let cached = store.read(), cached.isFresh(now: now, maxAge: Self.maxAge) {
            return cached
        }
        if let inFlight { return await inFlight.value }
        let task = Task { await LAAFukuokaWeatherRefresher.refresh(store: store, now: now) }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }
}

enum LAAFukuokaWeatherRefresher {
    static func refresh(store: LAAFukuokaWeatherStore, now: Date = Date()) async -> LAAFukuokaWeather.Reading? {
        do {
            let current = try await WeatherService.shared.weather(
                for: LAAFukuokaWeather.fukuokaLocation,
                including: .current
            )
            let temperature = current.temperature.converted(to: .celsius).value
            let reading = LAAFukuokaWeather.reading(
                condition: current.condition,
                symbolName: current.symbolName,
                temperatureCelsius: temperature,
                isDaylight: current.isDaylight,
                fetchedAt: now
            )
            store.write(reading)
            await refreshAttribution(store: store)
            return reading
        } catch {
            return store.read()
        }
    }

    @discardableResult
    static func refreshAttribution(store: LAAFukuokaWeatherStore) async -> LAAFukuokaWeather.Attribution? {
        guard let attribution = try? await WeatherService.shared.attribution else { return store.readAttribution() }
        let cached = LAAFukuokaWeather.Attribution(
            serviceName: attribution.serviceName,
            legalPageURL: attribution.legalPageURL,
            legalAttributionText: attribution.legalAttributionText
        )
        store.writeAttribution(cached)
        async let light = download(attribution.combinedMarkLightURL)
        async let dark = download(attribution.combinedMarkDarkURL)
        let (lightData, darkData) = await (light, dark)
        if let lightData { store.writeAttributionMark(lightData, dark: false) }
        if let darkData { store.writeAttributionMark(darkData, dark: true) }
        return cached
    }

    private static func download(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else { return nil }
        return data
    }
}

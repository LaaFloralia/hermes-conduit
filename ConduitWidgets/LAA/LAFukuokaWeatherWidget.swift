#if LAA_BUILD
import Foundation
import SwiftUI
import UIKit
import WidgetKit
#if LAA_WIDGET_TEST
@testable import Conduit
#endif

/// Timeline entry for the icon-only Fukuoka City weather widget.
struct LAAFukuokaWeatherEntry: TimelineEntry {
    let date: Date
    let reading: LAAFukuokaWeather.Reading?
    let attribution: LAAFukuokaWeather.Attribution?
    let lightMark: Data?
    let darkMark: Data?

    static func make(
        date: Date = Date(),
        reading: LAAFukuokaWeather.Reading?,
        store: LAAFukuokaWeatherStore = .production
    ) -> Self {
        Self(
            date: date,
            reading: reading,
            attribution: store.readAttribution(),
            lightMark: store.readAttributionMark(dark: false),
            darkMark: store.readAttributionMark(dark: true)
        )
    }

    static let placeholder = Self(
        date: Date(),
        reading: .placeholder,
        attribution: nil,
        lightMark: nil,
        darkMark: nil
    )
}

struct LAAFukuokaWeatherProvider: TimelineProvider {
    func placeholder(in context: Context) -> LAAFukuokaWeatherEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (LAAFukuokaWeatherEntry) -> Void) {
        let store = LAAFukuokaWeatherStore.production
        if context.isPreview {
            completion(.make(reading: .placeholder, store: store))
        } else {
            completion(.make(reading: store.read() ?? .placeholder, store: store))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LAAFukuokaWeatherEntry>) -> Void) {
        Task {
            let store = LAAFukuokaWeatherStore.production
            let reading = await LAAFukuokaWeatherRefreshCoordinator.shared.refresh(force: false)
            let now = Date()
            let entry = LAAFukuokaWeatherEntry.make(date: now, reading: reading, store: store)
            // WeatherKit current conditions refresh every 30 minutes; the cache
            // coordinator also throttles app header fetches to the same window.
            completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(LAAFukuokaWeatherRefreshCoordinator.maxAge))))
        }
    }
}

struct LAAFukuokaWeatherWidget: Widget {
    let kind = ConduitWidgetKind.fukuokaWeather

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LAAFukuokaWeatherProvider()) { entry in
            LAAFukuokaWeatherWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(verbatim: "福岡市の天気"))
        .description(Text(verbatim: "福岡市の現在の天気をアイコンで表示します。データ: Apple Weather"))
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

struct LAAFukuokaWeatherWidgetView: View {
    let entry: LAAFukuokaWeatherEntry
    var familyOverride: WidgetFamily? = nil
    var colorSchemeOverride: ColorScheme? = nil
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    private var currentFamily: WidgetFamily { familyOverride ?? family }
    private var currentScheme: ColorScheme { colorSchemeOverride ?? colorScheme }
    private var symbolName: String {
        entry.reading?.symbolName ?? LAAFukuokaWeather.fallbackSymbolName
    }
    private var hasReading: Bool { entry.reading != nil }
    private var accessibilityLabel: String {
        entry.reading?.accessibilityLabel ?? "\(LAAFukuokaWeather.cityName)の天気"
    }
    private var selectedMark: Data? {
        currentScheme == .dark ? (entry.darkMark ?? entry.lightMark) : (entry.lightMark ?? entry.darkMark)
    }
    private var legalURL: URL {
        entry.attribution?.legalPageURL ?? LAAFukuokaWeather.attributionFallbackURL
    }

    var body: some View {
        Group {
            switch currentFamily {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            default: small
            }
        }
        .containerBackground(for: .widget) {
            if currentFamily == .accessoryCircular || currentFamily == .accessoryRectangular {
                Color.clear
            } else {
                LAAColor.surface
            }
        }
    }

    private var weatherIcon: some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(hasReading ? LAAColor.text : LAAColor.secondaryText.opacity(0.5))
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    @ViewBuilder
    private func attributionMark(height: CGFloat) -> some View {
        if let mark = selectedMark, let image = UIImage(data: mark) {
            if #available(iOS 18.0, *) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.accentedDesaturated)
                    .scaledToFit()
                    .frame(height: height)
                    .accessibilityLabel(Text(verbatim: "Apple Weather"))
            } else {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: height)
                    .accessibilityLabel(Text(verbatim: "Apple Weather"))
            }
        } else {
            Link(destination: legalURL) {
                Text(verbatim: "Weather")
                    .font(.system(size: max(8, height * 0.85), weight: .medium))
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
            }
            .accessibilityLabel(Text(verbatim: "Apple Weatherの出典"))
        }
    }

    private var small: some View {
        VStack(spacing: LAASpacing.x2) {
            Spacer(minLength: 0)
            weatherIcon
                .font(.system(size: 56, weight: .light))
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            attributionMark(height: 12)
        }
        .padding(.vertical, LAASpacing.x3)
        .padding(.horizontal, LAASpacing.x3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                weatherIcon
                    .font(.system(size: 26, weight: .light))
                attributionMark(height: 5)
            }
            .padding(4)
        }
        .clipShape(Circle())
    }

    private var rectangular: some View {
        HStack(spacing: LAASpacing.x2) {
            weatherIcon
                .font(.system(size: 34, weight: .light))
            Spacer(minLength: 0)
            attributionMark(height: 8)
        }
        .padding(.horizontal, LAASpacing.x1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif

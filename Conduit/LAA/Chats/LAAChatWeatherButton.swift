#if LAA_BUILD
import LAAKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Fukuoka City weather in the Chat tab header: one glass icon button, no
/// text. Tapping opens the compact detail/attribution sheet required by
/// WeatherKit (official Apple Weather mark and legal attribution page link).
struct LAAChatWeatherButton: View {
    var identifier = "laa.chats.weather"
    private let store: LAAFukuokaWeatherStore
    @State private var reading: LAAFukuokaWeather.Reading?
    @State private var didFinishInitialLoad: Bool
    @State private var showingDetails = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var laaTabActive
    @Environment(\.laaDesktop) private var laaDesktop

    init(identifier: String = "laa.chats.weather", store: LAAFukuokaWeatherStore = .production) {
        self.identifier = identifier
        self.store = store
        let cached = LAAWeatherDebugFixture.reading ?? store.read()
        _reading = State(initialValue: cached)
        _didFinishInitialLoad = State(initialValue: cached != nil)
    }

    var body: some View {
        Group {
            if let reading {
                LAAChromeIconButton(
                    systemName: reading.symbolName,
                    label: reading.accessibilityLabel,
                    identifier: identifier
                ) {
                    showingDetails = true
                }
                .accessibilityValue(Text(verbatim: LAAFukuokaWeather.cityName))
                .accessibilityHint(Text(verbatim: "タップして天気の詳細とApple Weatherの出典を表示"))
            } else if !didFinishInitialLoad {
                LAAChromeIconSurface(
                    systemName: LAAFukuokaWeather.fallbackSymbolName,
                    tint: LAAColor.secondaryText.opacity(0.35),
                    interactive: false
                )
                .accessibilityHidden(true)
            }
        }
        .task(id: LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: laaTabActive
        )) {
            guard LAAAppActivityState.shouldPoll(
                scenePhase: scenePhase,
                isOnScreen: windowOnScreen,
                desktop: laaDesktop,
                tabActive: laaTabActive
            ) else { return }
            await refresh()
        }
        .sheet(isPresented: $showingDetails) {
            LAAFukuokaWeatherSheet(reading: reading, store: store)
        }
    }

    @MainActor private func refresh() async {
        guard LAAWeatherDebugFixture.reading == nil else { return }
        let previous = reading
        let next = await LAAFukuokaWeatherRefreshCoordinator.shared.refresh(force: false)
        if let next {
            reading = next
            didFinishInitialLoad = true
            if next != previous {
                LAAWeatherDebugFixture.reloadWidget()
            }
        } else {
            didFinishInitialLoad = true
        }
    }
}

/// Preview/test-only fixture: never used in release unless the explicit
/// DEBUG launch argument `-LAA_UI_TEST_WEATHER` is present.
enum LAAWeatherDebugFixture {
    #if DEBUG
    static var reading: LAAFukuokaWeather.Reading? {
        let enabled = ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_WEATHER")
            || ProcessInfo.processInfo.environment["LAA_UI_TEST_WEATHER"] == "1"
        guard enabled else { return nil }
        return LAAFukuokaWeather.Reading(
            conditionRaw: "Clear",
            symbolName: "sun.max.fill",
            conditionLabel: "快晴",
            temperatureCelsius: 22,
            isDaylight: true,
            fetchedAt: Date()
        )
    }
    #else
    static var reading: LAAFukuokaWeather.Reading? { nil }
    #endif

    static func reloadWidget() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: ConduitWidgetKind.fukuokaWeather)
        WidgetCenter.shared.reloadTimelines(ofKind: ConduitWidgetKind.employee)
        #endif
    }
}

/// Compact detail sheet behind the header icon. Shows the current reading,
/// official Apple Weather combined mark (once downloaded), legal attribution
/// link and required attribution text.
struct LAAFukuokaWeatherSheet: View {
    let reading: LAAFukuokaWeather.Reading?
    let store: LAAFukuokaWeatherStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var currentReading: LAAFukuokaWeather.Reading?
    @State private var attribution: LAAFukuokaWeather.Attribution?
    @State private var lightMark: Data?
    @State private var darkMark: Data?

    init(reading: LAAFukuokaWeather.Reading?, store: LAAFukuokaWeatherStore) {
        self.reading = reading
        self.store = store
        _currentReading = State(initialValue: reading ?? LAAWeatherDebugFixture.reading ?? store.read())
    }

    private var selectedMark: Data? {
        colorScheme == .dark ? (darkMark ?? lightMark) : (lightMark ?? darkMark)
    }

    var body: some View {
        let displayReading = currentReading ?? reading
        LAAChatHeaderSheet(closeIdentifier: "laa.weather.close") {
            VStack(spacing: LAASpace.s12) {
                Image(systemName: displayReading?.symbolName ?? LAAFukuokaWeather.fallbackSymbolName)
                    .font(.system(size: 64, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: LAAFukuokaWeather.cityName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(LAAColor.text)
                if let displayReading {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: displayReading.conditionLabel)
                            .foregroundStyle(LAAColor.text)
                        if let temperature = displayReading.temperatureCelsius {
                            Text(verbatim: "\(Int(temperature.rounded()))°")
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                    }
                    .font(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("laa.weather.detail")

            Divider().overlay(LAAColor.separator)

            VStack(spacing: LAASpace.s8) {
                Link(destination: attribution?.legalPageURL ?? store.attributionLegalURL()) {
                    Group {
                        if let mark = selectedMark, let image = UIImage(data: mark) {
                            Image(uiImage: image).resizable().scaledToFit().frame(height: 18)
                        } else {
                            Text(verbatim: attribution?.serviceName ?? "Apple Weather")
                                .font(.footnote).underline().foregroundStyle(LAAColor.link)
                        }
                    }
                    .frame(minHeight: LAAButtonMetrics.chromeSurfaceHit)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: "\(attribution?.serviceName ?? "Apple Weather")の出典"))
                .accessibilityIdentifier("laa.weather.attribution")
                Text(verbatim: attribution?.legalAttributionText ?? "Weather data provided by Apple Weather.")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .task { await loadAttribution() }
    }

    @MainActor private func loadAttribution() async {
        if LAAWeatherDebugFixture.reading == nil {
            if let refreshed = await LAAFukuokaWeatherRefreshCoordinator.shared.refresh(force: false) {
                currentReading = refreshed
                LAAWeatherDebugFixture.reloadWidget()
            } else if currentReading == nil {
                currentReading = store.read()
            }
        }
        attribution = store.readAttribution()
        reloadMarks()
        if LAAWeatherDebugFixture.reading == nil && (attribution == nil || selectedMark == nil) {
            attribution = await LAAFukuokaWeatherRefresher.refreshAttribution(store: store)
            reloadMarks()
        }
    }

    private func reloadMarks() {
        lightMark = store.readAttributionMark(dark: false)
        darkMark = store.readAttributionMark(dark: true)
    }
}
#endif

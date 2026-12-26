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
    }

    var body: some View {
        LAAChromeIconButton(
            systemName: reading?.symbolName ?? "cloud",
            label: reading?.accessibilityLabel ?? "福岡市の天気",
            identifier: identifier
        ) {
            showingDetails = true
        }
        .accessibilityHint(Text(verbatim: "時間別・週間予報とApple Weatherの出典を表示"))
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
            LAAFukuokaWeatherSheet(reading: reading, store: store) { reading = $0 }
        }
    }

    @MainActor private func refresh() async {
        guard LAAWeatherDebugFixture.reading == nil else { return }
        let previous = reading
        let next = await LAAFukuokaWeatherRefreshCoordinator.shared.refresh(force: false)
        if let next {
            reading = next
            if next != previous { LAAWeatherDebugFixture.reloadWidget() }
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
        return sample(at: Date())
    }

    static func sample(at now: Date) -> LAAFukuokaWeather.Reading {
        let calendar = LAAFukuokaWeather.fukuokaCalendar
        let start = calendar.startOfDay(for: now)
        let symbols = ["sun.max.fill", "cloud.sun.fill", "cloud.rain.fill", "cloud.fill"]
        let conditions = ["晴れ", "晴れ時々曇り", "雨", "曇り"]
        let chance = [0.0, 0.2, 0.75, 0.35]
        let hours = (0..<24).map { i -> LAAFukuokaWeather.Hour in
            let k = (i / 3) % symbols.count
            return .init(date: start.addingTimeInterval(Double(i * 3600)), symbolName: symbols[k],
                         conditionLabel: conditions[k], temperatureCelsius: Double(24 - abs(14 - i)),
                         precipitationChance: chance[k])
        }
        let days = (0..<7).map { i -> LAAFukuokaWeather.Day in
            let k = i % symbols.count
            return .init(date: calendar.date(byAdding: .day, value: i, to: start)!, symbolName: symbols[k],
                         conditionLabel: conditions[k], lowCelsius: [12, 10, 9, 11, 13, 14, 9][i],
                         highCelsius: [24, 21, 16, 18, 23, 22, 17][i], precipitationChance: chance[k])
        }
        return .init(conditionRaw: "Clear", symbolName: "sun.max.fill", conditionLabel: "晴れ",
                     temperatureCelsius: 22, isDaylight: true, fetchedAt: now,
                     apparentTemperatureCelsius: 21, hourly: hours, daily: days)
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

/// The compact header and widget stay icon-only; only this sheet lays out forecasts.
struct LAAFukuokaWeatherSheet: View {
    let store: LAAFukuokaWeatherStore
    private let onUpdate: (LAAFukuokaWeather.Reading) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.laaPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    #if DEBUG
    private var snapshotDate: Date?

    init(snapshotAt date: Date, store: LAAFukuokaWeatherStore) {
        self.init(reading: LAAWeatherDebugFixture.sample(at: date), store: store)
        snapshotDate = date
    }
    #endif
    @State private var currentReading: LAAFukuokaWeather.Reading?
    @State private var attribution: LAAFukuokaWeather.Attribution?
    @State private var lightMark: Data?
    @State private var darkMark: Data?

    init(reading: LAAFukuokaWeather.Reading?, store: LAAFukuokaWeatherStore,
         onUpdate: @escaping (LAAFukuokaWeather.Reading) -> Void = { _ in }) {
        self.onUpdate = onUpdate
        self.store = store
        _currentReading = State(initialValue: reading ?? LAAWeatherDebugFixture.reading ?? store.read())
    }

    private var selectedMark: Data? {
        colorScheme == .dark ? darkMark : lightMark
    }

    var body: some View {
        VStack(spacing: LAASpace.s8) {
            HStack {
                Text(verbatim: LAAFukuokaWeather.cityName)
                    .font(.title2.weight(.semibold)).foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                LAACloseButton(label: "閉じる") { dismiss() }.accessibilityIdentifier("laa.weather.close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    if let currentReading {
                        TimelineView(.everyMinute) { timeline in
                            #if DEBUG
                            LAAWeatherForecast(reading: currentReading, now: snapshotDate ?? timeline.date)
                            #else
                            LAAWeatherForecast(reading: currentReading, now: timeline.date)
                            #endif
                        }
                    } else if loaded {
                        ContentUnavailableView {
                            Label { Text(verbatim: "天気を更新してください") } icon: { Image(systemName: "cloud") }
                        } actions: {
                            Button { Task { await load(force: true) } } label: { Text(verbatim: "再試行") }
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    source
                }
            }
            .refreshable { await load(force: true) }
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAASpace.s16)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(palette.bg.ignoresSafeArea())
        .presentationDetents([.large])
        .task { await load(force: false) }
    }

    private var source: some View {
        VStack(spacing: LAASpace.s4) {
            Link(destination: attribution?.legalPageURL ?? store.attributionLegalURL()) {
                HStack(spacing: LAASpace.s12) {
                    if let mark = selectedMark, let image = UIImage(data: mark) {
                        Image(uiImage: image).resizable().scaledToFit().frame(height: 18)
                            .accessibilityIdentifier("laa.weather.mark")
                    } else {
                        Text(verbatim: attribution?.serviceName ?? "Apple Weather")
                    }
                    Text(verbatim: "データ提供元").underline()
                }
                .foregroundStyle(palette.accent).font(.footnote)
                .frame(minHeight: LAAButtonMetrics.chromeSurfaceHit)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: "\(attribution?.serviceName ?? "Apple Weather")の出典"))
            .accessibilityIdentifier("laa.weather.attribution")
            if let text = attribution?.legalAttributionText, !text.isEmpty {
                DisclosureGroup {
                    Text(verbatim: text).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text(verbatim: "気象データの利用表記")
                }
                .font(.footnote).foregroundStyle(palette.textMuted).tint(palette.accent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, LAASpace.s12)
    }

    @MainActor private func load(force: Bool) async {
        attribution = store.readAttribution()
        reloadMarks()
        defer { loaded = true }
        #if DEBUG
        if snapshotDate != nil { return }
        #endif
        guard LAAWeatherDebugFixture.reading == nil else { return }
        if let refreshed = await LAAFukuokaWeatherRefreshCoordinator.shared.refresh(force: force),
           refreshed != currentReading {
            currentReading = refreshed
            onUpdate(refreshed)
            LAAWeatherDebugFixture.reloadWidget()
        }
        attribution = store.readAttribution()
        reloadMarks()
        if attribution == nil || selectedMark == nil {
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

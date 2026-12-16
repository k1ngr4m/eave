/*
 * Eave (DynamicIsland)
 * Native SwiftUI QWeather forecast view inside the notch.
 */

import AppKit
import Defaults
import SwiftUI

private enum WeatherDetailSection: String, CaseIterable, Identifiable {
    case overview = "概览"
    case hourly = "逐时"
    case daily = "7日"
    case airAndIndices = "空气指数"

    var id: String { rawValue }
}

struct NotchWeatherView: View {
    @ObservedObject private var manager = WeatherForecastManager.shared
    @Default(.weatherTemperatureUnit) private var tempUnit
    @Default(.weatherUseCurrentLocation) private var usesGPS
    @Default(.weatherSavedLocations) private var savedLocations

    @State private var section: WeatherDetailSection = .overview
    @State private var showingCitySearch = false
    @State private var searchQuery = ""
    @State private var showingAlerts = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        VStack(spacing: 8) {
            if !manager.isConfigured {
                unconfiguredState
            } else {
                topBar
                if showingCitySearch {
                    inlineCitySearchBar
                }
                if let error = manager.errorMessage {
                    errorBanner(error)
                }
                if showingAlerts, let alerts = manager.bundle?.alerts, !alerts.isEmpty {
                    alertDetailStrip(alerts)
                }
                contentBody
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            manager.refreshIfNeeded()
        }
        .onDisappear {
            showingCitySearch = false
            searchQuery = ""
            manager.clearSearch()
        }
    }

    // MARK: - Unconfigured Empty State

    private var unconfiguredState: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                Image(systemName: "cloud.sun.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 32))
                VStack(alignment: .leading, spacing: 3) {
                    Text("和风天气未配置")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.primary)
                    Text("配置专属 API Host 与 API Key / JWT 即可查看实况、24h 逐时、7 日预报、分钟降水、预警与空气质量")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)

            HStack(spacing: 10) {
                Button {
                    SettingsWindowController.shared.showWindow(tab: .weather)
                } label: {
                    Label("打开天气设置", systemImage: "gearshape.fill")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    if let url = URL(string: "https://console.qweather.com/") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("和风控制台", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            cityPickerMenu

            if let alerts = manager.bundle?.alerts, let first = alerts.first {
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        showingAlerts.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                        Text(alerts.count > 1 ? "\(first.eventName) +\(alerts.count - 1)" : first.eventName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(QWeatherVisualMapper.alertColor(for: first.colorCode).opacity(0.22), in: Capsule())
                    .foregroundStyle(QWeatherVisualMapper.alertColor(for: first.colorCode))
                }
                .buttonStyle(.plain)
                .help(first.headline)
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                ForEach(WeatherDetailSection.allCases) { item in
                    let active = section == item
                    Button {
                        withAnimation(.smooth(duration: 0.2)) {
                            section = item
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(active ? Color.primary.opacity(0.16) : Color.clear, in: Capsule())
                            .foregroundStyle(active ? Color.primary : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.primary.opacity(0.06), in: Capsule())

            Button {
                Task { await manager.refresh(force: true) }
            } label: {
                Group {
                    if manager.isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.06), in: Circle())
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(manager.isLoading)
            .help(manager.bundle.map { "刷新天气（更新于 \(Self.timeFormatter.string(from: $0.fetchedAt))）" } ?? "刷新天气")

            Button {
                SettingsWindowController.shared.showWindow(tab: .weather)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("天气设置")
        }
    }

    private var cityPickerMenu: some View {
        Menu {
            Button {
                manager.locateAndRefresh()
            } label: {
                Label(usesGPS ? "当前位置（已启用）" : "定位当前位置", systemImage: "location.fill")
            }

            Divider()

            let cities = savedLocations.isEmpty ? [QWeatherSavedLocation.beijing] : savedLocations
            ForEach(cities) { city in
                Button {
                    manager.selectLocation(city)
                } label: {
                    let isSelected = !usesGPS && manager.activeLocation.id == city.id
                    Label(
                        city.sublabel.isEmpty ? city.name : "\(city.name) · \(city.sublabel)",
                        systemImage: isSelected ? "checkmark" : "mappin"
                    )
                }
            }

            Divider()

            Button {
                withAnimation(.smooth(duration: 0.2)) {
                    showingCitySearch.toggle()
                }
            } label: {
                Label("搜索并添加城市…", systemImage: "magnifyingglass")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: usesGPS ? "location.fill" : "mappin.and.ellipse")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.cyan)
                Text(manager.bundle?.location.name ?? manager.activeLocation.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - Inline City Search

    private var inlineCitySearchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("输入城市名（如 上海、杭州、Tokyo）", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onChange(of: searchQuery) { _, newValue in
                        manager.searchCities(query: newValue)
                    }
                if manager.isSearching {
                    ProgressView().controlSize(.mini)
                }
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        showingCitySearch = false
                        searchQuery = ""
                        manager.clearSearch()
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if !manager.searchResults.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(manager.searchResults) { city in
                            Button {
                                manager.addLocation(city, select: true)
                                withAnimation(.smooth(duration: 0.2)) {
                                    showingCitySearch = false
                                    searchQuery = ""
                                    manager.clearSearch()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(city.name)
                                        .font(.system(size: 11, weight: .semibold))
                                    if !city.adm1.isEmpty && city.adm1 != city.name {
                                        Text(city.adm1)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.cyan)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func alertDetailStrip(_ alerts: [QWeatherAlertItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(alerts) { alert in
                    let tint = QWeatherVisualMapper.alertColor(for: alert.colorCode)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(tint)
                            Text(alert.headline)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        if !alert.description.isEmpty {
                            Text(alert.description)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: 320, alignment: .leading)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    // MARK: - Main Content Switcher

    @ViewBuilder
    private var contentBody: some View {
        if let bundle = manager.bundle {
            switch section {
            case .overview:
                overviewContent(bundle)
            case .hourly:
                hourlyContent(bundle)
            case .daily:
                dailyContent(bundle)
            case .airAndIndices:
                airAndIndicesContent(bundle)
            }
        } else if manager.isLoading {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在获取和风天气实况与预报…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "cloud.slash")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                Text("暂无天气数据，点击右上角刷新重试")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 1. Overview Section

    private func overviewContent(_ bundle: QWeatherBundle) -> some View {
        HStack(spacing: 10) {
            heroCard(bundle)
                .frame(width: 235)

            VStack(spacing: 8) {
                if let minutely = bundle.minutely {
                    minutelyStrip(minutely)
                }

                if !bundle.hourly.isEmpty {
                    overviewHourlyCard(Array(bundle.hourly.prefix(12)))
                }

                if !bundle.daily.isEmpty {
                    overviewMiniDailyStrip(Array(bundle.daily.prefix(5)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func heroCard(_ bundle: QWeatherBundle) -> some View {
        let now = bundle.now
        let today = bundle.daily.first
        let accent = QWeatherVisualMapper.accentColor(for: now.conditionCode)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: QWeatherVisualMapper.sfSymbol(for: now.conditionCode))
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 34))
                    .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tempUnit.format(celsius: now.temp))
                            .font(.system(size: 34, weight: .light, design: .rounded))
                            .monospacedDigit()
                        Text(now.conditionText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text("体感 \(tempUnit.format(celsius: now.feelsLike))")
                        if let today {
                            Text("·")
                            Text("↑\(tempUnit.format(celsius: today.tempMax)) ↓\(tempUnit.format(celsius: today.tempMin))")
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }

            Divider().opacity(0.25)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                metricCell(icon: "wind", label: now.windDir, value: "\(now.windScale) · \(Int(now.windSpeedKmh.rounded()))km/h")
                metricCell(icon: "humidity.fill", label: "相对湿度", value: "\(now.humidity)%")
                metricCell(icon: "gauge.medium", label: "海平面气压", value: "\(Int(now.pressureHpa.rounded())) hPa")
                if let aqi = bundle.airQuality?.primaryIndex {
                    metricCell(
                        icon: "aqi.medium",
                        label: "空气质量",
                        value: "\(aqi.category) \(aqi.aqiDisplay)",
                        tint: QWeatherVisualMapper.aqiColor(for: aqi)
                    )
                } else if let vis = now.visibilityKm {
                    metricCell(icon: "eye.fill", label: "能见度", value: String(format: "%.1f km", vis))
                } else {
                    metricCell(icon: "drop.fill", label: "当前降水", value: String(format: "%.1f mm", now.precipMm))
                }
            }

            Spacer(minLength: 0)

            HStack {
                if let sunrise = today?.sunrise, let sunset = today?.sunset {
                    Label("\(sunrise) / \(sunset)", systemImage: "sunrise.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("和风 \(now.sourceVersion) · \(Self.timeFormatter.string(from: bundle.fetchedAt))")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                RadialGradient(
                    colors: [accent.opacity(0.18), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 160
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func metricCell(icon: String, label: String, value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5))
                    .foregroundStyle(tint ?? .secondary)
                Text(label)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint ?? Color.primary.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func minutelyStrip(_ minutely: QWeatherMinutelyData) -> some View {
        HStack(spacing: 8) {
            Image(systemName: minutely.hasPrecipitation ? "cloud.rain.fill" : "umbrella.fill")
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 12))
            Text(minutely.summary)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(minutely.hasPrecipitation ? Color.cyan : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if minutely.hasPrecipitation {
                let maxP = max(minutely.minutely.map(\.precip).max() ?? 0.5, 0.2)
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(minutely.minutely.prefix(24)) { pt in
                        let h = max(2, CGFloat(pt.precip / maxP) * 14)
                        Capsule()
                            .fill(pt.precip > 0 ? Color.cyan : Color.primary.opacity(0.14))
                            .frame(width: 2.5, height: h)
                    }
                }
                .frame(height: 15, alignment: .bottom)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            (minutely.hasPrecipitation ? Color.cyan.opacity(0.10) : Color.primary.opacity(0.05)),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    private func overviewHourlyCard(_ hours: [QWeatherHourlyPoint]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("逐小时趋势")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("查看 24h") {
                    withAnimation(.smooth(duration: 0.2)) { section = .hourly }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.cyan)
            }

            HourlyTemperatureCurveView(points: hours, unit: tempUnit)
                .frame(height: 54)

            HStack(spacing: 0) {
                let strideCount = max(1, hours.count / 6)
                ForEach(Array(hours.enumerated().filter { $0.offset % strideCount == 0 }.prefix(6)), id: \.element.id) { _, pt in
                    VStack(spacing: 2) {
                        Image(systemName: QWeatherVisualMapper.sfSymbol(for: pt.conditionCode))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 11))
                        Text(tempUnit.format(celsius: pt.temp))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                        Text(pt.hourLabel)
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func overviewMiniDailyStrip(_ days: [QWeatherDailyPoint]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.element.id) { idx, day in
                Button {
                    withAnimation(.smooth(duration: 0.2)) { section = .daily }
                } label: {
                    VStack(spacing: 2) {
                        Text(weekdayLabel(for: day.fxDate, index: idx))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(idx == 0 ? Color.cyan : Color.secondary)
                        Image(systemName: QWeatherVisualMapper.sfSymbol(for: day.iconDay))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 12))
                        Text("\(tempUnit.format(celsius: day.tempMin))/\(tempUnit.format(celsius: day.tempMax))")
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 2. Hourly Section

    private func hourlyContent(_ bundle: QWeatherBundle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if bundle.hourly.isEmpty {
                emptySectionPlaceholder("暂无逐小时预报数据")
            } else {
                HourlyTemperatureCurveView(points: Array(bundle.hourly.prefix(24)), unit: tempUnit)
                    .frame(height: 82)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(bundle.hourly.prefix(24)) { pt in
                            VStack(spacing: 4) {
                                Text(pt.hourLabel)
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Image(systemName: QWeatherVisualMapper.sfSymbol(for: pt.conditionCode))
                                    .symbolRenderingMode(.multicolor)
                                    .font(.system(size: 15))
                                Text(tempUnit.format(celsius: pt.temp))
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                Text(pt.conditionText)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let pop = pt.pop, pop > 0 {
                                    Text("💧\(pop)%")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.cyan)
                                        .monospacedDigit()
                                } else {
                                    Text("\(pt.windScale)")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(width: 56)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Daily 7-Day Section

    private func dailyContent(_ bundle: QWeatherBundle) -> some View {
        Group {
            if bundle.daily.isEmpty {
                emptySectionPlaceholder("暂无 7 日预报数据")
            } else {
                let globalMin = bundle.daily.map(\.tempMin).min() ?? 0
                let globalMax = bundle.daily.map(\.tempMax).max() ?? 30
                let span = max(globalMax - globalMin, 1)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(Array(bundle.daily.enumerated()), id: \.element.id) { idx, day in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(weekdayLabel(for: day.fxDate, index: idx))
                                        .font(.system(size: 11.5, weight: idx == 0 ? .semibold : .medium))
                                        .foregroundStyle(idx == 0 ? Color.cyan : Color.primary)
                                    Text(String(day.fxDate.suffix(5)))
                                        .font(.system(size: 9.5))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 44, alignment: .leading)

                                HStack(spacing: 5) {
                                    Image(systemName: QWeatherVisualMapper.sfSymbol(for: day.iconDay))
                                        .symbolRenderingMode(.multicolor)
                                        .font(.system(size: 14))
                                        .frame(width: 20)
                                    Text(day.textDay)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.primary.opacity(0.85))
                                        .lineLimit(1)
                                }
                                .frame(width: 84, alignment: .leading)

                                Group {
                                    if let pop = day.pop, pop > 0 {
                                        Label("\(pop)%", systemImage: "drop.fill")
                                            .foregroundStyle(.cyan)
                                    } else if let precip = day.precipMm, precip > 0.05 {
                                        Label(String(format: "%.1fmm", precip), systemImage: "drop.fill")
                                            .foregroundStyle(.cyan)
                                    } else {
                                        Text("\(day.windDirDay) \(day.windScaleDay)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .lineLimit(1)
                                .frame(width: 78, alignment: .leading)

                                Text(tempUnit.format(celsius: day.tempMin))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30, alignment: .trailing)

                                GeometryReader { geo in
                                    let lowFrac = CGFloat((day.tempMin - globalMin) / span)
                                    let highFrac = CGFloat((day.tempMax - globalMin) / span)
                                    let barWidth = max(10, (highFrac - lowFrac) * geo.size.width)
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.primary.opacity(0.10))
                                            .frame(height: 5)
                                        Capsule()
                                            .fill(
                                                LinearGradient(
                                                    colors: [.cyan, .yellow, .orange],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                            )
                                            .frame(width: barWidth, height: 5)
                                            .offset(x: lowFrac * (geo.size.width - barWidth))
                                    }
                                    .frame(maxHeight: .infinity, alignment: .center)
                                }
                                .frame(height: 14)

                                Text(tempUnit.format(celsius: day.tempMax))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .frame(width: 30, alignment: .leading)

                                if let sunrise = day.sunrise, let sunset = day.sunset {
                                    Text("\(sunrise)-\(sunset)")
                                        .font(.system(size: 9.5))
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 68, alignment: .trailing)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Air Quality & Life Indices Section

    private func airAndIndicesContent(_ bundle: QWeatherBundle) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                if let air = bundle.airQuality, let primary = air.primaryIndex {
                    let aqiTint = QWeatherVisualMapper.aqiColor(for: primary)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(primary.aqiDisplay)
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(aqiTint)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text("\(primary.name) · \(primary.category)")
                                        .font(.system(size: 12, weight: .semibold))
                                    if let mainPoll = primary.primaryPollutantName, !mainPoll.isEmpty {
                                        Text("首要污染物 \(mainPoll)")
                                            .font(.system(size: 10))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(aqiTint.opacity(0.18), in: Capsule())
                                            .foregroundStyle(aqiTint)
                                    }
                                }
                                if let advice = primary.generalAdvice, !advice.isEmpty {
                                    Text(advice)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                        }

                        if !air.pollutants.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(air.pollutants.prefix(6)) { p in
                                    VStack(spacing: 1) {
                                        Text(p.name)
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                        Text(String(format: p.value >= 10 ? "%.0f" : "%.1f", p.value))
                                            .font(.system(size: 11, weight: .semibold))
                                            .monospacedDigit()
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if !bundle.indices.isEmpty {
                    let priorityOrder = ["3", "5", "1", "8", "9", "2", "14", "6"]
                    let sortedIndices = bundle.indices.sorted { a, b in
                        let ia = priorityOrder.firstIndex(of: a.type) ?? 99
                        let ib = priorityOrder.firstIndex(of: b.type) ?? 99
                        return ia < ib
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(sortedIndices.prefix(8)) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Image(systemName: QWeatherVisualMapper.indexSymbol(for: item.type))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.cyan)
                                    Text(item.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.category)
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.cyan.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.cyan)
                                }
                                if !item.text.isEmpty {
                                    Text(item.text)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                } else if bundle.airQuality == nil {
                    emptySectionPlaceholder("暂无空气质量与生活指数数据")
                }
            }
        }
    }

    private func emptySectionPlaceholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func weekdayLabel(for dateStr: String, index: Int) -> String {
        if index == 0 { return "今天" }
        if index == 1 { return "明天" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "zh_CN")
        guard let date = formatter.date(from: dateStr) else {
            return String(dateStr.suffix(5))
        }
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "zh_CN")
        weekdayFormatter.dateFormat = "EEE"
        return weekdayFormatter.string(from: date)
    }
}

// MARK: - Smooth Hourly Temperature & Precipitation Curve

private struct HourlyTemperatureCurveView: View {
    let points: [QWeatherHourlyPoint]
    let unit: WeatherTemperatureUnit

    var body: some View {
        let temps = points.map { unit.convert(celsius: $0.temp) }
        let minT = (temps.min() ?? 0) - 1.5
        let maxT = (temps.max() ?? 10) + 1.5
        let range = max(maxT - minT, 1.0)

        Canvas { context, size in
            guard points.count >= 2 else { return }
            let insetX: CGFloat = 8
            let insetTop: CGFloat = 10
            let insetBottom: CGFloat = 6
            let usableW = max(size.width - insetX * 2, 1)
            let usableH = max(size.height - insetTop - insetBottom, 1)

            func coord(at index: Int) -> CGPoint {
                let x = insetX + CGFloat(index) / CGFloat(points.count - 1) * usableW
                let norm = (temps[index] - minT) / range
                let y = insetTop + (1.0 - CGFloat(norm)) * usableH
                return CGPoint(x: x, y: y)
            }

            // Precipitation probability vertical bars in background
            for (idx, pt) in points.enumerated() {
                if let pop = pt.pop, pop > 0 {
                    let p = coord(at: idx)
                    let barH = max(2, CGFloat(pop) / 100.0 * (usableH * 0.6))
                    let rect = CGRect(x: p.x - 2, y: size.height - insetBottom - barH, width: 4, height: barH)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.cyan.opacity(0.26)))
                }
            }

            var line = Path()
            let first = coord(at: 0)
            line.move(to: first)
            for i in 1..<points.count {
                let prev = coord(at: i - 1)
                let curr = coord(at: i)
                let midX = (prev.x + curr.x) / 2
                line.addCurve(
                    to: curr,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: curr.y)
                )
            }

            var area = line
            let last = coord(at: points.count - 1)
            area.addLine(to: CGPoint(x: last.x, y: size.height - insetBottom))
            area.addLine(to: CGPoint(x: first.x, y: size.height - insetBottom))
            area.closeSubpath()

            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [Color.orange.opacity(0.28), Color.cyan.opacity(0.03)]),
                    startPoint: CGPoint(x: 0, y: insetTop),
                    endPoint: CGPoint(x: 0, y: size.height - insetBottom)
                )
            )

            context.stroke(
                line,
                with: .linearGradient(
                    Gradient(colors: [.cyan, .orange]),
                    startPoint: CGPoint(x: 0, y: size.height),
                    endPoint: CGPoint(x: 0, y: 0)
                ),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )

            // Current point highlight
            context.fill(
                Path(ellipseIn: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6)),
                with: .color(.white)
            )
        }
    }
}

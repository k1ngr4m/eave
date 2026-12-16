/*
 * Eave (DynamicIsland)
 * Settings page for the QWeather-powered Notch Weather feature.
 */

import AppKit
import Defaults
import SwiftUI

struct WeatherSettingsSection: View {
    @ObservedObject private var manager = WeatherForecastManager.shared
    @Default(.enableWeatherFeature) private var enabled
    @Default(.qweatherAPIHost) private var storedHost
    @Default(.weatherSavedLocations) private var savedLocations
    @Default(.weatherSelectedLocationID) private var selectedLocationID
    @Default(.weatherUseCurrentLocation) private var useCurrentLocation
    @Default(.weatherTemperatureUnit) private var temperatureUnit
    @Default(.weatherRefreshInterval) private var refreshInterval
    @Default(.weatherShowInHomeGlance) private var showInHomeGlance

    @State private var hostInput: String = ""
    @State private var apiKeyInput: String = ""
    @State private var showAPIKey = false
    @State private var isTesting = false
    @State private var testResult: QWeatherConnectionTestResult?
    @State private var cityQuery = ""

    var body: some View {
        Section {
            Defaults.Toggle(key: .enableWeatherFeature) {
                Label("启用和风天气标签页", systemImage: "cloud.sun.fill")
            }
            .onChange(of: enabled) { _, value in
                if !value && DynamicIslandViewCoordinator.shared.currentView == .weather {
                    DynamicIslandViewCoordinator.shared.currentView = .home
                }
            }

            Defaults.Toggle(key: .weatherShowInHomeGlance) {
                Label("在刘海首页概览行显示和风天气", systemImage: "house")
            }
            .disabled(!enabled)
        } header: {
            Text("基本开关")
        } footer: {
            Text("仅使用和风天气官方免费接口（实况、24h 逐小时、7 日预报、分钟级降水、官方灾害预警、空气质量与生活指数），不调用 Open-Meteo。")
        }

        Section {
            TextField("专属 API Host", text: $hostInput, prompt: Text("例如 abcxyz.re.qweatherapi.com"))
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                if showAPIKey {
                    TextField("API Key 或 JWT", text: $apiKeyInput, prompt: Text("支持 X-QW-Api-Key 或 Ed25519 JWT"))
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("API Key 或 JWT", text: $apiKeyInput, prompt: Text("支持 X-QW-Api-Key 或 Ed25519 JWT"))
                        .textFieldStyle(.roundedBorder)
                }
                Button {
                    showAPIKey.toggle()
                } label: {
                    Image(systemName: showAPIKey ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(showAPIKey ? "隐藏凭据" : "显示凭据")
            }

            HStack(spacing: 10) {
                Button("保存凭据") {
                    manager.updateCredentials(host: hostInput, apiKey: apiKeyInput)
                    testResult = nil
                }
                .buttonStyle(.borderedProminent)

                Button {
                    runConnectionTest()
                } label: {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        }
                    } else {
                        Text("测试连接")
                    }
                }
                .disabled(isTesting)

                Spacer()

                Link("打开和风控制台", destination: URL(string: "https://console.qweather.com/")!)
                    .font(.caption)
            }

            if let result = testResult {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.ok ? .green : .red)
                    Text(result.message)
                        .font(.caption)
                        .foregroundStyle(result.ok ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("和风天气凭据")
        } footer: {
            Text("API Key / JWT 加密存储在系统钥匙串（Keychain）中，不以明文写入偏好设置。")
        }

        Section {
            Defaults.Toggle(key: .weatherUseCurrentLocation) {
                Label("优先使用当前 GPS 定位", systemImage: "location.fill")
            }
            .onChange(of: useCurrentLocation) { _, newValue in
                if newValue {
                    manager.locateAndRefresh()
                } else {
                    Task { await manager.refresh(force: false) }
                }
            }

            HStack(spacing: 8) {
                TextField("搜索城市（支持中英文）", text: $cityQuery, prompt: Text("如 上海、深圳、东京"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: cityQuery) { _, value in
                        manager.searchCities(query: value)
                    }
                if manager.isSearching {
                    ProgressView().controlSize(.small)
                }
            }
            .disabled(!manager.isConfigured)

            if !manager.searchResults.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(manager.searchResults.prefix(5)) { city in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(city.name).font(.callout.weight(.medium))
                                if !city.sublabel.isEmpty {
                                    Text(city.sublabel).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("添加") {
                                manager.addLocation(city, select: true)
                                cityQuery = ""
                                manager.clearSearch()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            let cities = savedLocations.isEmpty ? [QWeatherSavedLocation.beijing] : savedLocations
            ForEach(cities) { city in
                HStack {
                    Button {
                        manager.selectLocation(city)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: (!useCurrentLocation && selectedLocationID == city.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle((!useCurrentLocation && selectedLocationID == city.id) ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(city.name)
                                if !city.sublabel.isEmpty {
                                    Text(city.sublabel).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if cities.count > 1 {
                        Button(role: .destructive) {
                            manager.removeLocation(id: city.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("观测城市")
        }

        Section {
            Picker("温度单位", selection: $temperatureUnit) {
                Text("摄氏度 (°C)").tag(WeatherTemperatureUnit.celsius)
                Text("华氏度 (°F)").tag(WeatherTemperatureUnit.fahrenheit)
            }

            Picker("自动刷新间隔", selection: $refreshInterval) {
                Text("10 分钟").tag(TimeInterval(600))
                Text("15 分钟").tag(TimeInterval(900))
                Text("30 分钟").tag(TimeInterval(1800))
                Text("60 分钟").tag(TimeInterval(3600))
            }
        } header: {
            Text("显示与刷新")
        }
        .onAppear {
            hostInput = storedHost
            apiKeyInput = QWeatherCredentialStore.shared.apiKey
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testResult = nil
        let host = hostInput
        let key = apiKeyInput
        Task {
            let result = await manager.testConnection(host: host, apiKey: key)
            testResult = result
            isTesting = false
            if result.ok {
                manager.updateCredentials(host: host, apiKey: key)
            }
        }
    }
}

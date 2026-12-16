/*
 * Eave (DynamicIsland)
 * State manager for the QWeather-backed Notch Weather tab.
 */

import Foundation
import CoreLocation
import Combine
import Defaults

@MainActor
final class WeatherForecastManager: ObservableObject {
    static let shared = WeatherForecastManager()

    @Published private(set) var bundle: QWeatherBundle?
    @Published private(set) var isLoading = false
    @Published private(set) var isLocating = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var searchResults: [QWeatherSavedLocation] = []
    @Published private(set) var isSearching = false
    @Published private(set) var currentGPSLocation: QWeatherSavedLocation?
    @Published private(set) var credentialsVersion: Int = 0

    private let client: QWeatherClient
    private let locationProvider = QWeatherLocationProvider()
    private var fetchTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private init(client: QWeatherClient = .shared) {
        self.client = client
        observeDefaults()
    }

    // MARK: - Configuration

    var currentConfig: QWeatherConfig {
        QWeatherConfig(
            apiHost: Defaults[.qweatherAPIHost],
            apiKey: QWeatherCredentialStore.shared.apiKey
        )
    }

    var isConfigured: Bool {
        currentConfig.isConfigured
    }

    var savedLocations: [QWeatherSavedLocation] {
        let list = Defaults[.weatherSavedLocations]
        return list.isEmpty ? [.beijing] : list
    }

    var activeLocation: QWeatherSavedLocation {
        if Defaults[.weatherUseCurrentLocation], let gps = currentGPSLocation {
            return gps
        }
        let selectedID = Defaults[.weatherSelectedLocationID]
        return savedLocations.first(where: { $0.id == selectedID }) ?? savedLocations.first ?? .beijing
    }

    func updateCredentials(host: String, apiKey: String) {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        Defaults[.qweatherAPIHost] = normalizedHost
        QWeatherCredentialStore.shared.setAPIKey(apiKey)
        credentialsVersion &+= 1
        errorMessage = nil

        Task {
            await client.clearCache()
            if isConfigured {
                await refresh(force: true)
            } else {
                bundle = nil
            }
        }
    }

    func testConnection(host: String, apiKey: String) async -> QWeatherConnectionTestResult {
        let config = QWeatherConfig(apiHost: host, apiKey: apiKey)
        return await client.testConnection(config: config)
    }

    // MARK: - Location Management

    func selectLocation(_ location: QWeatherSavedLocation) {
        Defaults[.weatherUseCurrentLocation] = false
        Defaults[.weatherSelectedLocationID] = location.id
        if !Defaults[.weatherSavedLocations].contains(where: { $0.id == location.id }) {
            Defaults[.weatherSavedLocations].append(location)
        }
        Task { await refresh(force: false) }
    }

    func addLocation(_ location: QWeatherSavedLocation, select: Bool = true) {
        var list = Defaults[.weatherSavedLocations]
        if !list.contains(where: { $0.id == location.id }) {
            list.append(location)
            Defaults[.weatherSavedLocations] = list
        }
        if select {
            selectLocation(location)
        }
    }

    func removeLocation(id: String) {
        var list = Defaults[.weatherSavedLocations]
        list.removeAll { $0.id == id }
        if list.isEmpty {
            list = [.beijing]
        }
        Defaults[.weatherSavedLocations] = list
        if Defaults[.weatherSelectedLocationID] == id {
            Defaults[.weatherSelectedLocationID] = list[0].id
            if !Defaults[.weatherUseCurrentLocation] {
                Task { await refresh(force: false) }
            }
        }
    }

    func searchCities(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        guard isConfigured else {
            searchResults = []
            isSearching = false
            return
        }

        isSearching = true
        let config = currentConfig
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            do {
                let results = try await self.client.searchCities(config: config, query: trimmed, limit: 8)
                guard !Task.isCancelled else { return }
                self.searchResults = results
            } catch {
                if !(error is CancellationError) {
                    self.searchResults = []
                }
            }
            self.isSearching = false
        }
    }

    func clearSearch() {
        searchTask?.cancel()
        searchResults = []
        isSearching = false
    }

    func locateAndRefresh() {
        Defaults[.weatherUseCurrentLocation] = true
        Task { await refresh(force: true) }
    }

    // MARK: - Refresh

    func refreshIfNeeded() {
        guard Defaults[.enableWeatherFeature], isConfigured else { return }
        let ttl = max(600, Defaults[.weatherRefreshInterval])
        if let bundle,
           bundle.location.id == activeLocation.id,
           Date().timeIntervalSince(bundle.fetchedAt) < ttl {
            return
        }
        Task { await refresh(force: false) }
    }

    func refresh(force: Bool = false) async {
        fetchTask?.cancel()

        guard isConfigured else {
            isLoading = false
            errorMessage = nil
            return
        }

        let config = currentConfig
        let ttl = max(600, Defaults[.weatherRefreshInterval])

        isLoading = true
        errorMessage = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isLoading = false }

            var targetLocation = self.activeLocation

            if Defaults[.weatherUseCurrentLocation] {
                self.isLocating = true
                self.locationProvider.prepareAuthorization()
                if let clLocation = await self.locationProvider.currentLocation() {
                    let resolved = await self.client.reverseGeocode(
                        config: config,
                        lat: clLocation.coordinate.latitude,
                        lon: clLocation.coordinate.longitude
                    )
                    self.currentGPSLocation = resolved
                    targetLocation = resolved
                } else if self.currentGPSLocation == nil {
                    self.errorMessage = "无法获取当前定位，已使用默认城市 \(targetLocation.name)"
                }
                self.isLocating = false
            }

            guard !Task.isCancelled else { return }

            do {
                let fetched = try await self.client.fetchBundle(
                    config: config,
                    location: targetLocation,
                    cacheTTL: ttl,
                    force: force
                )
                guard !Task.isCancelled else { return }
                self.bundle = fetched
                if self.errorMessage?.hasPrefix("无法获取当前定位") != true {
                    self.errorMessage = nil
                }
            } catch is CancellationError {
                return
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
        fetchTask = task
        await task.value
    }

    private func observeDefaults() {
        Defaults.publisher(.weatherSelectedLocationID, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        Defaults.publisher(.weatherSavedLocations, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        Defaults.publisher(.weatherUseCurrentLocation, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }
}

// MARK: - CoreLocation Helper

@MainActor
private final class QWeatherLocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager
    private var pendingContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var lastLocation: CLLocation?
    private var timeoutTask: Task<Void, Never>?

    override init() {
        manager = CLLocationManager()
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func prepareAuthorization() {
        let status = CLLocationManager.authorizationStatus()
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func currentLocation() async -> CLLocation? {
        let status = CLLocationManager.authorizationStatus()
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            if let lastLocation, abs(lastLocation.timestamp.timeIntervalSinceNow) < 900 {
                return lastLocation
            }
            manager.requestLocation()
            return await withCheckedContinuation { continuation in
                self.pendingContinuations.append(continuation)
                self.scheduleTimeout()
            }
        default:
            return nil
        }
    }

    private func scheduleTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            self.flush(with: self.lastLocation)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.lastLocation = locations.last
            self.flush(with: self.lastLocation)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.flush(with: self.lastLocation)
        }
    }

    private func flush(with location: CLLocation?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard !pendingContinuations.isEmpty else { return }
        let continuations = pendingContinuations
        pendingContinuations.removeAll()
        continuations.forEach { $0.resume(returning: location) }
    }
}

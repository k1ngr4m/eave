/*
 * Eave (DynamicIsland)
 * QWeather (和风天气) data models, credential store, and API client.
 */

import Foundation
import Security
import SwiftUI
import Defaults

// MARK: - Saved Location

struct QWeatherSavedLocation: Codable, Equatable, Identifiable, Hashable, Defaults.Serializable, Sendable {
    let id: String
    let name: String
    let adm1: String
    let adm2: String
    let country: String
    let latitude: Double
    let longitude: Double
    let timezone: String?

    var sublabel: String {
        var parts: [String] = []
        for item in [country, adm1, adm2] {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != name, !parts.contains(trimmed) {
                parts.append(trimmed)
            }
        }
        return parts.joined(separator: " · ")
    }

    static let beijing = QWeatherSavedLocation(
        id: "101010100",
        name: "北京",
        adm1: "北京市",
        adm2: "北京",
        country: "中国",
        latitude: 39.9042,
        longitude: 116.4074,
        timezone: "Asia/Shanghai"
    )
}

enum WeatherTemperatureUnit: String, CaseIterable, Identifiable, Defaults.Serializable, Sendable {
    case celsius = "C"
    case fahrenheit = "F"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .celsius: return "°C"
        case .fahrenheit: return "°F"
        }
    }

    func convert(celsius: Double) -> Double {
        switch self {
        case .celsius: return celsius
        case .fahrenheit: return celsius * 9.0 / 5.0 + 32.0
        }
    }

    func format(celsius: Double, includeUnit: Bool = false) -> String {
        let val = Int(round(convert(celsius: celsius)))
        return includeUnit ? "\(val)\(symbol)" : "\(val)°"
    }
}

// MARK: - QWeather Configuration & Keychain Store

struct QWeatherConfig: Equatable, Sendable {
    let apiHost: String
    let apiKey: String

    var normalizedHost: String {
        QWeatherClient.normalizeHost(apiHost)
    }

    var isConfigured: Bool {
        !normalizedHost.isEmpty && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

final class QWeatherCredentialStore: @unchecked Sendable {
    static let shared = QWeatherCredentialStore()

    private static let service = "com.eave.app.QWeather"
    private static let account = "apiKey"

    private let lock = NSLock()
    private var cached: String?

    private init() {
        cached = Self.readFromKeychain()
    }

    var apiKey: String {
        lock.lock()
        defer { lock.unlock() }
        return cached ?? ""
    }

    func setAPIKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        cached = trimmed.isEmpty ? nil : trimmed
        lock.unlock()

        if trimmed.isEmpty {
            Self.deleteFromKeychain()
        } else {
            Self.writeToKeychain(trimmed)
        }
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func readFromKeychain() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        return value
    }

    @discardableResult
    private static func writeToKeychain(_ value: String) -> OSStatus {
        let data = Data(value.utf8)
        let update = [kSecValueData as String: data]

        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else { return status }

        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    @discardableResult
    private static func deleteFromKeychain() -> OSStatus {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }
}

// MARK: - Weather Domain Models

struct QWeatherNow: Equatable, Sendable {
    let sourceVersion: String
    let obsTime: String
    let temp: Double
    let feelsLike: Double
    let conditionText: String
    let conditionCode: String
    let humidity: Int
    let windDegree: Double
    let windDir: String
    let windSpeedKmh: Double
    let windScale: String
    let windGustKmh: Double?
    let precipMm: Double
    let pressureHpa: Double
    let visibilityKm: Double?
    let cloudCover: Int?
    let dewPoint: Double?
    let uvIndex: Double?
}

struct QWeatherHourlyPoint: Equatable, Identifiable, Sendable {
    var id: String { fxTime }
    let fxTime: String
    let temp: Double
    let feelsLike: Double?
    let conditionText: String
    let conditionCode: String
    let windDegree: Double
    let windDir: String
    let windScale: String
    let windSpeedKmh: Double
    let humidity: Int
    let pop: Int?
    let precipMm: Double
    let pressureHpa: Double
    let cloudCover: Int?
    let uvIndex: Double?

    var hourLabel: String {
        if let tIndex = fxTime.firstIndex(of: "T") {
            let afterT = fxTime[fxTime.index(after: tIndex)...]
            if afterT.count >= 5 {
                return String(afterT.prefix(5))
            }
        }
        return String(fxTime.suffix(5))
    }
}

struct QWeatherDailyPoint: Equatable, Identifiable, Sendable {
    var id: String { fxDate }
    let fxDate: String
    let tempMax: Double
    let tempMin: Double
    let textDay: String
    let iconDay: String
    let textNight: String
    let iconNight: String
    let windDirDay: String
    let windScaleDay: String
    let windSpeedDayKmh: Double?
    let humidity: Int?
    let precipMm: Double?
    let pop: Int?
    let pressureHpa: Double?
    let uvIndex: Double?
    let sunrise: String?
    let sunset: String?
    let moonPhase: String?
}

struct QWeatherMinutelyPoint: Equatable, Identifiable, Sendable {
    var id: String { fxTime }
    let fxTime: String
    let precip: Double
    let type: String
}

struct QWeatherMinutelyData: Equatable, Sendable {
    let updateTime: String
    let summary: String
    let minutely: [QWeatherMinutelyPoint]

    var hasPrecipitation: Bool {
        minutely.contains { $0.precip > 0.001 }
    }
}

struct QWeatherAlertItem: Equatable, Identifiable, Sendable {
    let id: String
    let senderName: String
    let issuedTime: String
    let eventName: String
    let eventCode: String
    let severity: String?
    let colorCode: String?
    let headline: String
    let description: String
    let instruction: String?
    let expireTime: String?
}

struct QWeatherAirPollutant: Equatable, Identifiable, Sendable {
    var id: String { code }
    let code: String
    let name: String
    let value: Double
    let unit: String
}

struct QWeatherAirIndex: Equatable, Identifiable, Sendable {
    var id: String { code }
    let code: String
    let name: String
    let aqi: Double
    let aqiDisplay: String
    let category: String
    let primaryPollutantName: String?
    let generalAdvice: String?
    let sensitiveAdvice: String?
    let colorRGB: (Double, Double, Double)?

    static func == (lhs: QWeatherAirIndex, rhs: QWeatherAirIndex) -> Bool {
        lhs.code == rhs.code &&
        lhs.name == rhs.name &&
        lhs.aqi == rhs.aqi &&
        lhs.aqiDisplay == rhs.aqiDisplay &&
        lhs.category == rhs.category &&
        lhs.primaryPollutantName == rhs.primaryPollutantName &&
        lhs.generalAdvice == rhs.generalAdvice &&
        lhs.sensitiveAdvice == rhs.sensitiveAdvice
    }
}

struct QWeatherAirQuality: Equatable, Sendable {
    let indexes: [QWeatherAirIndex]
    let pollutants: [QWeatherAirPollutant]

    var primaryIndex: QWeatherAirIndex? {
        indexes.first(where: { $0.code.lowercased() == "cn-mee" })
            ?? indexes.first(where: { $0.code.lowercased() == "qaqi" })
            ?? indexes.first
    }
}

struct QWeatherLifeIndex: Equatable, Identifiable, Sendable {
    var id: String { "\(date)-\(type)" }
    let date: String
    let type: String
    let name: String
    let level: String
    let category: String
    let text: String
}

struct QWeatherBundle: Equatable, Sendable {
    let location: QWeatherSavedLocation
    let now: QWeatherNow
    let hourly: [QWeatherHourlyPoint]
    let daily: [QWeatherDailyPoint]
    let minutely: QWeatherMinutelyData?
    let alerts: [QWeatherAlertItem]
    let airQuality: QWeatherAirQuality?
    let indices: [QWeatherLifeIndex]
    let fetchedAt: Date
}

struct QWeatherConnectionTestResult: Equatable, Sendable {
    let ok: Bool
    let authMode: String
    let message: String
    let sampleCity: String?
}

// MARK: - QWeather Icon & Color Mapping

enum QWeatherVisualMapper {
    static func isNightCode(_ code: String?) -> Bool {
        guard let n = Int(code ?? "100") else { return false }
        return (150...153).contains(n) || n == 350 || n == 351 || n == 456 || n == 457
    }

    static func sfSymbol(for code: String?) -> String {
        guard let n = Int(code ?? "100") else { return "cloud.sun.fill" }
        switch n {
        case 100: return "sun.max.fill"
        case 150: return "moon.stars.fill"
        case 101, 102, 103: return "cloud.sun.fill"
        case 151, 152, 153: return "cloud.moon.fill"
        case 104: return "cloud.fill"
        case 300, 301: return "cloud.sun.rain.fill"
        case 350, 351: return "cloud.moon.rain.fill"
        case 302, 303, 304: return "cloud.bolt.rain.fill"
        case 305, 309, 314, 399: return "cloud.drizzle.fill"
        case 306, 315: return "cloud.rain.fill"
        case 307, 308, 310, 311, 312, 316, 317, 318: return "cloud.heavyrain.fill"
        case 313: return "cloud.sleet.fill"
        case 404, 405, 406, 456: return "cloud.sleet.fill"
        case 400...410, 457, 499: return "cloud.snow.fill"
        case 500, 501, 509, 510, 514, 515: return "cloud.fog.fill"
        case 502, 511, 512, 513: return "sun.haze.fill"
        case 503, 504, 507, 508: return "sun.dust.fill"
        default: return "cloud.sun.fill"
        }
    }

    static func accentColor(for code: String?) -> Color {
        guard let n = Int(code ?? "100") else { return .cyan }
        switch n {
        case 100: return Color(red: 1.0, green: 0.78, blue: 0.28)
        case 150: return Color(red: 0.56, green: 0.68, blue: 1.0)
        case 101, 102, 103: return Color(red: 0.45, green: 0.78, blue: 1.0)
        case 151, 152, 153: return Color(red: 0.48, green: 0.60, blue: 0.92)
        case 104: return Color(red: 0.62, green: 0.70, blue: 0.80)
        case 302, 303, 304: return Color(red: 0.74, green: 0.54, blue: 1.0)
        case 300...399: return Color(red: 0.28, green: 0.68, blue: 1.0)
        case 400...499: return Color(red: 0.76, green: 0.90, blue: 1.0)
        case 500...515: return Color(red: 0.86, green: 0.74, blue: 0.52)
        default: return .cyan
        }
    }

    static func alertColor(for colorCode: String?) -> Color {
        switch (colorCode ?? "").lowercased() {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "blue": return .blue
        case "green": return .green
        default: return .orange
        }
    }

    static func aqiColor(for index: QWeatherAirIndex) -> Color {
        if let rgb = index.colorRGB {
            return Color(red: rgb.0 / 255.0, green: rgb.1 / 255.0, blue: rgb.2 / 255.0)
        }
        switch index.aqi {
        case ..<51: return Color(red: 0.20, green: 0.82, blue: 0.52)
        case 51..<101: return Color(red: 0.96, green: 0.78, blue: 0.24)
        case 101..<151: return Color(red: 0.98, green: 0.56, blue: 0.22)
        case 151..<201: return Color(red: 0.95, green: 0.30, blue: 0.30)
        case 201..<301: return Color(red: 0.68, green: 0.34, blue: 0.86)
        default: return Color(red: 0.58, green: 0.14, blue: 0.26)
        }
    }

    static func indexSymbol(for type: String) -> String {
        switch type {
        case "1": return "figure.run"            // 运动
        case "2": return "car.fill"              // 洗车
        case "3": return "tshirt.fill"           // 穿衣
        case "4": return "fish.fill"             // 钓鱼
        case "5": return "sun.max.trianglebadge.exclamationmark" // 紫外线
        case "6": return "airplane"              // 旅游
        case "7": return "allergens"             // 过敏
        case "8": return "heart.fill"            // 舒适度
        case "9": return "cross.case.fill"       // 感冒
        case "10": return "aqi.medium"           // 空气污染扩散
        case "11": return "snowflake"            // 空调
        case "12": return "sunglasses.fill"      // 太阳镜
        case "13": return "sparkles"             // 化妆
        case "14": return "hanger"               // 晾晒
        case "15": return "road.lanes"           // 交通
        case "16": return "shield.lefthalf.filled" // 防晒
        default: return "info.circle.fill"
        }
    }
}

// MARK: - QWeather Error

enum QWeatherError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidURL
    case httpError(status: Int, message: String)
    case apiError(code: String, message: String)
    case emptyData
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "请先配置和风天气专属 API Host 与 API Key / JWT"
        case .invalidURL:
            return "和风天气 API Host 格式无效"
        case .httpError(_, let message):
            return message
        case .apiError(_, let message):
            return message
        case .emptyData:
            return "当前位置暂无和风天气数据"
        case .network(let detail):
            return detail
        }
    }

    var isAuthOrQuotaError: Bool {
        switch self {
        case .httpError(let status, _):
            return status == 401 || status == 402
        case .apiError(let code, _):
            return code == "401" || code == "402"
        default:
            return false
        }
    }
}

// MARK: - QWeather API Client

actor QWeatherClient {
    static let shared = QWeatherClient()

    private let session: URLSession
    private var bundleCache: [String: (bundle: QWeatherBundle, cachedAt: Date)] = [:]

    static let errorMessages: [String: String] = [
        "204": "当前位置暂无该类气象数据",
        "400": "请求参数错误（请检查坐标格式或参数）",
        "401": "身份认证失败（API Key / JWT 无效或已过期）",
        "402": "免费或订阅请求次数已达上限",
        "403": "无访问权限（请检查控制台项目订阅权限或专属 API Host）",
        "404": "查询的数据或地区不存在",
        "429": "请求过于频繁，超过 QPM 限制",
        "500": "和风气象服务端临时异常"
    ]

    private static let compassZhMap: [String: String] = [
        "n": "北风", "nne": "北偏东风", "ne": "东北风", "ene": "东偏北风",
        "e": "东风", "ese": "东偏南风", "se": "东南风", "sse": "南偏东风",
        "s": "南风", "ssw": "南偏西风", "sw": "西南风", "wsw": "西偏南风",
        "w": "西风", "wnw": "西偏北风", "nw": "西北风", "nnw": "北偏西风"
    ]

    private static let moonPhaseZhMap: [String: String] = [
        "new-moon": "新月",
        "waxing-crescent": "峨眉月",
        "first-quarter": "上弦月",
        "waxing-gibbous": "盈凸月",
        "full-moon": "满月",
        "waning-gibbous": "亏凸月",
        "last-quarter": "下弦月",
        "waning-crescent": "残月"
    ]

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Static Helpers

    nonisolated static func normalizeHost(_ rawHost: String) -> String {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    nonisolated static func isJWTCredential(_ credential: String) -> Bool {
        let trimmed = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("bearer ") {
            return true
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    nonisolated static func authHeaders(for apiKey: String) -> [String: String] {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if isJWTCredential(trimmed) {
            let token: String
            if trimmed.lowercased().hasPrefix("bearer ") {
                token = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                token = trimmed
            }
            return ["Authorization": "Bearer \(token)"]
        }
        return ["X-QW-Api-Key": trimmed]
    }

    /// QWeather enforces at most 2 decimal places for lat/lon coordinates.
    nonisolated static func formatCoord(_ value: Double) -> String {
        let rounded = (value * 100.0).rounded() / 100.0
        if rounded == 0 { return "0" }
        var str = String(format: "%.2f", rounded)
        if str.contains(".") {
            while str.hasSuffix("0") { str.removeLast() }
            if str.hasSuffix(".") { str.removeLast() }
        }
        return str
    }

    nonisolated static func formatLonLat(lon: Double, lat: Double) -> String {
        "\(formatCoord(lon)),\(formatCoord(lat))"
    }

    nonisolated static func compassToZh(_ compass: String?, degree: Double?) -> String {
        if let compass {
            let key = compass.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let mapped = compassZhMap[key] {
                return mapped
            }
        }
        if let degree, !degree.isNaN {
            let dirs = ["北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"]
            let normalized = ((degree.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
            let idx = Int((normalized / 45.0).rounded()) % 8
            return dirs[idx]
        }
        return "微风"
    }

    nonisolated static func speedToKmh(_ value: Double?, unit: String?) -> Double {
        guard let value, !value.isNaN else { return 0 }
        let kmh = (unit?.lowercased() == "m/s") ? value * 3.6 : value
        return (kmh * 10.0).rounded() / 10.0
    }

    nonisolated static func ratioToPercent(_ value: Double?) -> Int? {
        guard let value, !value.isNaN else { return nil }
        return value <= 1.0 ? Int((value * 100.0).rounded()) : Int(value.rounded())
    }

    func clearCache() {
        bundleCache.removeAll()
    }

    // MARK: - Core JSON Request

    private func fetchJSON(config: QWeatherConfig, pathWithQuery: String) async throws -> [String: Any] {
        let base = config.normalizedHost
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !key.isEmpty else {
            throw QWeatherError.notConfigured
        }

        let normalizedPath = pathWithQuery.hasPrefix("/") ? pathWithQuery : "/\(pathWithQuery)"
        guard let url = URL(string: base + normalizedPath) else {
            throw QWeatherError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        for (header, value) in Self.authHeaders(for: key) {
            request.setValue(value, forHTTPHeaderField: header)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                throw CancellationError()
            }
            throw QWeatherError.network("网络请求失败，请确认 API Host 域名正确且网络可访问")
        }

        guard let http = response as? HTTPURLResponse else {
            throw QWeatherError.network("和风服务返回了无效响应")
        }

        let jsonObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        if !(200..<300).contains(http.statusCode) {
            let statusStr = String(http.statusCode)
            let errObj = jsonObject?["error"] as? [String: Any]
            let detail = (errObj?["detail"] as? String)
                ?? (errObj?["title"] as? String)
                ?? Self.errorMessages[statusStr]
                ?? "HTTP \(http.statusCode) 请求失败"
            throw QWeatherError.httpError(status: http.statusCode, message: detail)
        }

        if let code = jsonObject?["code"] as? String, code != "200" {
            if code == "204" {
                return jsonObject ?? ["code": "204"]
            }
            let message = Self.errorMessages[code] ?? "和风接口返回状态码 \(code)"
            throw QWeatherError.apiError(code: code, message: message)
        }

        return jsonObject ?? [:]
    }

    // MARK: - 1. GeoAPI

    func searchCities(config: QWeatherConfig, query: String, limit: Int = 8) async throws -> [QWeatherSavedLocation] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        let json = try await fetchJSON(
            config: config,
            pathWithQuery: "/geo/v2/city/lookup?location=\(encoded)&lang=zh&number=\(limit)"
        )
        return Self.parseGeoLocations(from: json)
    }

    func reverseGeocode(config: QWeatherConfig, lat: Double, lon: Double) async -> QWeatherSavedLocation {
        let locParam = Self.formatLonLat(lon: lon, lat: lat)
        let encoded = locParam.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? locParam
        if let json = try? await fetchJSON(
            config: config,
            pathWithQuery: "/geo/v2/city/lookup?location=\(encoded)&lang=zh&number=1"
        ), let first = Self.parseGeoLocations(from: json).first {
            return QWeatherSavedLocation(
                id: first.id,
                name: first.name,
                adm1: first.adm1,
                adm2: first.adm2,
                country: first.country,
                latitude: lat,
                longitude: lon,
                timezone: first.timezone
            )
        }
        return QWeatherSavedLocation(
            id: "coord-\(Self.formatCoord(lat))-\(Self.formatCoord(lon))",
            name: "当前位置",
            adm1: "",
            adm2: "\(Self.formatCoord(lat))°, \(Self.formatCoord(lon))°",
            country: "",
            latitude: lat,
            longitude: lon,
            timezone: nil
        )
    }

    nonisolated static func parseGeoLocations(from json: [String: Any]) -> [QWeatherSavedLocation] {
        guard let list = json["location"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String,
                  let latStr = item["lat"] as? String, let lat = Double(latStr),
                  let lonStr = item["lon"] as? String, let lon = Double(lonStr)
            else { return nil }
            return QWeatherSavedLocation(
                id: id,
                name: name,
                adm1: item["adm1"] as? String ?? "",
                adm2: item["adm2"] as? String ?? "",
                country: item["country"] as? String ?? "",
                latitude: lat,
                longitude: lon,
                timezone: item["tz"] as? String
            )
        }
    }

    // MARK: - 2. Current Weather (v1 primary, v7 fallback)

    func fetchNow(config: QWeatherConfig, lat: Double, lon: Double) async throws -> QWeatherNow {
        let lat2 = Self.formatCoord(lat)
        let lon2 = Self.formatCoord(lon)

        do {
            let v1 = try await fetchJSON(
                config: config,
                pathWithQuery: "/weather/v1/current/\(lat2)/\(lon2)?localTime=true&lang=zh"
            )
            if let parsed = Self.parseNowV1(v1) {
                return parsed
            }
        } catch let err as QWeatherError where err.isAuthOrQuotaError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fall back to v7
        }

        let locParam = "\(lon2),\(lat2)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "\(lon2),\(lat2)"
        let v7 = try await fetchJSON(
            config: config,
            pathWithQuery: "/v7/weather/now?location=\(locParam)&lang=zh"
        )
        guard let parsed = Self.parseNowV7(v7) else {
            throw QWeatherError.emptyData
        }
        return parsed
    }

    nonisolated static func parseNowV1(_ json: [String: Any]) -> QWeatherNow? {
        guard let tempObj = json["temperature"] as? [String: Any],
              let tempVal = doubleValue(tempObj["value"])
        else { return nil }

        let feelsObj = json["feelsLike"] as? [String: Any]
        let feelsVal = doubleValue(feelsObj?["value"]) ?? tempVal
        let condition = json["condition"] as? [String: Any]
        let wind = json["wind"] as? [String: Any]
        let windDirObj = wind?["direction"] as? [String: Any]
        let windSpeedObj = wind?["speed"] as? [String: Any]
        let windGustObj = json["windGust"] as? [String: Any]
        let precipObj = (json["precipitation"] as? [String: Any])?["amount"] as? [String: Any]
        let pressureObj = json["pressure"] as? [String: Any]
        let visObj = json["visibility"] as? [String: Any]
        let dewObj = json["dewPoint"] as? [String: Any]

        let visKm: Double? = {
            guard let raw = doubleValue(visObj?["value"]) else { return nil }
            if (visObj?["unit"] as? String)?.lowercased() == "km" { return raw }
            return (raw / 100.0).rounded() / 10.0
        }()

        let windScaleText: String = {
            if let s = stringValue(wind?["scale"]), !s.isEmpty {
                return s.hasSuffix("级") ? s : "\(s)级"
            }
            return "--"
        }()

        let windDegree = doubleValue(windDirObj?["degree"]) ?? 0

        return QWeatherNow(
            sourceVersion: "v1",
            obsTime: json["validTime"] as? String ?? "",
            temp: (tempVal * 10).rounded() / 10,
            feelsLike: (feelsVal * 10).rounded() / 10,
            conditionText: condition?["text"] as? String ?? "--",
            conditionCode: stringValue(condition?["code"]) ?? "100",
            humidity: ratioToPercent(doubleValue(json["humidity"])) ?? 0,
            windDegree: windDegree,
            windDir: compassToZh(windDirObj?["compass"] as? String, degree: windDegree),
            windSpeedKmh: speedToKmh(doubleValue(windSpeedObj?["value"]), unit: windSpeedObj?["unit"] as? String),
            windScale: windScaleText,
            windGustKmh: doubleValue(windGustObj?["value"]).map { speedToKmh($0, unit: windGustObj?["unit"] as? String) },
            precipMm: doubleValue(precipObj?["value"]) ?? 0,
            pressureHpa: doubleValue(pressureObj?["value"]) ?? 1013,
            visibilityKm: visKm,
            cloudCover: ratioToPercent(doubleValue(json["cloudCover"])),
            dewPoint: doubleValue(dewObj?["value"]).map { ($0 * 10).rounded() / 10 },
            uvIndex: doubleValue(json["uvIndex"])
        )
    }

    nonisolated static func parseNowV7(_ json: [String: Any]) -> QWeatherNow? {
        guard let n = json["now"] as? [String: Any],
              let temp = doubleValue(n["temp"])
        else { return nil }
        let scaleRaw = stringValue(n["windScale"]) ?? ""
        return QWeatherNow(
            sourceVersion: "v7",
            obsTime: n["obsTime"] as? String ?? "",
            temp: temp,
            feelsLike: doubleValue(n["feelsLike"]) ?? temp,
            conditionText: n["text"] as? String ?? "--",
            conditionCode: stringValue(n["icon"]) ?? "100",
            humidity: Int((doubleValue(n["humidity"]) ?? 0).rounded()),
            windDegree: doubleValue(n["wind360"]) ?? 0,
            windDir: n["windDir"] as? String ?? "微风",
            windSpeedKmh: doubleValue(n["windSpeed"]) ?? 0,
            windScale: scaleRaw.isEmpty ? "--" : (scaleRaw.hasSuffix("级") ? scaleRaw : "\(scaleRaw)级"),
            windGustKmh: nil,
            precipMm: doubleValue(n["precip"]) ?? 0,
            pressureHpa: doubleValue(n["pressure"]) ?? 1013,
            visibilityKm: doubleValue(n["vis"]),
            cloudCover: doubleValue(n["cloud"]).map { Int($0.rounded()) },
            dewPoint: doubleValue(n["dew"]),
            uvIndex: nil
        )
    }

    // MARK: - 3. Hourly Forecast (v1 primary, v7 fallback)

    func fetchHourly(config: QWeatherConfig, lat: Double, lon: Double, hours: Int = 24) async throws -> [QWeatherHourlyPoint] {
        let lat2 = Self.formatCoord(lat)
        let lon2 = Self.formatCoord(lon)

        do {
            let v1 = try await fetchJSON(
                config: config,
                pathWithQuery: "/weather/v1/hourly/\(lat2)/\(lon2)?hours=\(hours)&localTime=true&lang=zh"
            )
            let list = Self.parseHourlyV1(v1)
            if !list.isEmpty { return list }
        } catch let err as QWeatherError where err.isAuthOrQuotaError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fall back to v7
        }

        let locParam = "\(lon2),\(lat2)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "\(lon2),\(lat2)"
        let v7 = try await fetchJSON(
            config: config,
            pathWithQuery: "/v7/weather/24h?location=\(locParam)&lang=zh"
        )
        return Self.parseHourlyV7(v7)
    }

    nonisolated static func parseHourlyV1(_ json: [String: Any]) -> [QWeatherHourlyPoint] {
        guard let hours = json["hours"] as? [[String: Any]] else { return [] }
        return hours.compactMap { h in
            guard let fxTime = h["forecastTime"] as? String else { return nil }
            let temp = doubleValue((h["temperature"] as? [String: Any])?["value"]) ?? 0
            let feels = doubleValue((h["feelsLike"] as? [String: Any])?["value"])
            let cond = h["condition"] as? [String: Any]
            let wind = h["wind"] as? [String: Any]
            let windDirObj = wind?["direction"] as? [String: Any]
            let windSpeedObj = wind?["speed"] as? [String: Any]
            let precip = h["precipitation"] as? [String: Any]
            let precipAmt = (precip?["amount"] as? [String: Any])?["value"]
            let pressure = (h["pressure"] as? [String: Any])?["value"]
            let degree = doubleValue(windDirObj?["degree"]) ?? 0
            let scaleRaw = stringValue(wind?["scale"]) ?? ""
            return QWeatherHourlyPoint(
                fxTime: fxTime,
                temp: (temp * 10).rounded() / 10,
                feelsLike: feels.map { ($0 * 10).rounded() / 10 },
                conditionText: cond?["text"] as? String ?? "--",
                conditionCode: stringValue(cond?["code"]) ?? "100",
                windDegree: degree,
                windDir: compassToZh(windDirObj?["compass"] as? String, degree: degree),
                windScale: scaleRaw.isEmpty ? "--" : (scaleRaw.hasSuffix("级") ? scaleRaw : "\(scaleRaw)级"),
                windSpeedKmh: speedToKmh(doubleValue(windSpeedObj?["value"]), unit: windSpeedObj?["unit"] as? String),
                humidity: ratioToPercent(doubleValue(h["humidity"])) ?? 0,
                pop: ratioToPercent(doubleValue(precip?["probability"])),
                precipMm: doubleValue(precipAmt) ?? 0,
                pressureHpa: doubleValue(pressure) ?? 1013,
                cloudCover: ratioToPercent(doubleValue(h["cloudCover"])),
                uvIndex: doubleValue(h["uvIndex"])
            )
        }
    }

    nonisolated static func parseHourlyV7(_ json: [String: Any]) -> [QWeatherHourlyPoint] {
        guard let hourly = json["hourly"] as? [[String: Any]] else { return [] }
        return hourly.compactMap { h in
            guard let fxTime = h["fxTime"] as? String else { return nil }
            let scaleRaw = stringValue(h["windScale"]) ?? ""
            return QWeatherHourlyPoint(
                fxTime: fxTime,
                temp: doubleValue(h["temp"]) ?? 0,
                feelsLike: nil,
                conditionText: h["text"] as? String ?? "--",
                conditionCode: stringValue(h["icon"]) ?? "100",
                windDegree: doubleValue(h["wind360"]) ?? 0,
                windDir: h["windDir"] as? String ?? "微风",
                windScale: scaleRaw.isEmpty ? "--" : (scaleRaw.hasSuffix("级") ? scaleRaw : "\(scaleRaw)级"),
                windSpeedKmh: doubleValue(h["windSpeed"]) ?? 0,
                humidity: Int((doubleValue(h["humidity"]) ?? 0).rounded()),
                pop: doubleValue(h["pop"]).map { Int($0.rounded()) },
                precipMm: doubleValue(h["precip"]) ?? 0,
                pressureHpa: doubleValue(h["pressure"]) ?? 1013,
                cloudCover: doubleValue(h["cloud"]).map { Int($0.rounded()) },
                uvIndex: nil
            )
        }
    }

    // MARK: - 4. Daily Forecast (v1 primary, v7 fallback)

    func fetchDaily(config: QWeatherConfig, lat: Double, lon: Double, days: Int = 7) async throws -> [QWeatherDailyPoint] {
        let lat2 = Self.formatCoord(lat)
        let lon2 = Self.formatCoord(lon)

        do {
            let v1 = try await fetchJSON(
                config: config,
                pathWithQuery: "/weather/v1/daily/\(lat2)/\(lon2)?days=\(days)&localTime=true&lang=zh"
            )
            let list = Self.parseDailyV1(v1)
            if !list.isEmpty { return list }
        } catch let err as QWeatherError where err.isAuthOrQuotaError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fall back to v7
        }

        let locParam = "\(lon2),\(lat2)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "\(lon2),\(lat2)"
        let v7 = try await fetchJSON(
            config: config,
            pathWithQuery: "/v7/weather/7d?location=\(locParam)&lang=zh"
        )
        return Self.parseDailyV7(v7)
    }

    nonisolated static func parseDailyV1(_ json: [String: Any]) -> [QWeatherDailyPoint] {
        guard let days = json["days"] as? [[String: Any]] else { return [] }
        return days.compactMap { d in
            guard let start = d["forecastStartTime"] as? String, start.count >= 10 else { return nil }
            let fxDate = String(start.prefix(10))
            let astro = d["astro"] as? [String: Any]
            let daytime = d["daytime"] as? [String: Any]
            let nighttime = d["nighttime"] as? [String: Any]
            let dayCond = daytime?["condition"] as? [String: Any]
            let nightCond = nighttime?["condition"] as? [String: Any]
            let wind = daytime?["wind"] as? [String: Any]
            let windDirObj = wind?["direction"] as? [String: Any]
            let windSpeedObj = wind?["speed"] as? [String: Any]
            let precip = daytime?["precipitation"] as? [String: Any]
            let precipAmt = (precip?["amount"] as? [String: Any])?["value"]
            let scaleRaw = stringValue(wind?["scale"]) ?? ""
            let moonRaw = (astro?["moonPhase"] as? String)?.lowercased()
            let moonZh = moonRaw.flatMap { moonPhaseZhMap[$0] } ?? (astro?["moonPhase"] as? String)

            return QWeatherDailyPoint(
                fxDate: fxDate,
                tempMax: ((doubleValue((d["temperatureMax"] as? [String: Any])?["value"]) ?? 0) * 10).rounded() / 10,
                tempMin: ((doubleValue((d["temperatureMin"] as? [String: Any])?["value"]) ?? 0) * 10).rounded() / 10,
                textDay: dayCond?["text"] as? String ?? "--",
                iconDay: stringValue(dayCond?["code"]) ?? "100",
                textNight: nightCond?["text"] as? String ?? (dayCond?["text"] as? String ?? "--"),
                iconNight: stringValue(nightCond?["code"]) ?? (stringValue(dayCond?["code"]) ?? "150"),
                windDirDay: compassToZh(windDirObj?["compass"] as? String, degree: doubleValue(windDirObj?["degree"])),
                windScaleDay: scaleRaw.isEmpty ? "--" : (scaleRaw.hasSuffix("级") ? scaleRaw : "\(scaleRaw)级"),
                windSpeedDayKmh: doubleValue(windSpeedObj?["value"]).map { speedToKmh($0, unit: windSpeedObj?["unit"] as? String) },
                humidity: ratioToPercent(doubleValue(daytime?["humidity"])),
                precipMm: doubleValue(precipAmt),
                pop: ratioToPercent(doubleValue(precip?["probability"])),
                pressureHpa: nil,
                uvIndex: doubleValue(d["uvIndexMax"]),
                sunrise: extractHHMM(astro?["sunrise"] as? String),
                sunset: extractHHMM(astro?["sunset"] as? String),
                moonPhase: moonZh
            )
        }
    }

    nonisolated static func parseDailyV7(_ json: [String: Any]) -> [QWeatherDailyPoint] {
        guard let daily = json["daily"] as? [[String: Any]] else { return [] }
        return daily.compactMap { d in
            guard let fxDate = d["fxDate"] as? String else { return nil }
            let scaleRaw = stringValue(d["windScaleDay"]) ?? ""
            return QWeatherDailyPoint(
                fxDate: fxDate,
                tempMax: doubleValue(d["tempMax"]) ?? 0,
                tempMin: doubleValue(d["tempMin"]) ?? 0,
                textDay: d["textDay"] as? String ?? "--",
                iconDay: stringValue(d["iconDay"]) ?? "100",
                textNight: d["textNight"] as? String ?? "--",
                iconNight: stringValue(d["iconNight"]) ?? "150",
                windDirDay: d["windDirDay"] as? String ?? "微风",
                windScaleDay: scaleRaw.isEmpty ? "--" : (scaleRaw.hasSuffix("级") ? scaleRaw : "\(scaleRaw)级"),
                windSpeedDayKmh: doubleValue(d["windSpeedDay"]),
                humidity: doubleValue(d["humidity"]).map { Int($0.rounded()) },
                precipMm: doubleValue(d["precip"]),
                pop: nil,
                pressureHpa: doubleValue(d["pressure"]),
                uvIndex: doubleValue(d["uvIndex"]),
                sunrise: d["sunrise"] as? String,
                sunset: d["sunset"] as? String,
                moonPhase: d["moonPhase"] as? String
            )
        }
    }

    // MARK: - 5. Minutely Precipitation (/v7/minutely/5m)

    func fetchMinutely(config: QWeatherConfig, lat: Double, lon: Double) async -> QWeatherMinutelyData? {
        let locParam = Self.formatLonLat(lon: lon, lat: lat)
        let encoded = locParam.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? locParam
        guard let json = try? await fetchJSON(
            config: config,
            pathWithQuery: "/v7/minutely/5m?location=\(encoded)&lang=zh"
        ) else { return nil }

        if (json["code"] as? String) == "204" { return nil }
        guard let rawList = json["minutely"] as? [[String: Any]], !rawList.isEmpty else { return nil }

        let points = rawList.compactMap { item -> QWeatherMinutelyPoint? in
            guard let fxTime = item["fxTime"] as? String else { return nil }
            return QWeatherMinutelyPoint(
                fxTime: fxTime,
                precip: Self.doubleValue(item["precip"]) ?? 0,
                type: item["type"] as? String ?? "rain"
            )
        }
        guard !points.isEmpty else { return nil }
        return QWeatherMinutelyData(
            updateTime: json["updateTime"] as? String ?? "",
            summary: json["summary"] as? String ?? "未来 2 小时分钟级降水预报",
            minutely: points
        )
    }

    // MARK: - 6. Weather Alerts (/weatheralert/v1/current/{lat}/{lon})

    func fetchAlerts(config: QWeatherConfig, lat: Double, lon: Double) async -> [QWeatherAlertItem] {
        let lat2 = Self.formatCoord(lat)
        let lon2 = Self.formatCoord(lon)
        guard let json = try? await fetchJSON(
            config: config,
            pathWithQuery: "/weatheralert/v1/current/\(lat2)/\(lon2)?localTime=true&lang=zh"
        ) else { return [] }

        guard let rawAlerts = json["alerts"] as? [[String: Any]] else { return [] }
        return rawAlerts.compactMap { item in
            guard let id = item["id"] as? String,
                  let headline = item["headline"] as? String
            else { return nil }
            let eventType = item["eventType"] as? [String: Any]
            let color = item["color"] as? [String: Any]
            return QWeatherAlertItem(
                id: id,
                senderName: item["senderName"] as? String ?? "",
                issuedTime: item["issuedTime"] as? String ?? "",
                eventName: eventType?["name"] as? String ?? "气象预警",
                eventCode: Self.stringValue(eventType?["code"]) ?? "",
                severity: item["severity"] as? String,
                colorCode: color?["code"] as? String,
                headline: headline,
                description: item["description"] as? String ?? "",
                instruction: item["instruction"] as? String,
                expireTime: item["expireTime"] as? String
            )
        }
    }

    // MARK: - 7. Air Quality v1 (/airquality/v1/current/{lat}/{lon})

    func fetchAirQuality(config: QWeatherConfig, lat: Double, lon: Double) async -> QWeatherAirQuality? {
        let lat2 = Self.formatCoord(lat)
        let lon2 = Self.formatCoord(lon)
        guard let json = try? await fetchJSON(
            config: config,
            pathWithQuery: "/airquality/v1/current/\(lat2)/\(lon2)?lang=zh"
        ) else { return nil }

        return Self.parseAirQuality(json)
    }

    nonisolated static func parseAirQuality(_ json: [String: Any]) -> QWeatherAirQuality? {
        let rawIndexes = json["indexes"] as? [[String: Any]] ?? []
        let rawPollutants = json["pollutants"] as? [[String: Any]] ?? []

        let indexes: [QWeatherAirIndex] = rawIndexes.compactMap { idx in
            guard let code = idx["code"] as? String,
                  let aqi = doubleValue(idx["aqi"])
            else { return nil }
            let primary = idx["primaryPollutant"] as? [String: Any]
            let health = idx["health"] as? [String: Any]
            let advice = health?["advice"] as? [String: Any]
            let color = idx["color"] as? [String: Any]
            let rgb: (Double, Double, Double)? = {
                guard let r = doubleValue(color?["red"]),
                      let g = doubleValue(color?["green"]),
                      let b = doubleValue(color?["blue"])
                else { return nil }
                return (r, g, b)
            }()
            return QWeatherAirIndex(
                code: code,
                name: idx["name"] as? String ?? code,
                aqi: aqi,
                aqiDisplay: stringValue(idx["aqiDisplay"]) ?? "\(Int(aqi.rounded()))",
                category: idx["category"] as? String ?? "--",
                primaryPollutantName: primary?["name"] as? String,
                generalAdvice: advice?["generalPopulation"] as? String,
                sensitiveAdvice: advice?["sensitivePopulation"] as? String,
                colorRGB: rgb
            )
        }

        let pollutants: [QWeatherAirPollutant] = rawPollutants.compactMap { p in
            guard let code = p["code"] as? String,
                  let conc = p["concentration"] as? [String: Any],
                  let value = doubleValue(conc["value"])
            else { return nil }
            return QWeatherAirPollutant(
                code: code,
                name: p["name"] as? String ?? code.uppercased(),
                value: value,
                unit: conc["unit"] as? String ?? "μg/m³"
            )
        }

        guard !indexes.isEmpty || !pollutants.isEmpty else { return nil }
        return QWeatherAirQuality(indexes: indexes, pollutants: pollutants)
    }

    // MARK: - 8. Life Indices (/v7/indices/1d)

    func fetchIndices(config: QWeatherConfig, lat: Double, lon: Double) async -> [QWeatherLifeIndex] {
        let locParam = Self.formatLonLat(lon: lon, lat: lat)
        let encoded = locParam.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? locParam
        guard let json = try? await fetchJSON(
            config: config,
            pathWithQuery: "/v7/indices/1d?type=0&location=\(encoded)&lang=zh"
        ) else { return [] }

        guard let daily = json["daily"] as? [[String: Any]] else { return [] }
        return daily.compactMap { item in
            guard let type = Self.stringValue(item["type"]),
                  let name = item["name"] as? String
            else { return nil }
            return QWeatherLifeIndex(
                date: item["date"] as? String ?? "",
                type: type,
                name: name,
                level: Self.stringValue(item["level"]) ?? "",
                category: item["category"] as? String ?? "--",
                text: item["text"] as? String ?? ""
            )
        }
    }

    // MARK: - 9. Full Bundle Fetch (with Cache)

    func fetchBundle(
        config: QWeatherConfig,
        location: QWeatherSavedLocation,
        cacheTTL: TimeInterval = 600,
        force: Bool = false
    ) async throws -> QWeatherBundle {
        let cacheKey = "\(config.normalizedHost):\(Self.formatCoord(location.latitude)),\(Self.formatCoord(location.longitude))"
        if !force, let hit = bundleCache[cacheKey], Date().timeIntervalSince(hit.cachedAt) < cacheTTL {
            return hit.bundle
        }

        let lat = location.latitude
        let lon = location.longitude

        async let nowTask = fetchNow(config: config, lat: lat, lon: lon)
        async let hourlyTask = fetchHourly(config: config, lat: lat, lon: lon, hours: 24)
        async let dailyTask = fetchDaily(config: config, lat: lat, lon: lon, days: 7)
        async let minutelyTask = fetchMinutely(config: config, lat: lat, lon: lon)
        async let alertsTask = fetchAlerts(config: config, lat: lat, lon: lon)
        async let airTask = fetchAirQuality(config: config, lat: lat, lon: lon)
        async let indicesTask = fetchIndices(config: config, lat: lat, lon: lon)

        let now = try await nowTask
        let hourly = (try? await hourlyTask) ?? []
        let daily = (try? await dailyTask) ?? []
        let minutely = await minutelyTask
        let alerts = await alertsTask
        let air = await airTask
        let indices = await indicesTask

        let bundle = QWeatherBundle(
            location: location,
            now: now,
            hourly: hourly,
            daily: daily,
            minutely: minutely,
            alerts: alerts,
            airQuality: air,
            indices: indices,
            fetchedAt: Date()
        )
        bundleCache[cacheKey] = (bundle, Date())
        return bundle
    }

    // MARK: - 10. Connection Self-Test

    func testConnection(config: QWeatherConfig) async -> QWeatherConnectionTestResult {
        let authMode = Self.isJWTCredential(config.apiKey) ? "JWT" : "API Key"
        guard !config.normalizedHost.isEmpty else {
            return QWeatherConnectionTestResult(
                ok: false,
                authMode: authMode,
                message: "请填写和风控制台分配的专属 API Host（如 xxx.re.qweatherapi.com）",
                sampleCity: nil
            )
        }
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return QWeatherConnectionTestResult(
                ok: false,
                authMode: authMode,
                message: "请填写 API Key 或 Ed25519 JWT 凭据",
                sampleCity: nil
            )
        }

        do {
            let cities = try await searchCities(config: config, query: "116.41,39.92", limit: 1)
            if let first = cities.first {
                let sample = "\(first.name) (#\(first.id))"
                return QWeatherConnectionTestResult(
                    ok: true,
                    authMode: authMode,
                    message: "连接成功（\(authMode) 鉴权）· 已验证 GeoAPI：\(first.country) \(first.adm1) \(first.name)",
                    sampleCity: sample
                )
            }
            return QWeatherConnectionTestResult(
                ok: true,
                authMode: authMode,
                message: "连接成功（\(authMode) 鉴权）",
                sampleCity: nil
            )
        } catch {
            return QWeatherConnectionTestResult(
                ok: false,
                authMode: authMode,
                message: error.localizedDescription,
                sampleCity: nil
            )
        }
    }

    // MARK: - Parsing Utilities

    nonisolated static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    nonisolated static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let i = raw as? Int { return String(i) }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    nonisolated static func extractHHMM(_ iso: String?) -> String? {
        guard let iso else { return nil }
        if iso.count == 5, iso.contains(":") { return iso }
        if let tIdx = iso.firstIndex(of: "T") {
            let after = iso[iso.index(after: tIdx)...]
            if after.count >= 5 { return String(after.prefix(5)) }
        }
        return nil
    }
}

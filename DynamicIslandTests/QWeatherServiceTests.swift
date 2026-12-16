import XCTest
@testable import Eave

final class QWeatherServiceTests: XCTestCase {
    override func tearDown() {
        MockQWeatherURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeMockClient(
        handler: @escaping (URLRequest) throws -> (Int, String)
    ) -> QWeatherClient {
        MockQWeatherURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockQWeatherURLProtocol.self]
        return QWeatherClient(session: URLSession(configuration: config))
    }

    func testHostNormalization() {
        XCTAssertEqual(QWeatherClient.normalizeHost("abc.re.qweatherapi.com/"), "https://abc.re.qweatherapi.com")
        XCTAssertEqual(QWeatherClient.normalizeHost("https://abc.re.qweatherapi.com///"), "https://abc.re.qweatherapi.com")
        XCTAssertEqual(QWeatherClient.normalizeHost("  http://localhost:8080/ "), "http://localhost:8080")
        XCTAssertEqual(QWeatherClient.normalizeHost("   "), "")
    }

    func testAuthHeaderDetection() {
        XCTAssertFalse(QWeatherClient.isJWTCredential("qw_api_key_12345"))
        XCTAssertEqual(QWeatherClient.authHeaders(for: "qw_api_key_12345"), ["X-QW-Api-Key": "qw_api_key_12345"])

        let jwt = "eyJhbGciOiJFZERTQSJ9.eyJzdWIiOiIxMjM0NSJ9.signature_token"
        XCTAssertTrue(QWeatherClient.isJWTCredential(jwt))
        XCTAssertEqual(QWeatherClient.authHeaders(for: jwt), ["Authorization": "Bearer \(jwt)"])
        XCTAssertEqual(QWeatherClient.authHeaders(for: "Bearer \(jwt)"), ["Authorization": "Bearer \(jwt)"])
    }

    func testCoordFormattingEnforcesTwoDecimalPlaces() {
        XCTAssertEqual(QWeatherClient.formatCoord(39.9042), "39.9")
        XCTAssertEqual(QWeatherClient.formatCoord(116.4074), "116.41")
        XCTAssertEqual(QWeatherClient.formatCoord(31.0001), "31")
        XCTAssertEqual(QWeatherClient.formatLonLat(lon: 116.4074, lat: 39.9042), "116.41,39.9")
    }

    func testTemperatureUnitConversion() {
        XCTAssertEqual(WeatherTemperatureUnit.celsius.format(celsius: 22.4), "22°")
        XCTAssertEqual(WeatherTemperatureUnit.celsius.format(celsius: 22.4, includeUnit: true), "22°C")
        XCTAssertEqual(WeatherTemperatureUnit.fahrenheit.format(celsius: 0, includeUnit: true), "32°F")
        XCTAssertEqual(WeatherTemperatureUnit.fahrenheit.format(celsius: 25), "77°")
    }

    func testParseNowV1AndFallbackToV7() async throws {
        var requestedPaths: [String] = []
        let client = makeMockClient { req in
            let path = req.url?.path ?? ""
            requestedPaths.append(path)
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-QW-Api-Key"), "test-api-key")

            if path.hasPrefix("/weather/v1/current/") {
                return (404, #"{"error":{"title":"Not Found"}}"#)
            }
            if path == "/v7/weather/now" {
                return (200, """
                {
                  "code": "200",
                  "now": {
                    "obsTime": "2026-12-16T10:00+08:00",
                    "temp": "18",
                    "feelsLike": "17",
                    "icon": "101",
                    "text": "多云",
                    "wind360": "45",
                    "windDir": "东北风",
                    "windScale": "3",
                    "windSpeed": "14",
                    "humidity": "52",
                    "precip": "0.0",
                    "pressure": "1018",
                    "vis": "16"
                  }
                }
                """)
            }
            return (404, "{}")
        }

        let config = QWeatherConfig(apiHost: "demo.re.qweatherapi.com", apiKey: "test-api-key")
        let now = try await client.fetchNow(config: config, lat: 39.9042, lon: 116.4074)

        XCTAssertEqual(requestedPaths, ["/weather/v1/current/39.9/116.41", "/v7/weather/now"])
        XCTAssertEqual(now.sourceVersion, "v7")
        XCTAssertEqual(now.temp, 18)
        XCTAssertEqual(now.conditionText, "多云")
        XCTAssertEqual(now.windScale, "3级")
        XCTAssertEqual(now.humidity, 52)
    }

    func testAuthErrorDoesNotFallBackToV7() async {
        var callCount = 0
        let client = makeMockClient { _ in
            callCount += 1
            return (401, #"{"error":{"detail":"Invalid API Key"}}"#)
        }

        let config = QWeatherConfig(apiHost: "demo.re.qweatherapi.com", apiKey: "bad-key")
        do {
            _ = try await client.fetchNow(config: config, lat: 39.9, lon: 116.4)
            XCTFail("Expected 401 auth error")
        } catch let err as QWeatherError {
            XCTAssertTrue(err.isAuthOrQuotaError)
            XCTAssertEqual(callCount, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testParseDailyV1AndAirQuality() {
        let dailyJSON: [String: Any] = [
            "days": [[
                "forecastStartTime": "2026-12-16T00:00:00+08:00",
                "temperatureMax": ["value": 12.6],
                "temperatureMin": ["value": -1.2],
                "uvIndexMax": 4,
                "astro": ["sunrise": "2026-12-16T07:28+08:00", "sunset": "2026-12-16T16:51+08:00"],
                "daytime": [
                    "condition": ["text": "晴", "code": "100"],
                    "wind": ["direction": ["compass": "nw", "degree": 315], "speed": ["value": 5, "unit": "m/s"], "scale": 3],
                    "precipitation": ["amount": ["value": 0.0], "probability": 0.15],
                    "humidity": 0.42
                ]
            ]]
        ]

        let days = QWeatherClient.parseDailyV1(dailyJSON)
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days[0].fxDate, "2026-12-16")
        XCTAssertEqual(days[0].tempMax, 12.6)
        XCTAssertEqual(days[0].tempMin, -1.2)
        XCTAssertEqual(days[0].windDirDay, "西北风")
        XCTAssertEqual(days[0].windSpeedDayKmh, 18.0)
        XCTAssertEqual(days[0].pop, 15)
        XCTAssertEqual(days[0].humidity, 42)
        XCTAssertEqual(days[0].sunrise, "07:28")
        XCTAssertEqual(days[0].sunset, "16:51")

        let aqiJSON: [String: Any] = [
            "indexes": [[
                "code": "cn-mee",
                "name": "AQI (CN)",
                "aqi": 38,
                "aqiDisplay": "38",
                "category": "优",
                "primaryPollutant": ["code": "pm2p5", "name": "PM2.5"],
                "health": ["advice": ["generalPopulation": "空气很好，适合户外活动"]]
            ]],
            "pollutants": [[
                "code": "pm2p5",
                "name": "PM2.5",
                "concentration": ["value": 19.5, "unit": "μg/m³"]
            ]]
        ]
        let air = QWeatherClient.parseAirQuality(aqiJSON)
        XCTAssertEqual(air?.primaryIndex?.aqiDisplay, "38")
        XCTAssertEqual(air?.primaryIndex?.category, "优")
        XCTAssertEqual(air?.primaryIndex?.primaryPollutantName, "PM2.5")
        XCTAssertEqual(air?.pollutants.first?.value, 19.5)
    }

    func testNotchWeatherTabTakesKeyboardInput() {
        XCTAssertTrue(notchTabTakesKeyboardInput(.weather))
    }
}

private final class MockQWeatherURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

import XCTest
@testable import Eave

final class AntigravityUsageTests: XCTestCase {
    private final class MockURLProtocol: URLProtocol {
        static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private func makeMockSession(handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> URLSession {
        MockURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override func tearDown() {
        MockURLProtocol.handler = nil
        super.tearDown()
    }

    func testMatchesLanguageServerCommandIsCaseInsensitive() {
        XCTAssertTrue(AntigravityUsageProvider.matchesLanguageServerCommand(
            "/Applications/Antigravity.app/Contents/Resources/language_server_macos_arm --csrf_token=abc"
        ))
        XCTAssertTrue(AntigravityUsageProvider.matchesLanguageServerCommand(
            "/opt/agy/language_server --port 9999"
        ))
        XCTAssertFalse(AntigravityUsageProvider.matchesLanguageServerCommand(
            "/Applications/Visual Studio Code.app/Contents/MacOS/language_server --port 9999"
        ))
    }

    func testParseLanguageServerCommandVariants() {
        let provider = AntigravityUsageProvider()

        let desktop = provider.parseLanguageServerCommand(
            "/Applications/Antigravity.app/Contents/MacOS/language_server --app_data_dir /Users/u/Library/Application Support/Antigravity --https_server_port 0 --csrf_token tok123",
            fallbackPorts: [51234]
        )
        XCTAssertEqual(desktop, AntigravityUsageProvider.LSDiscovery(ports: [51234], csrf: "tok123", extensionPort: nil))

        let hyphenated = provider.parseLanguageServerCommand(
            "language_server --extension-server-port=4200 --csrf-token=\"tok456\""
        )
        XCTAssertEqual(hyphenated, AntigravityUsageProvider.LSDiscovery(ports: [4200], csrf: "tok456", extensionPort: 4200))

        XCTAssertNil(provider.parseLanguageServerCommand("language_server --port 4200"))
        XCTAssertNil(provider.parseLanguageServerCommand("language_server --csrf_token tok123"))
    }

    func testExtractTokenValidatesAccessTokenAndParsesFractionalExpiry() {
        let provider = AntigravityUsageProvider()

        XCTAssertNil(provider.extractToken(from: #"{"refresh_token":"only-refresh"}"#))
        XCTAssertNil(provider.extractToken(from: #"{"access_token":"   "}"#))

        let payload = #"{"token":{"access_token":"acc-1","refresh_token":"ref-1","expiry":"2026-12-16T12:34:56.789Z"}}"#
        let wrapped = "go-keyring-base64:" + Data(payload.utf8).base64EncodedString()
        let parsed = provider.extractToken(from: wrapped)
        XCTAssertEqual(parsed?.accessToken, "acc-1")
        XCTAssertEqual(parsed?.refreshToken, "ref-1")
        XCTAssertNotNil(parsed?.expiry)
    }

    func testCloudCodeAuthErrorIsSurfacedNotSwallowed() async {
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":{"code":401}}"#.utf8))
        }
        let provider = AntigravityUsageProvider(session: session)
        let token = AntigravityKeychainToken(accessToken: "expired-token", refreshToken: nil, expiry: nil)

        do {
            _ = try await provider.fetchFromCloudCode(token: token, now: Date())
            XCTFail("Expected auth expired error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Antigravity auth expired")
        }
    }

    func testCloudCode403OnDailyFallsBackToMainEndpointAndParsesFractionalResetTime() async throws {
        let session = makeMockSession { request in
            let host = request.url?.host ?? ""
            if host.hasPrefix("daily-") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            let body = """
            {
              "groups": [
                {
                  "buckets": [
                    {
                      "bucketId": "gemini-5h",
                      "remainingFraction": 0.75,
                      "resetTime": "2026-12-16T15:00:00.123456Z"
                    },
                    {
                      "bucketId": "3p-5h",
                      "remainingFraction": 0.5,
                      "resetTime": "2026-12-16T15:00:00Z"
                    }
                  ]
                }
              ]
            }
            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(body.utf8))
        }
        let provider = AntigravityUsageProvider(session: session)
        let token = AntigravityKeychainToken(accessToken: "valid-token", refreshToken: nil, expiry: nil)

        let snapshot = try await provider.fetchFromCloudCode(token: token, now: Date())
        XCTAssertEqual(snapshot.sessionLimit?.used ?? -1, 25, accuracy: 0.01)
        XCTAssertNotNil(snapshot.sessionLimit?.resetsAt)
        XCTAssertEqual(snapshot.models.first { $0.model == "Session" && $0.pool == "gemini" }?.totals.costUSD, 0.75)
        XCTAssertEqual(snapshot.models.first { $0.model == "Session" && $0.pool == "claude" }?.totals.costUSD, 0.5)
    }

    func testEmptyQuotaSummaryReturnsNilAndModelConfigsEmitPoolSessionSummaries() {
        let provider = AntigravityUsageProvider()
        let now = Date()

        XCTAssertNil(provider.parseQuotaSummary(Data(#"{"groups":[]}"#.utf8), now: now))

        let modelsJSON = """
        {
          "models": {
            "gemini-3": {
              "displayName": "Gemini 3 Pro",
              "quotaInfo": {
                "remainingFraction": 1.0,
                "resetTime": "2026-12-16T18:00:00.500Z"
              }
            },
            "claude-sonnet": {
              "displayName": "Claude Sonnet",
              "quotaInfo": {
                "remainingFraction": 0.4,
                "resetTime": "2026-12-16T18:00:00Z"
              }
            }
          }
        }
        """
        let snapshot = provider.parseCloudCodeModels(Data(modelsJSON.utf8), now: now)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.sessionLimit?.used ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Session" && $0.pool == "gemini" }?.totals.costUSD, 1.0)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Session" && $0.pool == "claude" }?.totals.costUSD, 0.4)
        XCTAssertNotNil(snapshot?.models.first { $0.model == "Session" && $0.pool == "gemini" }?.resetsAt)
    }

    func testParseQuotaSummaryInfersDynamicBucketIDsAndGroupHints() {
        let provider = AntigravityUsageProvider()
        let json = """
        {
          "groups": [
            {
              "displayName": "GEMINI MODELS",
              "buckets": [
                {"bucketId": "1p-5h", "remainingFraction": 0.7836, "resetTime": "2026-12-16T13:42:00Z"},
                {"bucketId": "1p-weekly", "remainingFraction": 0.439, "resetTime": "2026-12-20T09:00:00Z"}
              ]
            },
            {
              "displayName": "CLAUDE AND GPT MODELS",
              "buckets": [
                {"bucketId": "custom-five-hour", "remainingFraction": 1.0},
                {"bucketId": "custom-week", "remainingFraction": 0.5, "resetTime": "2026-12-22T14:00:00Z"}
              ]
            }
          ]
        }
        """
        let snapshot = provider.parseQuotaSummary(Data(json.utf8), now: Date())
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Session" && $0.pool == "gemini" }?.totals.costUSD ?? -1, 0.7836, accuracy: 0.0001)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Weekly" && $0.pool == "gemini" }?.totals.costUSD ?? -1, 0.439, accuracy: 0.0001)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Session" && $0.pool == "claude" }?.totals.costUSD ?? -1, 1.0, accuracy: 0.0001)
        XCTAssertEqual(snapshot?.models.first { $0.model == "Weekly" && $0.pool == "claude" }?.totals.costUSD ?? -1, 0.5, accuracy: 0.0001)
    }

    func testCloudCodeMergesMissingGeminiPoolFromFetchAvailableModels() async throws {
        let session = makeMockSession { request in
            let url = request.url!
            if url.path.contains("retrieveUserQuotaSummary") {
                let body = """
                {
                  "groups": [
                    {
                      "buckets": [
                        {"bucketId": "3p-5h", "remainingFraction": 1.0},
                        {"bucketId": "3p-weekly", "remainingFraction": 0.5, "resetTime": "2026-12-22T14:00:00Z"}
                      ]
                    }
                  ]
                }
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            let body = """
            {
              "models": {
                "gemini-4-neon": {
                  "displayName": "Gemini 4 Neon",
                  "quotaInfo": {"remainingFraction": 0.78, "resetTime": "2026-12-16T13:42:00Z"}
                },
                "claude-sonnet": {
                  "displayName": "Claude Sonnet 5.5",
                  "quotaInfo": {"remainingFraction": 0.9}
                }
              }
            }
            """
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let provider = AntigravityUsageProvider(session: session)
        let token = AntigravityKeychainToken(accessToken: "valid", refreshToken: nil, expiry: nil)

        let snapshot = try await provider.fetchFromCloudCode(token: token, now: Date())
        // Claude keeps authoritative quotaSummary values (1.0 & 0.5), Gemini filled from fetchAvailableModels (0.78)
        XCTAssertEqual(snapshot.models.first { $0.model == "Session" && $0.pool == "claude" }?.totals.costUSD ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.models.first { $0.model == "Weekly" && $0.pool == "claude" }?.totals.costUSD ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.models.first { $0.model == "Session" && $0.pool == "gemini" }?.totals.costUSD ?? -1, 0.78, accuracy: 0.001)
    }
}

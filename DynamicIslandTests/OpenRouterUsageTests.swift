import XCTest
@testable import Eave

final class OpenRouterUsageTests: XCTestCase {
    func testKeyInfoSnapshotDecodesSpendAndLimit() async throws {
        let client = OpenRouterClient { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer or-key")
            let body = #"{"data":{"limit":25.0,"limit_remaining":15.0,"usage":10.0,"usage_daily":1.25,"usage_weekly":4.5}}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let now = Date()
        let snapshot = try await client.fetchSnapshot(apiKey: "or-key", includeAnalytics: false, now: now)
        XCTAssertEqual(snapshot.today.costUSD, 1.25, accuracy: 0.001)
        XCTAssertEqual(snapshot.week.costUSD, 4.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.sessionLimit?.used ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.sessionLimit?.limit ?? -1, 25.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.lastUpdated, now)
    }

    func testProviderRequiresConfiguredKey() async {
        let provider = OpenRouterUsageProvider(keySource: TestOpenRouterKeySource(key: "  "), client: OpenRouterClient { _ in
            XCTFail("Missing OpenRouter key must not make a request")
            throw OpenRouterClientError.httpFailure
        })
        do {
            _ = try await provider.fetchSnapshot(now: Date())
            XCTFail("Expected missing key to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter API key not configured")
        }
    }
}

private struct TestOpenRouterKeySource: OpenRouterAPIKeyProviding {
    let key: String?
    func apiKey() -> String? { key }
}

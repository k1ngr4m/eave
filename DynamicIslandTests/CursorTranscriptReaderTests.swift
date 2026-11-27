/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Fixture shapes follow vorssaint's Cursor transcript tests
 * (GPL-3.0-or-later, Copyright (C) 2026 Vorssaint).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import XCTest
@testable import Eave

final class CursorTranscriptReaderTests: XCTestCase {
    private let formatter = ISO8601DateFormatter()
    private var root: URL!
    private var transcripts: URL!
    private var now: Date!

    override func setUpWithError() throws {
        now = Date(timeIntervalSince1970: 1_795_003_200) // 2026-11-18T12:00:00Z
        root = FileManager.default.temporaryDirectory.appendingPathComponent("eave-cursor-\(UUID().uuidString)")
        transcripts = root.appendingPathComponent("projects/workspace/agent-transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func stamp(_ offset: TimeInterval) -> String {
        formatter.string(from: now.addingTimeInterval(offset))
    }

    private func reply(_ id: String, _ timestamp: String, output: Int = 20,
                       model: String = "fixture-unpriced") -> String {
        let usage = id.isEmpty ? "" : "\"message_id\":\"\(id)\","
        return """
        {"role":"assistant","timestamp":"\(timestamp)","message":{\(model.isEmpty ? "" : "\"model\":\"\(model)\",")"usage":{\(usage)"input_tokens":10,"cache_creation_input_tokens":2,"cache_read_input_tokens":3,"output_tokens":\(output),"output_tokens_details":{"thinking_tokens":4}}}}
        """
    }

    @discardableResult
    private func write(_ lines: [String], to url: URL, modified: Date? = nil) throws -> URL {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    private func records(_ lines: [String]) throws -> [UsageRecord] {
        let file = try write(lines, to: transcripts.appendingPathComponent("session.jsonl"))
        return CursorTranscriptReader.records(from: file, now: now)
    }

    private struct Quota: CursorQuotaFetching {
        var limits: CursorQuotaLimits
        func fetchLimits() async -> CursorQuotaLimits { limits }
    }

    // MARK: - Files

    func testFindsTranscriptsAndPrefersTheFolderedCopy() throws {
        try write(["{}"], to: transcripts.appendingPathComponent("flat.jsonl"))
        let folder = transcripts.appendingPathComponent("foldered", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(["{}"], to: folder.appendingPathComponent("foldered.jsonl"))
        // Cursor leaves the old flat copy behind after moving a conversation.
        try write(["{}"], to: transcripts.appendingPathComponent("foldered.jsonl"))
        // Tools and canvases live beside the transcripts without the suffix.
        try write(["{}"], to: transcripts.appendingPathComponent("tool"))
        try write(["{}"], to: transcripts.appendingPathComponent("notes.txt"))

        let files = CursorTranscriptReader.transcriptFiles(under: root.appendingPathComponent("projects"))

        XCTAssertEqual(files.map { $0.lastPathComponent }, ["flat.jsonl", "foldered.jsonl"])
        XCTAssertTrue(files[1].path.hasSuffix("/foldered/foldered.jsonl"), "The folder copy replaces the flat one")
        XCTAssertTrue(CursorTranscriptReader.transcriptFiles(under: root.appendingPathComponent("missing")).isEmpty)
    }

    // MARK: - Records

    func testCountsDistinctDatedResponsesAndMergesStreamedCounters() throws {
        let records = try records([
            #"{"role":"user","message":{"content":[{"type":"text","text":"<timestamp>Wednesday, Nov 18, 2026, 12:00 PM (UTC)</timestamp>hello"}]}}"#,
            reply("one", stamp(0), output: 20),
            reply("one", stamp(0), output: 30),
            reply("two", stamp(-60)),
            reply("two", stamp(-60)),
            reply("three", stamp(-120)),
            reply("", stamp(0)),
            reply("undated", ""),
            reply("bad-date", "2026-02-30T00:00:00Z"),
            reply("in-future", stamp(3600)),
            #"{"role":"assistant","message":{"content":[{"usage":{"message_id":"embedded","output_tokens":9999},"timestamp":"2026-11-18T00:00:01Z"}]}}"#,
            #"{"type":"turn_ended","status":"success"}"#,
        ])

        XCTAssertEqual(records.map(\.dedupKey), [
            "cursor-transcript:7:session:one",
            "cursor-transcript:7:session:two",
            "cursor-transcript:7:session:three",
        ])
        XCTAssertEqual(records[0].timestamp, now)
        // Thinking tokens are already inside the output counter.
        XCTAssertEqual(records[0].inputTokens, 15)
        XCTAssertEqual(records[0].uncachedInputTokens, 10)
        XCTAssertEqual(records[0].cacheReadTokens, 3)
        XCTAssertEqual(records[0].cacheWriteTokens, 2)
        XCTAssertEqual(records[0].outputTokens, 30)
        XCTAssertEqual(records[1].outputTokens, 20)
    }

    /// A streamed response can name its model on one message and report its
    /// counters on another; either order prices the single response.
    func testLaterMetadataNamesASplitStreamedResponse() throws {
        let unnamed = try write([reply("one", stamp(0), model: "")], to: transcripts.appendingPathComponent("unnamed.jsonl"))
        XCTAssertEqual(CursorTranscriptReader.records(from: unnamed, now: now)[0].model, "unknown")

        let countedFirst = reply("one", stamp(0), model: "") + "\n" + """
        {"role":"assistant","timestamp":"\(stamp(0))","message":{"id":"one","model":"","modelInfo":{"modelId":"gpt-5.2"}}}
        """
        let namedFirst = """
        {"role":"assistant","timestamp":"\(stamp(0))","message":{"id":"one","modelInfo":{"modelId":"gpt-5.2"}}}
        """ + "\n" + reply("one", stamp(0), model: "")
        for lines in [countedFirst, namedFirst] {
            let file = try write([lines], to: transcripts.appendingPathComponent("split.jsonl"))
            let records = CursorTranscriptReader.records(from: file, now: now)
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records[0].model, "gpt-5.2")
        }
    }

    func testPlaceholderModelsAreIgnored() throws {
        let placeholder = reply("one", stamp(0), model: "<unknown>")
        let named = reply("one", stamp(0), model: "<unknown>").replacingOccurrences(
            of: "\"model\":\"<unknown>\",", with: "\"model\":\"<unknown>\",\"modelInfo\":{\"modelId\":\"claude-sonnet-4.6\"},")
        XCTAssertEqual(CursorTranscriptReader.records(from: try write([placeholder], to: transcripts.appendingPathComponent("a.jsonl")), now: now)[0].model, "unknown")
        XCTAssertEqual(CursorTranscriptReader.records(from: try write([named], to: transcripts.appendingPathComponent("b.jsonl")), now: now)[0].model, "claude-sonnet-4.6")
    }

    func testTimestamps() {
        let expected = now.timeIntervalSince1970
        XCTAssertEqual(CursorTranscriptReader.parseTimestamp("2026-11-18T12:00:00.123Z")?.timeIntervalSince1970 ?? 0, expected + 0.123, accuracy: 0.001)
        for text in ["2026-11-18T12:00:00Z", "2026-11-18T20:00:00+08:00",
                     "2026-11-18T06:30:00-05:30", "Wednesday, Nov 18, 2026, 12:00 PM (UTC)",
                     "Wednesday, Nov 18, 2026, 8:00 PM (UTC+8)", "Wednesday, Nov 18, 2026, 6:30 AM (UTC-5:30)"] {
            XCTAssertEqual(CursorTranscriptReader.parseTimestamp(text)?.timeIntervalSince1970 ?? 0, expected, accuracy: 0.001, text)
        }
        for text in ["2026-02-30T00:00:00Z", "2026-13-01T00:00:00Z", "not a date", "", "Wednesday, Nov 18, 2026, 12:00 PM (UTC+)"] {
            XCTAssertNil(CursorTranscriptReader.parseTimestamp(text), text)
        }
        XCTAssertEqual(CursorTranscriptReader.responseDate(["timestamp": expected])?.timeIntervalSince1970 ?? 0, expected, accuracy: 0.001)
        XCTAssertEqual(CursorTranscriptReader.responseDate(["timestamp": expected * 1000])?.timeIntervalSince1970 ?? 0, expected, accuracy: 0.001)
        XCTAssertNil(CursorTranscriptReader.responseDate([:]))
        XCTAssertNil(CursorTranscriptReader.responseDate(["timestamp": -1]))
    }

    // MARK: - Aggregation

    func testAggregateBucketsWindowsAndCountsCopiedTranscriptsOnce() throws {
        let recent = try write([reply("recent", stamp(-600), model: "unpriced-model")], to: transcripts.appendingPathComponent("recent.jsonl"))
        let earlier = try write([reply("earlier", stamp(-2 * 86_400), model: "unpriced-model")], to: transcripts.appendingPathComponent("earlier.jsonl"))
        let stale = try write([reply("stale", stamp(-10 * 86_400), model: "unpriced-model")], to: transcripts.appendingPathComponent("stale.jsonl"))
        // An untouched file from before the week is not opened at all.
        let old = try write([reply("old", stamp(-600), model: "unpriced-model")],
                            to: transcripts.appendingPathComponent("old.jsonl"), modified: now.addingTimeInterval(-8 * 86_400))

        let snapshot = CursorTranscriptReader.aggregate(files: [recent, earlier, recent, stale, old], now: now)

        XCTAssertEqual(snapshot.today.totalTokens, 35)
        XCTAssertEqual(snapshot.session.totalTokens, 35)
        XCTAssertEqual(snapshot.week.totalTokens, 70)
        XCTAssertTrue(snapshot.hasLocalUsage)
        XCTAssertEqual(snapshot.models.map(\.model), ["unpriced-model"])
        XCTAssertTrue(snapshot.week.hasUnpricedModel)
        XCTAssertEqual(snapshot.week.costUSD, 0)
        XCTAssertEqual(snapshot.lastUpdated, now)
    }

    func testProviderShowsLocalUsageWithOrWithoutQuota() async throws {
        try write([reply("one", stamp(-60), model: "unpriced-model")], to: transcripts.appendingPathComponent("session.jsonl"))
        let provider = CursorUsageProvider(root: root.appendingPathComponent("projects"),
                                           quotaClient: Quota(limits: CursorQuotaLimits(cursorModels: nil, otherModels: nil)))
        let local: UsageSnapshot = try await provider.fetchSnapshot(now: now)
        XCTAssertTrue(local.hasLocalUsage)
        XCTAssertNil(local.sessionLimit)
        XCTAssertNil(local.weekLimit)
        XCTAssertEqual(local.today.totalTokens, 35)

        let limited = CursorUsageProvider(
            root: root.appendingPathComponent("projects"),
            quotaClient: Quota(limits: CursorQuotaLimits(cursorModels: UsageLimit(used: 25, limit: 100), otherModels: nil))
        )
        let both: UsageSnapshot = try await limited.fetchSnapshot(now: now)
        XCTAssertEqual(both.sessionLimit?.used, 25)
        XCTAssertTrue(both.hasLocalUsage)
        XCTAssertEqual(both.week.totalTokens, 35)

        // With neither a transcript nor a quota there is nothing to show.
        let none = CursorUsageProvider(root: root.appendingPathComponent("missing"), quotaClient: Quota(limits: CursorQuotaLimits(cursorModels: nil, otherModels: nil)))
        do {
            _ = try await none.fetchSnapshot(now: now) as UsageSnapshot
            XCTFail("Expected the provider to report that Cursor is unavailable")
        } catch {}
    }
}

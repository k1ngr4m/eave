/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Token usage reading adapted for Eave (2026-11-26) from vorssaint's
 * `CursorReader` and `CursorTranscriptAccess`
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

import Darwin
import Foundation

/// Token usage recorded in Cursor's local agent transcripts.
///
/// Cursor meters only some replies. An assistant message carries a `usage`
/// object when one was recorded, and names the model either on that same
/// message or on another message with the same response id: a streamed reply
/// repeats one response over several messages, each with the counters so far.
enum CursorTranscriptReader {
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cursor/projects", isDirectory: true)

    /// Replies that never name a model are grouped under this name, which no
    /// price table lists, so they surface as unpriced instead of costing $0.
    static let unnamedModel = "unknown"

    /// A transcript line longer than this cannot be a usage record Cursor
    /// wrote; it is skipped instead of buffered.
    private static let maxLineBytes = 8 * 1024 * 1024

    // MARK: - Files

    /// `~/.cursor/projects/<project>/agent-transcripts/<session>.jsonl`, or
    /// `<session>/<session>.jsonl` once Cursor moves a conversation into its
    /// own folder. When both copies exist only the folder copy is read.
    static func transcriptFiles(under root: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let projects = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        var files: [URL] = []
        for project in projects where !project.lastPathComponent.hasPrefix(".") {
            let transcripts = project.appendingPathComponent("agent-transcripts", isDirectory: true)
            guard let entries = try? fileManager.contentsOfDirectory(
                at: transcripts, includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }
            // Cursor keeps tools, terminals and canvases beside the transcripts;
            // only a folder that holds its own `<session>.jsonl` is one.
            var foldered = Set<String>()
            for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
                let session = entry.lastPathComponent
                let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                guard isDirectory else { continue }
                let file = entry.appendingPathComponent(session + ".jsonl", isDirectory: false)
                if fileManager.fileExists(atPath: file.path) {
                    files.append(file)
                    foldered.insert(session)
                }
            }
            for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
                let name = entry.lastPathComponent
                guard name.hasSuffix(".jsonl"), !foldered.contains(String(name.dropLast(".jsonl".count))) else { continue }
                files.append(entry)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    static func aggregate(files: [URL], now: Date) -> UsageSnapshot {
        let weekStart = now.addingTimeInterval(-7 * 86400)
        var accumulator = UsageAccumulator(now: now)
        for file in files where wasModified(file, after: weekStart) {
            for record in records(from: file, now: now) {
                accumulator.add(record)
            }
        }
        return accumulator.snapshot()
    }

    private static func wasModified(_ file: URL, after cutoff: Date) -> Bool {
        guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate else { return true }
        return modified >= cutoff
    }

    // MARK: - Records

    /// One metered response of one transcript, keyed by the session file and
    /// the response's message id, so a replayed or copied transcript counts once.
    static func usageKey(session: String, id: String) -> String {
        "cursor-transcript:\(session.utf8.count):\(session):\(id)"
    }

    struct Tokens: Equatable {
        var input = 0
        var cacheWrite = 0
        var cacheRead = 0
        var output = 0

        /// Everything the model read and wrote. `input` is what was left
        /// after the cached parts, as Cursor reports it.
        var total: Int { input + cacheWrite + cacheRead + output }
    }

    /// The metered responses of one transcript, in first-seen order.
    static func records(from file: URL, now: Date) -> [UsageRecord] {
        let session = file.deletingPathExtension().lastPathComponent
        // The model a response was named with on any of its messages.
        var models: [String: String] = [:]
        var readings: [String: (date: Date, tokens: Tokens, model: String, order: Int)] = [:]
        var order: [String] = []

        forEachUsageLine(in: file) { line in
            guard let envelope = Self.object(line), envelope["type"] == nil,
                  (envelope["role"] as? String) == "assistant",
                  let message = envelope["message"] as? [String: Any] else { return }
            let usage = message["usage"] as? [String: Any]
            guard let id = responseID(message: message, usage: usage), !id.isEmpty else { return }
            let model = Self.model(of: message)
            if !model.isEmpty, models[id] == nil { models[id] = model }
            guard let usage, let date = responseDate(envelope), date <= now else { return }
            let tokens = Self.tokens(in: usage)
            guard tokens.total > 0 else { return }
            // A streamed reply repeats its response with the counters so far:
            // the largest reading is the final one, in the reply's original place.
            let position: Int
            if let existing = readings[id] {
                guard tokens.total > existing.tokens.total else { return }
                position = existing.order
            } else {
                position = order.count
                order.append(id)
            }
            readings[id] = (date, tokens, model, position)
        }

        return order.compactMap { id in
            guard let reading = readings[id] else { return nil }
            return UsageRecord(
                timestamp: reading.date,
                model: reading.model.isEmpty ? models[id] ?? unnamedModel : reading.model,
                inputTokens: reading.tokens.input + reading.tokens.cacheWrite + reading.tokens.cacheRead,
                outputTokens: reading.tokens.output,
                cacheReadTokens: reading.tokens.cacheRead,
                cacheWriteTokens: reading.tokens.cacheWrite,
                dedupKey: usageKey(session: session, id: id)
            )
        }
    }

    /// `usage.message_id` first: a streamed reply's later messages repeat it,
    /// while `message.id` is absent from some layouts.
    static func responseID(message: [String: Any], usage: [String: Any]?) -> String? {
        [usage?["message_id"], message["id"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// `message.model`, or `modelInfo.modelId`. A placeholder such as
    /// `<unknown>` names nothing.
    static func model(of message: [String: Any]) -> String {
        let info = message["modelInfo"] as? [String: Any]
        return [message["model"], info?["modelId"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") } ?? ""
    }

    /// Token counters, each clamped to a sane range. Thinking tokens are
    /// reported inside `output_tokens`, so they never add to the total.
    static func tokens(in usage: [String: Any]) -> Tokens {
        func count(_ field: String) -> Int {
            let raw = (usage[field] as? NSNumber)?.doubleValue ?? 0
            guard raw.isFinite, raw > 0 else { return 0 }
            return Int(min(raw, 1_000_000_000_000).rounded(.down))
        }
        return Tokens(input: count("input_tokens"),
                      cacheWrite: count("cache_creation_input_tokens"),
                      cacheRead: count("cache_read_input_tokens"),
                      output: count("output_tokens"))
    }

    /// Cursor dates a reply in ISO 8601 (`2026-11-18T12:00:01Z` or with a
    /// numeric offset) or as seconds since the epoch.
    static func responseDate(_ envelope: [String: Any]) -> Date? {
        if let text = envelope["timestamp"] as? String { return parseTimestamp(text) }
        guard let number = envelope["timestamp"] as? NSNumber else { return nil }
        let raw = number.doubleValue
        guard raw.isFinite, raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
    }

    private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainISO: ISO8601DateFormatter = ISO8601DateFormatter()

    /// ISO 8601, or the local wall-clock time Cursor writes into its prompt
    /// metadata: `Wednesday, Nov 18, 2026, 6:09 PM (UTC+8)`.
    static func parseTimestamp(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first?.isNumber == true {
            guard hasValidISODay(trimmed) else { return nil }
            return fractionalISO.date(from: trimmed) ?? plainISO.date(from: trimmed)
        }
        guard trimmed.hasSuffix(")"), let opening = trimmed.range(of: " (UTC", options: .backwards) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEEE, MMM d, yyyy, h:mm a"
        guard let clock = formatter.date(from: String(trimmed[..<opening.lowerBound])) else { return nil }
        let zone = trimmed[opening.upperBound...].dropLast()
        guard let offset = utcOffset(zone) else { return nil }
        return clock.addingTimeInterval(-TimeInterval(offset))
    }

    /// An impossible day such as February 30 must be refused rather than rolled
    /// into the following month.
    private static func hasValidISODay(_ text: String) -> Bool {
        let fields = text.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              fields[0].count == 4, fields[1].count == 2, fields[2].count == 2,
              let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]),
              (1...12).contains(month) else { return false }
        let lastDay: Int
        switch month {
        case 2:
            let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
            lastDay = leap ? 29 : 28
        case 4, 6, 9, 11: lastDay = 30
        default: lastDay = 31
        }
        return (1...lastDay).contains(day)
    }

    /// `+8`, `-05:30` or empty for UTC, in seconds east of Greenwich.
    private static func utcOffset(_ zone: Substring) -> Int? {
        if zone.isEmpty { return 0 }
        guard let sign = zone.first, sign == "+" || sign == "-" else { return nil }
        let parts = zone.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              (1...2).contains(parts[0].count), let hours = Int(parts[0]), hours <= 23 else { return nil }
        var minutes = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let value = Int(parts[1]), value < 60 else { return nil }
            minutes = value
        }
        return (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
    }

    // MARK: - Lines

    private static let assistantTag = Data(#""assistant""#.utf8)
    private static let usageTag = Data(#""usage""#.utf8)
    /// Without the closing quote, so it also matches `modelInfo`.
    private static let modelTag = Data(#""model"#.utf8)

    private static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// Streams the lines that could carry usage: assistant messages naming a
    /// model or a usage object. Everything else, which is most of a transcript,
    /// is dropped before it is parsed.
    private static func forEachUsageLine(in file: URL, _ body: (Data) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        var buffer = Data()
        func consume(_ line: Data) {
            guard !line.isEmpty, line.count <= maxLineBytes,
                  line.range(of: assistantTag) != nil,
                  line.range(of: usageTag) != nil || line.range(of: modelTag) != nil else { return }
            body(line)
        }
        // memchr finds the line ends without per-byte Data subscripting.
        while autoreleasepool(invoking: { () -> Bool in
            let chunk = handle.readData(ofLength: 256 * 1024)
            guard !chunk.isEmpty else { return false }
            chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress else { return }
                var start = 0
                while start < bytes.count {
                    guard let newline = memchr(base.advanced(by: start), 10, bytes.count - start) else { break }
                    let end = base.distance(to: newline)
                    if buffer.isEmpty {
                        consume(Data(bytes: base.advanced(by: start), count: end - start))
                    } else {
                        buffer.append(base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: end - start)
                        consume(buffer)
                        buffer.removeAll(keepingCapacity: true)
                    }
                    start = end + 1
                }
                if start < bytes.count {
                    if buffer.count + bytes.count - start <= maxLineBytes {
                        buffer.append(base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: bytes.count - start)
                    } else {
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
            }
            return true
        }) {}
        consume(buffer)
    }
}

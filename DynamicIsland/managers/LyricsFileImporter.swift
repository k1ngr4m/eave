/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Foundation

/// Lyrics read from a file the user picked themselves.
///
/// The online providers cannot cover everything: a private release, a local
/// recording, a translation nobody uploaded. A hand-picked file is the final
/// word on what this song's words are and when they are sung, so it wins over
/// anything found -- and is kept in the caches like a chosen candidate, so the
/// track keeps it across launches.
enum LyricsFileImporter {

    /// Candidate ID carried by every manually imported file.
    static let candidateID = "manual-file"

    /// Reads and parses `data` into lyrics carrying the `manual-file`
    /// candidate ID, or returns nil when nothing in it is lyrics.
    ///
    /// Formats are told apart by what the lines look like, not by extension --
    /// a `.txt` is allowed to carry timings and an `.lrc` is allowed to have
    /// lost them. NetEase's word-by-word format has a distinctive header, then
    /// come LRC time tags, and a body with neither is read as plain text.
    static func importedResolution(from data: Data) -> LyricsResolution? {
        guard let content = decode(data), !content.isEmpty else { return nil }

        if looksLikeYRC(content) {
            let lines = YRCParser.parse(content)
            let resolution = LyricsResolution(lines: lines, candidateID: Self.candidateID)
            if resolution.availability == .timed {
                return resolution
            }
        }

        let lines = LRCParser.parse(content)
        if lines.contains(where: { $0.isTimed }) {
            let resolution = LyricsResolution(lines: lines, candidateID: Self.candidateID)
            if resolution.availability != .unavailable {
                return resolution
            }
        }

        // No usable timings anywhere: the words still belong on screen, read
        // along yourself. Lines holding nothing but bracketed tags -- the
        // file's `[ti:…]`/`[ar:…]` labels, or the `[00:20]` timestamps that
        // failed to parse into timings -- are markup either way, not words,
        // and are dropped with them. Bracketed text without a colon ("[Chorus]")
        // is a section label someone wrote, and stays.
        let body = content
            .components(separatedBy: .newlines)
            .filter { !isBracketTagOnlyLine($0) }
            .joined(separator: "\n")
        let plain = LyricsResolution(lines: LyricLine.untimedLines(from: body), candidateID: Self.candidateID)
        return plain.availability == .unavailable ? nil : plain
    }

    // MARK: - Decoding

    /// Files arrive in whatever encoding the author's editor used. UTF-8 is
    /// tried first, then the UTF-16 and UTF-32 byte-order marks, then GB18030
    /// -- the superset of GBK and GB2312 that Chinese lyric files are usually
    /// saved in. Nothing after that: Latin-1 would read garbage rather than
    /// give up, and mojibake passing for lyrics is worse than nothing.
    static func decode(_ data: Data) -> String? {
        for (bom, encoding) in Self.bomEncodings {
            if data.starts(with: bom) {
                return String(data: data, encoding: encoding)
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) }
            }
        }

        // UTF-8 decoding is strict: bytes it cannot name give nil, which is
        // how an unmarked GBK file gets its second chance below. The UTF-8
        // and UTF-16 marks survive decoding as U+FEFF and are stripped.
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        }
        return decodeLegacy(data)
    }

    private static func decodeLegacy(_ data: Data) -> String? {
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        return String(data: data, encoding: gb18030)
    }

    /// Longest byte-order marks first: a UTF-32 LE file begins with the
    /// UTF-16 LE mark, and would decode wrongly if that were matched first.
    private static let bomEncodings: [(Data, String.Encoding)] = [
        (Data([0xFF, 0xFE, 0x00, 0x00]), .utf32LittleEndian),
        (Data([0x00, 0x00, 0xFE, 0xFF]), .utf32BigEndian),
        (Data([0xEF, 0xBB, 0xBF]), .utf8),
        (Data([0xFF, 0xFE]), .utf16LittleEndian),
        (Data([0xFE, 0xFF]), .utf16BigEndian)
    ]

    // MARK: - Format detection

    /// Whether the content is NetEase's word-by-word format: every line
    /// starts `[startMs,durationMs]`, where an LRC time tag would have a
    /// colon between the numbers.
    private static func looksLikeYRC(_ content: String) -> Bool {
        content
            .components(separatedBy: .newlines)
            .lazy
            .drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .prefix(8)
            .contains { $0.range(of: "^\\[\\d+,\\d+\\]", options: .regularExpression) != nil }
    }

    /// Whether the line is one or more bracketed tags and nothing else --
    /// `name:value` metadata or a bare timestamp, both of which carry a colon.
    private static func isBracketTagOnlyLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.range(of: "^(\\[[^\\[\\]:\\]]*:[^\\[\\]:\\]]*\\])+$", options: .regularExpression) != nil
    }
}

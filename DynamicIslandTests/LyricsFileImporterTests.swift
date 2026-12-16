/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import XCTest
@testable import Eave

final class LyricsFileImporterTests: XCTestCase {

    // MARK: - Formats

    func testReadsTimedLRC() {
        let result = LyricsFileImporter.importedResolution(
            from: Data("[00:12.00]Hello\n[00:45.30]World\n".utf8)
        )

        let lines = result?.lines ?? []
        XCTAssertEqual(lines.map(\.text), ["Hello", "World"])
        XCTAssertEqual(lines.map(\.timestamp)[0], 12.0, accuracy: 0.0001)
        XCTAssertEqual(lines.map(\.timestamp)[1], 45.3, accuracy: 0.0001)
        XCTAssertEqual(result?.availability, .timed)
        XCTAssertEqual(result?.candidateID, LyricsFileImporter.candidateID)
    }

    func testReadsYRCByItsHeaderNotItsExtension() {
        // NetEase's word-by-word format, saved as .lrc by some downloaders.
        // The gap between the lines stays under the instrumental-break
        // threshold, so no marker line is inserted between them.
        let content = "[19590,3570](19590,1770,0)Fly (21360,330,0)me\n[24000,2000](24000,1000,0)on"
        let result = LyricsFileImporter.importedResolution(from: Data(content.utf8))

        let lines = result?.lines ?? []
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first?.words?.count, 2)
        XCTAssertEqual(result?.availability, .timed)
    }

    func testReadsPlainBodyAsUntimed() {
        let result = LyricsFileImporter.importedResolution(
            from: Data("First line\n\nSecond line\n".utf8)
        )

        let lines = result?.lines ?? []
        XCTAssertEqual(lines.map(\.text), ["First line", "Second line"])
        XCTAssertEqual(lines.map(\.isTimed), [false, false])
        XCTAssertEqual(result?.availability, .untimed)
    }

    func testUntimedFallbackDropsTagOnlyLines() {
        // Bracketed `name:value` tags and bare timestamps are markup, not
        // words; section labels without a colon stay.
        let result = LyricsFileImporter.importedResolution(
            from: Data("[ti:Song]\n[ar:Artist]\nVerse\n[00:20.00]\n[Chorus]\n".utf8)
        )

        XCTAssertEqual(result?.lines.map(\.text), ["Verse", "[Chorus]"])
        XCTAssertEqual(result?.availability, .untimed)
    }

    func testLRCMetadataTagsAreNotPartOfTheWords() {
        let content = "[ti:Song]\n[ar:Artist]\n[offset:500]\n[00:12.00]Hello\n"
        let result = LyricsFileImporter.importedResolution(from: Data(content.utf8))

        XCTAssertEqual(result?.lines.map(\.text), ["Hello"])
        XCTAssertEqual(result?.lines.first?.timestamp ?? 0, 11.5, accuracy: 0.0001)
    }

    // MARK: - Decoding

    func testUTF8WithBOMIsReadWithoutTheMark() {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("[00:12.00]Hello".utf8))

        let result = LyricsFileImporter.importedResolution(from: data)
        XCTAssertEqual(result?.lines.first?.text, "Hello")
    }

    func testGBKFileDecodesThroughGB18030() {
        // 你好 in GBK/GB2312, a common encoding for Chinese lyric files.
        let result = LyricsFileImporter.importedResolution(from: Data([0xC4, 0xE3, 0xBA, 0xC3]))

        XCTAssertEqual(result?.lines.map(\.text), ["你好"])
        XCTAssertEqual(result?.availability, .untimed)
    }

    func testUTF16LEWithBOMIsRead() {
        var data = Data([0xFF, 0xFE])
        data.append(contentsOf: "Hello".data(using: .utf16LittleEndian)!)

        let result = LyricsFileImporter.importedResolution(from: data)
        XCTAssertEqual(result?.lines.map(\.text), ["Hello"])
    }

    // MARK: - Rejections

    func testEmptyContentYieldsNothing() {
        XCTAssertNil(LyricsFileImporter.importedResolution(from: Data()))
        XCTAssertNil(LyricsFileImporter.importedResolution(from: Data("\n\n  \n".utf8)))
    }

    func testUnreadableBytesYieldNothing() {
        // 0x81 is not valid UTF-8, and needs a continuation byte GB18030
        // never gets -- so neither reading can name a character.
        XCTAssertNil(LyricsFileImporter.decode(Data([0x81, 0x00])))
        XCTAssertNil(LyricsFileImporter.importedResolution(from: Data([0x81, 0x00])))
    }
}

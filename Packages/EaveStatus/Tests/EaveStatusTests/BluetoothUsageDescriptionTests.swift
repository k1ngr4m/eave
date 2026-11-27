import Foundation
import XCTest
@testable import EaveStatus

final class BluetoothUsageDescriptionTests: XCTestCase {
    func testEveryLanguageLocalizesTheBluetoothPurpose() throws {
        let english = try bluetoothPurpose(
            at: root.appendingPathComponent("Sources/EaveStatus/Resources/en.lproj/InfoPlist.strings")
        )

        for language in AppLanguage.allCases {
            let purpose = try bluetoothPurpose(
                at: root.appendingPathComponent(
                    "Sources/EaveStatus/Resources/\(language.rawValue).lproj/InfoPlist.strings"
                )
            )
            XCTAssertFalse(purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if language != .english {
                XCTAssertNotEqual(purpose, english, "\(language.rawValue) must localize Bluetooth permission copy")
            }
        }
    }

    private func bluetoothPurpose(at url: URL) throws -> String {
        let values = try propertyList(at: url)
        return try XCTUnwrap(values["NSBluetoothAlwaysUsageDescription"] as? String, "\(url.path) is missing Bluetooth purpose")
    }

    private func propertyList(at url: URL) throws -> [String: Any] {
        try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
    }

    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

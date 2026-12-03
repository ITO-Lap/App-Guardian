import Foundation
import XCTest
@testable import GuardianInventory

final class GuardianOperatingSystemUpdateTests: XCTestCase {
    func testInvalidDeclarationsAreIgnored() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "invalidDeclarations": [[
                    "TargetOSVersion": "99.0",
                    "TargetLocalDateTime": "2099-01-01T12:00:00"
                ]],
                "enforced": [
                    "TargetOSVersion": "15.4",
                    "TargetLocalDateTime": "2027-05-10T09:30:00"
                ]
            ],
            format: .xml,
            options: 0
        )

        let target = try GuardianOperatingSystemUpdateParser.target(
            in: data,
            currentVersion: "15.3",
            now: Date(timeIntervalSince1970: 1),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertEqual(target?.version, "15.4")
        XCTAssertEqual(target?.deadline.timeIntervalSince1970, 1_809_941_400)
    }

    func testEarliestUpcomingDeadlineIsSelected() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "a": ["TargetOSVersion": "15.5", "TargetLocalDateTime": "2027-06-01T09:00:00"],
                "b": ["TargetOSVersion": "15.4", "TargetLocalDateTime": "2027-05-10T09:00:00"]
            ],
            format: .xml,
            options: 0
        )

        let target = try GuardianOperatingSystemUpdateParser.target(
            in: data,
            currentVersion: "15.3",
            now: Date(timeIntervalSince1970: 1),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertEqual(target?.version, "15.4")
    }

    func testNoPendingTargetReturnsNil() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["TargetOSVersion": "15.3", "TargetLocalDateTime": "2027-05-10T09:00:00"],
            format: .xml,
            options: 0
        )

        let target = try GuardianOperatingSystemUpdateParser.target(
            in: data,
            currentVersion: "15.3",
            currentBuild: "24D70",
            now: Date(timeIntervalSince1970: 1),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertNil(target)
    }
}

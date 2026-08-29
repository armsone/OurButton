import XCTest
@testable import OurButton

final class FamilyPresenceLayoutTests: XCTestCase {
    func testCompactPhoneCanOnlyFitOneFullWidthMemberCard() {
        let compactContentWidth: CGFloat = 347
        let twoCardMinimum = FamilyPresenceLayout.minimumCardWidth * 2 + 8

        XCTAssertLessThan(compactContentWidth, twoCardMinimum)
        XCTAssertGreaterThanOrEqual(FamilyPresenceLayout.minimumCardWidth, 280)
    }

    func testMemberNameAllowsTwoLines() {
        XCTAssertEqual(FamilyPresenceLayout.nameLineLimit, 2)
    }

    func testRoleAndStatusStayOnOneMetadataLine() {
        XCTAssertEqual(FamilyPresenceLayout.metadataLineLimit, 1)
        XCTAssertGreaterThanOrEqual(FamilyPresenceLayout.metadataMinimumScaleFactor, 0.75)
    }

    func testVisibleNamePreservesLongNameAndNeverRendersBlank() {
        let longName = "거실에 두고 사용하는 대표 아이폰"

        XCTAssertEqual(
            FamilyPresenceLayout.visibleName(longName, isCurrentDevice: false),
            longName
        )
        XCTAssertEqual(
            FamilyPresenceLayout.visibleName("  \n ", isCurrentDevice: false),
            "이름 없는 기기"
        )
        XCTAssertEqual(
            FamilyPresenceLayout.visibleName("", isCurrentDevice: true),
            "이 기기"
        )
    }
}

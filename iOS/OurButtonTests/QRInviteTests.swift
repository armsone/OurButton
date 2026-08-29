import XCTest
@testable import OurButton

final class QRInviteTests: XCTestCase {
    private let secret = "0123456789abcdef0123456789abcdef"

    func testRoundTrip() throws {
        let space = FamilySpace(name: "우리 가족", secret: secret)
        let invite = QRInvite(space: space)
        let parsed = try QRInvite.parse(invite.urlString)
        XCTAssertEqual(parsed, invite)
        XCTAssertEqual(parsed.space.id, space.id)
        XCTAssertEqual(parsed.space.name, space.name)
        XCTAssertEqual(parsed.space.secret, space.secret)
    }

    func testRoundTripWithKoreanAndSpaces() throws {
        let space = FamilySpace(name: "안방 초인종 팀", secret: secret)
        let parsed = try QRInvite.parse(QRInvite(space: space).urlString)
        XCTAssertEqual(parsed.spaceName, "안방 초인종 팀")
    }

    func testParseTrimsWhitespace() throws {
        let invite = QRInvite(space: FamilySpace(name: "가족", secret: secret))
        let parsed = try QRInvite.parse("  \(invite.urlString)\n")
        XCTAssertEqual(parsed, invite)
    }

    // 직접 조립하는 URL 문자열은 URLComponents가 확실히 파싱하도록 ASCII만 사용한다.
    func testRejectsWrongScheme() {
        let url = "https://invite/v1?space=\(UUID().uuidString)&name=family&secret=\(secret)"
        XCTAssertThrowsError(try QRInvite.parse(url)) { error in
            XCTAssertEqual(error as? QRInviteError, .notAnInvite)
        }
    }

    func testRejectsRandomText() {
        XCTAssertThrowsError(try QRInvite.parse("hello world")) { error in
            XCTAssertEqual(error as? QRInviteError, .notAnInvite)
        }
    }

    func testRejectsUnsupportedVersion() {
        let url = "buttonapp://invite/v9?space=\(UUID().uuidString)&name=family&secret=\(secret)"
        XCTAssertThrowsError(try QRInvite.parse(url)) { error in
            XCTAssertEqual(error as? QRInviteError, .unsupportedVersion("v9"))
        }
    }

    func testRejectsInvalidSpaceID() {
        let url = "buttonapp://invite/v1?space=not-a-uuid&name=family&secret=\(secret)"
        XCTAssertThrowsError(try QRInvite.parse(url)) { error in
            XCTAssertEqual(error as? QRInviteError, .invalidSpaceID)
        }
    }

    func testRejectsEmptyName() {
        let url = "buttonapp://invite/v1?space=\(UUID().uuidString)&name=%20&secret=\(secret)"
        XCTAssertThrowsError(try QRInvite.parse(url)) { error in
            XCTAssertEqual(error as? QRInviteError, .invalidName)
        }
    }

    func testRejectsOverlongName() {
        let longName = String(repeating: "a", count: QRInvite.maxNameLength + 1)
        let url = "buttonapp://invite/v1?space=\(UUID().uuidString)&name=\(longName)&secret=\(secret)"
        XCTAssertThrowsError(try QRInvite.parse(url)) { error in
            XCTAssertEqual(error as? QRInviteError, .invalidName)
        }
    }

    func testRejectsBadSecret() {
        for badSecret in ["", "abc", String(repeating: "z", count: 32), secret.uppercased()] {
            let url = "buttonapp://invite/v1?space=\(UUID().uuidString)&name=family&secret=\(badSecret)"
            XCTAssertThrowsError(try QRInvite.parse(url), "secret: \(badSecret)") { error in
                XCTAssertEqual(error as? QRInviteError, .invalidSecret)
            }
        }
    }

    func testGeneratedSecretIsValid() {
        for _ in 0..<20 {
            XCTAssertTrue(QRInvite.isValidSecret(FamilySpace.makeSecret()))
        }
    }
}

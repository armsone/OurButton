import XCTest
@testable import OurButton

final class BluetoothCallCodecTests: XCTestCase {
    private let secret = "0123456789abcdef0123456789abcdef"

    func testEncryptedRoundTrip() throws {
        let event = CallEvent(kind: .dingDong, spaceID: UUID(), senderName: "엄마")
        let encrypted = try BluetoothCallCodec.seal(event, secret: secret)
        let decoded = try BluetoothCallCodec.open(encrypted, secret: secret)

        XCTAssertEqual(decoded.id, event.id)
        XCTAssertEqual(decoded.kind, .dingDong)
        XCTAssertEqual(decoded.spaceID, event.spaceID)
    }

    func testWrongFamilySecretCannotOpenEvent() throws {
        let event = CallEvent(kind: .quietAlert, spaceID: UUID(), senderName: "아빠")
        let encrypted = try BluetoothCallCodec.seal(event, secret: secret)

        XCTAssertThrowsError(try BluetoothCallCodec.open(
            encrypted,
            secret: "fedcba9876543210fedcba9876543210"
        ))
    }

    func testFragmentsReassembleOutOfOrder() throws {
        let event = CallEvent(kind: .dingDong, spaceID: UUID(), senderName: "가족")
        let fragments = try BluetoothCallCodec.fragments(
            for: event,
            secret: secret,
            maximumPayloadLength: 40
        )
        XCTAssertGreaterThan(fragments.count, 1)

        var reassembler = BluetoothCallReassembler()
        var combined: Data?
        for fragment in fragments.reversed() {
            combined = reassembler.append(fragment, peerID: "peer") ?? combined
        }

        let complete = try XCTUnwrap(combined)
        XCTAssertEqual(try BluetoothCallCodec.open(complete, secret: secret).id, event.id)
    }

    func testIncompleteFragmentsDoNotProduceEvent() throws {
        let event = CallEvent(kind: .dingDong, spaceID: UUID(), senderName: "가족")
        let fragments = try BluetoothCallCodec.fragments(
            for: event,
            secret: secret,
            maximumPayloadLength: 40
        )
        var reassembler = BluetoothCallReassembler()

        for fragment in fragments.dropLast() {
            XCTAssertNil(reassembler.append(fragment, peerID: "peer"))
        }
    }
}

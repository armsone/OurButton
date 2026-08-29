import XCTest
@testable import OurButton

final class CallEventCodingTests: XCTestCase {
    private let spaceID = UUID()

    func testDingDongRoundTrip() throws {
        let event = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "엄마")
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))
        XCTAssertEqual(decoded.id, event.id)
        XCTAssertEqual(decoded.kind, .dingDong)
        XCTAssertEqual(decoded.spaceID, spaceID)
        XCTAssertEqual(decoded.senderName, "엄마")
        XCTAssertNil(decoded.voiceData)
        // ISO8601은 초 단위 정밀도이므로 1초 이내로만 비교한다.
        XCTAssertEqual(decoded.sentAt.timeIntervalSince1970,
                       event.sentAt.timeIntervalSince1970, accuracy: 1.0)
    }

    func testQuietAlertRoundTrip() throws {
        let event = CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "엄마")
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))
        XCTAssertEqual(decoded.id, event.id)
        XCTAssertEqual(decoded.kind, .quietAlert)
        XCTAssertEqual(decoded.spaceID, spaceID)
        XCTAssertEqual(decoded.senderName, "엄마")
        XCTAssertNil(decoded.voiceData)
    }

    func testSirenRoundTrip() throws {
        let event = CallEvent(kind: .siren, spaceID: spaceID, senderName: "엄마")
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))
        XCTAssertEqual(decoded.kind, .siren)
        XCTAssertEqual(decoded.spaceID, spaceID)
        XCTAssertEqual(CallEvent.Kind.siren.rawValue, "siren")
    }

    func testTargetedCallRoundTripKeepsVersionOne() throws {
        let targetID = UUID()
        let event = CallEvent(
            kind: .dingDong,
            spaceID: spaceID,
            senderName: "아빠",
            targetID: targetID
        )
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))

        XCTAssertEqual(decoded.targetID, targetID)
        XCTAssertEqual(decoded.version, 1)
    }

    func testMultipleTargetsRoundTripKeepsEveryRecipient() throws {
        let targetIDs = [UUID(), UUID()]
        let event = CallEvent(
            kind: .dingDong,
            spaceID: spaceID,
            senderName: "아빠",
            targetID: UUID(uuidString: "00000000-0000-4000-8000-000000000000"),
            targetIDs: targetIDs
        )
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))

        XCTAssertEqual(decoded.targetIDs, targetIDs)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertTrue(decoded.isAddressed(to: targetIDs[1]))
        XCTAssertFalse(decoded.isAddressed(to: UUID()))
    }

    func testQuietAlertTitleDiffersFromDingDong() {
        XCTAssertNotEqual(CallEvent.Kind.quietAlert.title, CallEvent.Kind.dingDong.title)
        XCTAssertEqual(CallEvent.Kind.quietAlert.arrivalTitle, "톡톡이")
        XCTAssertEqual(CallEvent.Kind.dingDong.arrivalTitle, "띵동이")
        XCTAssertEqual(CallEvent.Kind.voiceMessage.arrivalTitle, "음성이")
    }

    func testVoiceMessageRoundTrip() throws {
        let voice = Data((0..<1024).map { UInt8($0 % 256) })
        let event = CallEvent(kind: .voiceMessage, spaceID: spaceID, senderName: "아빠", voiceData: voice)
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))
        XCTAssertEqual(decoded.kind, .voiceMessage)
        XCTAssertEqual(decoded.voiceData, voice)
    }

    func testAcknowledgeRoundTrip() throws {
        let originalID = UUID()
        let event = CallEvent(kind: .acknowledge, spaceID: spaceID, senderName: "첫째", ackFor: originalID)
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))
        XCTAssertEqual(decoded.kind, .acknowledge)
        XCTAssertEqual(decoded.ackFor, originalID)
    }

    func testPresenceRoundTripIncludesStableIdentityAndRole() throws {
        let senderID = UUID()
        let event = CallEvent(
            kind: .presence,
            spaceID: spaceID,
            senderName: "한지온",
            senderID: senderID,
            senderRole: .child
        )
        let decoded = try CallEventCoder.decode(try CallEventCoder.encode(event))

        XCTAssertEqual(decoded.kind, .presence)
        XCTAssertEqual(decoded.senderID, senderID)
        XCTAssertEqual(decoded.senderRole, .child)
    }

    func testVoiceMessageWithoutDataFailsToEncode() {
        let event = CallEvent(kind: .voiceMessage, spaceID: spaceID, senderName: "아빠")
        XCTAssertThrowsError(try CallEventCoder.encode(event)) { error in
            XCTAssertEqual(error as? CallEventCodingError, .missingVoiceData)
        }
    }

    func testOversizedVoiceDataFailsToEncode() {
        let big = Data(count: CallEvent.maxVoiceBytes + 1)
        let event = CallEvent(kind: .voiceMessage, spaceID: spaceID, senderName: "아빠", voiceData: big)
        XCTAssertThrowsError(try CallEventCoder.encode(event)) { error in
            XCTAssertEqual(error as? CallEventCodingError, .voiceDataTooLarge(big.count))
        }
    }

    func testEmptySenderNameFailsToEncode() {
        let event = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "  ")
        XCTAssertThrowsError(try CallEventCoder.encode(event)) { error in
            XCTAssertEqual(error as? CallEventCodingError, .emptySenderName)
        }
    }

    func testUnsupportedVersionFailsToDecode() throws {
        let event = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "엄마")
        let data = try CallEventCoder.encode(event)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["version"] = 99
        let tampered = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try CallEventCoder.decode(tampered)) { error in
            XCTAssertEqual(error as? CallEventCodingError, .unsupportedVersion(99))
        }
    }

    func testGarbageFailsToDecode() {
        XCTAssertThrowsError(try CallEventCoder.decode(Data("not json".utf8))) { error in
            XCTAssertEqual(error as? CallEventCodingError, .malformed)
        }
    }

    func testPayloadIsPlainJSON() throws {
        let event = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "엄마")
        let data = try CallEventCoder.encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "dingDong")
        XCTAssertEqual(json["spaceID"] as? String, spaceID.uuidString)
        XCTAssertEqual(json["version"] as? Int, 1)
    }

    func testQuietAlertKindEncodesAsDistinctRawValue() throws {
        let event = CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "엄마")
        let data = try CallEventCoder.encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "quietAlert")
    }
}

import XCTest
@testable import OurButton

final class KnownMemberStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KnownMemberStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testStableDeviceIDDeduplicatesAndSpacesStayIsolated() {
        let store = KnownMemberStore(directoryURL: directory)
        let firstSpace = UUID()
        let secondSpace = UUID()
        let deviceID = UUID()

        store.upsertAuthenticatedEvent(CallEvent(
            kind: .presence, spaceID: firstSpace, senderName: "대표",
            senderID: deviceID, senderRole: .parent
        ))
        store.upsertAuthenticatedEvent(CallEvent(
            kind: .presence, spaceID: firstSpace, senderName: "대표 새 이름",
            senderID: deviceID, senderRole: .general
        ))
        store.upsertAuthenticatedEvent(CallEvent(
            kind: .presence, spaceID: secondSpace, senderName: "별장 대표",
            senderID: deviceID, senderRole: .child
        ))
        store.upsertAuthenticatedEvent(CallEvent(
            kind: .presence, spaceID: firstSpace, senderName: "이름뿐",
            senderID: nil, senderRole: .parent
        ))

        XCTAssertEqual(store.members(in: firstSpace).count, 1)
        XCTAssertEqual(store.members(in: firstSpace).first?.name, "대표 새 이름")
        XCTAssertEqual(store.members(in: firstSpace).first?.role, .general)
        XCTAssertEqual(store.members(in: secondSpace).first?.name, "별장 대표")

        store.remove(spaceID: firstSpace)
        XCTAssertTrue(store.members(in: firstSpace).isEmpty)
        XCTAssertEqual(store.members(in: secondSpace).count, 1)
    }

    func testHistoryBackfillRequiresPersistedDeviceID() {
        let store = KnownMemberStore(directoryURL: directory)
        let spaceID = UUID()
        let deviceID = UUID()
        let history = [
            CallHistoryEntry(
                id: UUID(), spaceID: spaceID, kind: .quietAlert, direction: .sent,
                counterpartName: "모두", counterpartID: nil, counterpartRole: nil,
                date: .now, acknowledgedBy: ["대표", "이름만"],
                acknowledgementKeys: [deviceID.uuidString.lowercased(), "name:이름만"],
                intendedRecipientCount: 2, voiceFileName: nil
            )
        ]

        store.backfillAcknowledgedMembers(from: history)

        XCTAssertEqual(store.members(in: spaceID).map(\.deviceID), [deviceID])
        XCTAssertEqual(store.members(in: spaceID).first?.name, "대표")
        XCTAssertEqual(KnownMemberStore(directoryURL: directory).members(in: spaceID).count, 1)
    }
}

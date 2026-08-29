import XCTest
@testable import OurButton

final class PendingRemoteCallStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingRemoteCallStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testVoiceCallSurvivesRelaunchWithPayloadIntact() throws {
        let space = FamilySpace(name: "우리 집")
        let voice = Data((0..<4096).map { UInt8($0 % 251) })
        let event = CallEvent(kind: .voiceMessage, spaceID: space.id,
                              senderName: "엄마", voiceData: voice)
        let store = PendingRemoteCallStore(directoryURL: directory)

        XCTAssertTrue(store.enqueue(event: event, space: space))

        let relaunched = PendingRemoteCallStore(directoryURL: directory)
        XCTAssertEqual(relaunched.entries.count, 1)
        XCTAssertEqual(relaunched.entries.first?.event.id, event.id)
        XCTAssertEqual(relaunched.entries.first?.event.voiceData, voice)
        XCTAssertEqual(relaunched.entries.first?.space.secret, space.secret)
    }

    func testSameEventIDIsIdempotentAndSuccessfulRemovalPersists() throws {
        let space = FamilySpace(name: "우리 집")
        let event = CallEvent(kind: .dingDong, spaceID: space.id, senderName: "아빠")
        let store = PendingRemoteCallStore(directoryURL: directory)

        XCTAssertTrue(store.enqueue(event: event, space: space))
        XCTAssertTrue(store.enqueue(event: event, space: space))
        XCTAssertEqual(store.entries.map(\.id), [event.id])

        store.remove(id: event.id)
        XCTAssertTrue(PendingRemoteCallStore(directoryURL: directory).entries.isEmpty)
    }

    func testRejectsEventForDifferentSpace() {
        let storedSpace = FamilySpace(name: "우리 집")
        let event = CallEvent(kind: .dingDong, spaceID: UUID(), senderName: "아빠")
        let store = PendingRemoteCallStore(directoryURL: directory)

        XCTAssertFalse(store.enqueue(event: event, space: storedSpace))
        XCTAssertTrue(store.entries.isEmpty)
    }
}

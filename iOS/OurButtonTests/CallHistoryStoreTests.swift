import XCTest
@testable import OurButton

final class CallHistoryStoreTests: XCTestCase {
    private var directoryURL: URL!
    private let spaceID = UUID()

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CallHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    func testPersistsSentAndReceivedVoiceForReplay() throws {
        let sentVoice = Data(repeating: 0x11, count: 128)
        let receivedVoice = Data(repeating: 0x22, count: 256)
        let sent = CallEvent(kind: .voiceMessage, spaceID: spaceID,
                             senderName: "아빠", voiceData: sentVoice)
        let received = CallEvent(kind: .voiceMessage, spaceID: spaceID,
                                 senderName: "딸", voiceData: receivedVoice)
        let store = makeStore()

        store.recordSent(sent, targetName: "아들")
        store.recordReceived(received)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.entries.map(\.id), [received.id, sent.id])
        XCTAssertEqual(reloaded.voiceData(for: reloaded.entries[0]), receivedVoice)
        XCTAssertEqual(reloaded.voiceData(for: reloaded.entries[1]), sentVoice)
    }

    func testDuplicateEventIDIsRecordedOnce() {
        let event = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "엄마")
        let store = makeStore()

        store.recordReceived(event)
        store.recordReceived(event)

        XCTAssertEqual(store.entries.count, 1)
    }

    func testSirenIsKeptInHistory() {
        let event = CallEvent(kind: .siren, spaceID: spaceID, senderName: "엄마")
        let store = makeStore()
        store.recordReceived(event)

        XCTAssertEqual(makeStore().entries.first?.kind, .siren)
    }

    func testAcknowledgementUpdatesOnlySentEntryAndIsIdempotent() {
        let sent = CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "아빠")
        let received = CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "엄마")
        let store = makeStore()
        store.recordSent(sent, targetName: nil, intendedRecipientCount: 2)
        store.recordReceived(received)

        XCTAssertTrue(store.markAcknowledged(eventID: sent.id, by: "딸"))
        XCTAssertTrue(store.markAcknowledged(eventID: sent.id, by: "딸"))
        XCTAssertFalse(store.markAcknowledged(eventID: received.id, by: "아들"))
        XCTAssertEqual(store.entries.first(where: { $0.id == sent.id })?.acknowledgedBy, ["딸"])
        XCTAssertEqual(store.entries.first(where: { $0.id == sent.id })?.pendingRecipientCount, 1)
        XCTAssertEqual(store.entries.first(where: { $0.id == received.id })?.acknowledgedBy, [])
    }

    func testPendingRecipientCountHidesAtZero() throws {
        let sent = CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "아빠")
        let store = makeStore()
        store.recordSent(sent, targetName: "딸", intendedRecipientCount: 1)
        XCTAssertEqual(try XCTUnwrap(store.entries.first).pendingRecipientCount, 1)
        XCTAssertTrue(store.markAcknowledged(eventID: sent.id, by: "딸"))
        XCTAssertEqual(try XCTUnwrap(store.entries.first).pendingRecipientCount, 0)
    }

    func testDifferentDevicesWithSameNameEachReduceCount() throws {
        let sent = CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "아빠")
        let store = makeStore()
        store.recordSent(sent, targetName: nil, intendedRecipientCount: 2)
        XCTAssertTrue(store.markAcknowledged(eventID: sent.id, by: "가족", recipientID: UUID()))
        XCTAssertTrue(store.markAcknowledged(eventID: sent.id, by: "가족", recipientID: UUID()))
        XCTAssertEqual(try XCTUnwrap(store.entries.first).pendingRecipientCount, 0)
    }

    func testEntryAndVoiceLimitsRemoveOldestDataButKeepMetadata() {
        let store = makeStore(maxEntries: 3, maxVoiceEntries: 1)
        let first = CallEvent(kind: .voiceMessage, spaceID: spaceID,
                              senderName: "첫째", voiceData: Data([1]))
        let second = CallEvent(kind: .voiceMessage, spaceID: spaceID,
                               senderName: "둘째", voiceData: Data([2]))
        store.recordReceived(first)
        store.recordReceived(second)
        store.recordReceived(CallEvent(kind: .dingDong, spaceID: spaceID, senderName: "셋째"))
        store.recordReceived(CallEvent(kind: .quietAlert, spaceID: spaceID, senderName: "넷째"))

        XCTAssertEqual(store.entries.count, 3)
        XCTAssertNil(store.entries.first(where: { $0.id == first.id }))
        XCTAssertEqual(store.voiceData(for: try! XCTUnwrap(store.entries.first(where: { $0.id == second.id }))), Data([2]))
    }

    func testCorruptIndexLoadsAsEmptyAndClearRemovesVoice() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: directoryURL.appendingPathComponent("history.json"))
        let store = makeStore()
        XCTAssertTrue(store.entries.isEmpty)

        let voice = CallEvent(kind: .voiceMessage, spaceID: spaceID,
                              senderName: "아빠", voiceData: Data([7, 8, 9]))
        store.recordReceived(voice)
        let entry = try XCTUnwrap(store.entries.first)
        XCTAssertNotNil(store.voiceData(for: entry))
        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNil(store.voiceData(for: entry))
    }

    private func makeStore(maxEntries: Int = 20, maxVoiceEntries: Int = 10) -> CallHistoryStore {
        CallHistoryStore(directoryURL: directoryURL,
                         maxEntries: maxEntries,
                         maxVoiceEntries: maxVoiceEntries)
    }
}

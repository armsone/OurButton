import XCTest
@testable import OurButton

/// 가족 공간 참여·생성·전환이 로컬에 바로 저장되고 다시 실행해도 유지되는지 검증한다.
/// 데모 모드와 서버 미구성 상태로 만들어 근거리 전송·네트워크 없이 상태 흐름만 확인한다.
final class AppModelSpaceLifecycleTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var historyDirectory: URL!
    private let secret = "0123456789abcdef0123456789abcdef"

    override func setUpWithError() throws {
        suiteName = "AppModelSpaceLifecycleTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(true, forKey: "demoMode")
        historyDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: historyDirectory)
    }

    @MainActor
    func testJoiningValidInviteActivatesSpaceAndPersistsAcrossRelaunch() throws {
        let invited = FamilySpace(name: "우리 가족", secret: secret)
        let invite = try QRInvite.parse(QRInvite(space: invited).urlString)
        let model = makeModel()
        XCTAssertEqual(model.phase, .setup)

        model.join(invite: invite, memberName: " 첫째 ")

        XCTAssertEqual(model.space?.id, invited.id)
        XCTAssertEqual(model.space?.name, "우리 가족")
        XCTAssertEqual(model.space?.secret, secret)
        XCTAssertEqual(model.displayName, "첫째")
        XCTAssertEqual(model.phase, .roleSelection)
        XCTAssertEqual(model.roomMemberships.map(\.id), [invited.id])
        XCTAssertNil(model.errorMessage)

        model.select(role: .parent)
        XCTAssertEqual(model.phase, .home)

        let relaunched = makeModel()
        XCTAssertEqual(relaunched.space?.id, invited.id)
        XCTAssertEqual(relaunched.role, .parent)
        XCTAssertEqual(relaunched.displayName, "첫째")
        XCTAssertEqual(relaunched.phase, .home)
        XCTAssertEqual(relaunched.roomMemberships.map(\.id), [invited.id])
    }

    @MainActor
    func testCreatingSpaceActivatesNewSpace() throws {
        let model = makeModel()

        model.createSpace(named: "  안방  ", memberName: "엄마")

        let space = try XCTUnwrap(model.space)
        XCTAssertEqual(space.name, "안방")
        XCTAssertTrue(QRInvite.isValidSecret(space.secret))
        XCTAssertEqual(model.displayName, "엄마")
        XCTAssertEqual(model.phase, .roleSelection)
        XCTAssertEqual(model.roomMemberships.count, 1)
        XCTAssertEqual(model.roomMemberships.first?.space, space)
        XCTAssertNil(model.errorMessage)

        // 만든 공간의 초대 QR은 그대로 다른 기기가 읽을 수 있어야 한다.
        let invite = try QRInvite.parse(QRInvite(space: space).urlString)
        XCTAssertEqual(invite.spaceID, space.id)
        XCTAssertEqual(invite.secret, space.secret)

        let relaunched = makeModel()
        XCTAssertEqual(relaunched.space?.id, space.id)
        XCTAssertEqual(relaunched.phase, .roleSelection)
    }

    @MainActor
    func testTwoSpacesStayAddressableAndSwitchPersistsAcrossRelaunch() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "엄마")
        let first = try XCTUnwrap(model.space)
        model.select(role: .parent)

        let invite = QRInvite(spaceID: UUID(), spaceName: "시골 집", secret: secret)
        model.join(invite: invite, memberName: "큰딸")
        XCTAssertEqual(model.space?.id, invite.spaceID)
        XCTAssertEqual(model.phase, .roleSelection)
        model.select(role: .parent)

        XCTAssertEqual(Set(model.roomMemberships.map(\.id)), [first.id, invite.spaceID])
        let firstMembership = try XCTUnwrap(model.roomMemberships.first { $0.id == first.id })
        XCTAssertEqual(firstMembership.space, first)
        XCTAssertEqual(firstMembership.role, .parent)
        XCTAssertEqual(firstMembership.displayName, "엄마")

        model.switchRoom(to: first.id)

        XCTAssertEqual(model.space, first)
        XCTAssertEqual(model.role, .parent)
        XCTAssertEqual(model.displayName, "엄마")
        XCTAssertEqual(model.phase, .home)
        XCTAssertEqual(Set(model.roomMemberships.map(\.id)), [first.id, invite.spaceID])
        let secondMembership = try XCTUnwrap(model.roomMemberships.first { $0.id == invite.spaceID })
        XCTAssertEqual(secondMembership.space.secret, secret)
        XCTAssertEqual(secondMembership.role, .parent)
        XCTAssertEqual(secondMembership.displayName, "큰딸")

        let relaunched = makeModel()
        XCTAssertEqual(relaunched.space?.id, first.id)
        XCTAssertEqual(relaunched.role, .parent)
        XCTAssertEqual(relaunched.displayName, "엄마")
        XCTAssertEqual(relaunched.phase, .home)
        XCTAssertEqual(Set(relaunched.roomMemberships.map(\.id)), [first.id, invite.spaceID])
        XCTAssertEqual(relaunched.roomMemberships.first { $0.id == invite.spaceID }?.role, .parent)

        relaunched.switchRoom(to: invite.spaceID)
        XCTAssertEqual(relaunched.space?.id, invite.spaceID)
        XCTAssertEqual(relaunched.displayName, "큰딸")
        XCTAssertEqual(relaunched.phase, .home)
        XCTAssertEqual(makeModel().space?.id, invite.spaceID)
    }

    @MainActor
    func testRejoiningKnownSpaceKeepsRoleAndOtherSpaces() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "엄마")
        let first = try XCTUnwrap(model.space)
        model.select(role: .parent)
        let second = QRInvite(spaceID: UUID(), spaceName: "시골 집", secret: secret)
        model.join(invite: second, memberName: "큰딸")
        XCTAssertEqual(model.phase, .roleSelection)

        model.join(invite: QRInvite(space: first), memberName: "엄마")

        XCTAssertEqual(model.space?.id, first.id)
        XCTAssertEqual(model.role, .parent)
        XCTAssertEqual(model.phase, .home)
        XCTAssertEqual(Set(model.roomMemberships.map(\.id)), [first.id, second.spaceID])
        XCTAssertNil(model.roomMemberships.first { $0.id == second.spaceID }?.role)
        XCTAssertEqual(makeModel().role, .parent)
    }

    @MainActor
    func testRelaunchRestoresSavedSpaceWhenActiveSpaceRecordIsMissing() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "엄마")
        let space = try XCTUnwrap(model.space)
        model.select(role: .parent)

        defaults.removeObject(forKey: "familySpace")
        defaults.removeObject(forKey: "familyRole")

        let relaunched = makeModel()
        XCTAssertEqual(relaunched.space?.id, space.id)
        XCTAssertEqual(relaunched.role, .parent)
        XCTAssertEqual(relaunched.displayName, "엄마")
        XCTAssertEqual(relaunched.phase, .home)
        XCTAssertEqual(relaunched.roomMemberships.map(\.id), [space.id])
    }

    @MainActor
    func testInvalidVoicePayloadDoesNotReportSuccessOrStartCooldown() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "아이")
        model.select(role: .child)

        let didSend = model.sendVoiceMessage(Data(count: CallEvent.maxVoiceBytes + 1))

        XCTAssertFalse(didSend)
        XCTAssertEqual(model.callCooldownRemainingSeconds, 0)
        XCTAssertTrue(model.callHistory.isEmpty)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor
    func testNotificationMuteIsIndependentPerSpaceAndPersistsUntilRetoggled() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "엄마")
        let firstID = try XCTUnwrap(model.space?.id)
        model.select(role: .parent)

        model.toggleCurrentDeviceNotifications()
        XCTAssertTrue(model.isCurrentDeviceNotificationMuted)
        XCTAssertEqual(model.notificationMuteSyncState, .waitingForConnection)
        XCTAssertEqual(model.membersInCurrentSpace.first(where: \.isCurrentDevice)?.notificationsMuted, true)

        let secondInvite = QRInvite(spaceID: UUID(), spaceName: "별장", secret: secret)
        model.join(invite: secondInvite, memberName: "엄마")
        model.select(role: .parent)
        XCTAssertFalse(model.isCurrentDeviceNotificationMuted)

        model.switchRoom(to: firstID)
        XCTAssertTrue(model.isCurrentDeviceNotificationMuted)
        XCTAssertEqual(model.notificationMuteSyncState, .waitingForConnection)

        let relaunched = makeModel()
        XCTAssertTrue(relaunched.isCurrentDeviceNotificationMuted)
        relaunched.toggleCurrentDeviceNotifications()
        XCTAssertFalse(relaunched.isCurrentDeviceNotificationMuted)
        XCTAssertEqual(makeModel().isCurrentDeviceNotificationMuted, false)
    }

    @MainActor
    func testRepeatedActivationKeepsPendingMuteWithoutGlobalErrorModal() {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "엄마")
        model.select(role: .parent)
        model.toggleCurrentDeviceNotifications()

        for _ in 0..<3 {
            model.applicationDidBecomeActive()
        }

        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isCurrentDeviceNotificationMuted)
        XCTAssertEqual(model.notificationMuteSyncState, .waitingForConnection)

        let relaunched = makeModel()
        XCTAssertNil(relaunched.errorMessage)
        XCTAssertTrue(relaunched.isCurrentDeviceNotificationMuted)
        XCTAssertEqual(relaunched.notificationMuteSyncState, .waitingForConnection)
    }

    @MainActor
    func testAuthoritativeRosterShowsAllThreeDevicesAndRejectsOldSpaceResponse() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "대표 아이폰")
        model.select(role: .general)
        let firstSpaceID = try XCTUnwrap(model.space?.id)
        let ownID = try XCTUnwrap(model.membersInCurrentSpace.first(where: \.isCurrentDevice)?.id)
        let secondID = UUID()
        let thirdID = UUID()
        let longName = "거실에 두고 사용하는 대표 아이폰"

        model.applyRemoteMembers([
            RemoteFamilyMember(deviceID: ownID, name: "대표 아이폰", role: .general, notificationsMuted: false),
            RemoteFamilyMember(deviceID: secondID, name: longName, role: .parent, notificationsMuted: false),
            RemoteFamilyMember(deviceID: thirdID, name: "아이 방 아이폰", role: .child, notificationsMuted: true),
            RemoteFamilyMember(deviceID: thirdID, name: "아이 방 아이폰", role: .child, notificationsMuted: true)
        ], for: firstSpaceID)

        XCTAssertEqual(Set(model.membersInCurrentSpace.map(\.id)), Set([ownID, secondID, thirdID]))
        XCTAssertEqual(model.durableMemberCount, 3)
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == secondID })?.name, longName)
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == thirdID })?.notificationsMuted, true)
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == secondID })?.isLive, false)

        model.join(invite: QRInvite(spaceID: UUID(), spaceName: "별장", secret: secret), memberName: "대표 아이폰")
        model.select(role: .general)
        model.applyRemoteMembers([
            RemoteFamilyMember(deviceID: secondID, name: "오래된 응답", role: .parent, notificationsMuted: false)
        ], for: firstSpaceID)

        XCTAssertEqual(model.durableMemberCount, 1)
        XCTAssertFalse(model.membersInCurrentSpace.contains(where: { $0.id == secondID }))
    }

    @MainActor
    func testGeneralRoleUsesParentExperienceAndPersists() {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "가족")
        model.select(role: .general)

        XCTAssertTrue(FamilyRole.general.usesParentExperience)
        XCTAssertEqual(FamilyRole.general.title, "일반")
        XCTAssertEqual(model.phase, .home)
        XCTAssertEqual(model.role, .general)
        XCTAssertFalse(model.isCallCooldownActive)
        XCTAssertEqual(makeModel().role, .general)
    }

    @MainActor
    func testOfflineTargetedCallQueuesWithoutGlobalModal() throws {
        defaults.set(false, forKey: "demoMode")
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "대표 아이폰")
        model.select(role: .parent)
        let spaceID = try XCTUnwrap(model.space?.id)
        let targetID = UUID()
        model.applyRemoteMembers([
            RemoteFamilyMember(deviceID: targetID, name: "아이 방 아이폰", role: .child, notificationsMuted: false)
        ], for: spaceID)
        let target = try XCTUnwrap(model.membersInCurrentSpace.first(where: { $0.id == targetID }))
        model.toggleRecipient(target)

        XCTAssertTrue(model.sendQuietAlert(to: model.selectedRecipients))
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.lastCallActivity?.message.contains("전송 대기") == true)

        let pending = PendingRemoteCallStore(directoryURL: historyDirectory).entries
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.event.targetID, targetID)
    }

    @MainActor
    func testAuthenticatedKnownMemberPersistsAcrossDisconnectAndRelaunch() throws {
        let model = makeModel()
        model.createSpace(named: "우리 집", memberName: "대표 아이폰")
        model.select(role: .parent)
        let spaceID = try XCTUnwrap(model.space?.id)
        let memberID = UUID()
        let presence = CallEvent(
            kind: .presence,
            spaceID: spaceID,
            senderName: "대표",
            senderID: memberID,
            senderRole: .parent
        )

        model.applyAuthenticatedMemberEvent(presence)
        XCTAssertEqual(model.durableMemberCount, 2)
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == memberID })?.isLive, true)

        model.markAllNearbyDisconnected()
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == memberID })?.name, "대표")
        XCTAssertEqual(model.membersInCurrentSpace.first(where: { $0.id == memberID })?.isLive, false)

        let relaunched = makeModel()
        XCTAssertEqual(relaunched.membersInCurrentSpace.first(where: { $0.id == memberID })?.name, "대표")
        XCTAssertEqual(relaunched.membersInCurrentSpace.first(where: { $0.id == memberID })?.isLive, false)

        relaunched.applyAuthenticatedMemberEvent(CallEvent(
            kind: .presence,
            spaceID: UUID(),
            senderName: "다른 공간 이름",
            senderID: memberID,
            senderRole: .child
        ))
        XCTAssertEqual(relaunched.membersInCurrentSpace.first(where: { $0.id == memberID })?.name, "대표")

        relaunched.applyRemoteMembers([
            RemoteFamilyMember(
                deviceID: memberID,
                name: "대표 새 이름",
                role: .general,
                notificationsMuted: true
            )
        ], for: spaceID)
        let reconciled = try XCTUnwrap(relaunched.membersInCurrentSpace.first(where: { $0.id == memberID }))
        XCTAssertEqual(reconciled.name, "대표 새 이름")
        XCTAssertEqual(reconciled.role, .general)
        XCTAssertEqual(reconciled.notificationsMuted, true)
    }

    @MainActor
    func testHomeRefreshUsesThirtySecondClockAndCancelsWhenHidden() async throws {
        let probe = RefreshSleepProbe()
        let model = makeModel(homeRefreshSleep: { duration in
            await probe.record(duration)
            throw CancellationError()
        })
        model.createSpace(named: "우리 집", memberName: "대표 아이폰")
        model.select(role: .parent)

        model.homeDidAppear()
        for _ in 0..<10 where await probe.durations().isEmpty {
            await Task.yield()
        }
        let firstDurations = await probe.durations()
        XCTAssertEqual(firstDurations, [.seconds(30)])

        model.homeDidDisappear()
        await Task.yield()
        let finalDurations = await probe.durations()
        XCTAssertEqual(finalDurations.count, 1)
    }

    @MainActor
    private func makeModel(
        homeRefreshSleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) -> AppModel {
        AppModel(defaults: defaults,
                 historyStore: CallHistoryStore(directoryURL: historyDirectory),
                 pendingRemoteCallStore: PendingRemoteCallStore(directoryURL: historyDirectory),
                 knownMemberStore: KnownMemberStore(directoryURL: historyDirectory),
                 homeRefreshSleep: homeRefreshSleep,
                 backendConfiguration: BackendConfiguration(baseURL: nil))
    }
}

private actor RefreshSleepProbe {
    private var recordedDurations: [Duration] = []

    func record(_ duration: Duration) {
        recordedDurations.append(duration)
    }

    func durations() -> [Duration] {
        recordedDurations
    }
}

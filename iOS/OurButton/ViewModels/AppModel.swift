import Foundation
import Observation
import UIKit
import WidgetKit

/// 앱 전역 상태. 화면 단계, 가족 공간·역할 영속화, 전송 계층 연결을 담당한다.
@MainActor
@Observable
final class AppModel {
    struct CallActivity: Equatable {
        enum Kind: Equatable { case queued, acknowledged }
        let kind: Kind
        let message: String
    }

    enum Phase: Equatable {
        case setup
        case roleSelection
        case home
    }

    enum NotificationMuteSyncState: Equatable {
        case synced
        case syncing
        case waitingForConnection
    }

    // MARK: - 영속 상태
    private(set) var space: FamilySpace?
    private(set) var role: FamilyRole?
    private(set) var roomMemberships: [FamilyRoomMembership] = []
    var displayName: String {
        didSet {
            defaults.set(displayName, forKey: Keys.displayName)
            updateActiveMembership()
            registerRemoteDeviceIfPossible()
        }
    }
    var isDemoMode: Bool {
        didSet {
            defaults.set(isDemoMode, forKey: Keys.demoMode)
            restartTransport()
        }
    }

    // MARK: - 실행 상태
    private(set) var transportStatus: TransportStatus = .idle
    private(set) var incomingEvent: CallEvent?
    private(set) var lastCallActivity: CallActivity?
    private(set) var nearbyMembers: [NearbyFamilyMember] = []
    private(set) var remoteMembers: [NearbyFamilyMember] = []
    private(set) var knownMembers: [NearbyFamilyMember] = []
    private(set) var callHistory: [CallHistoryEntry] = []
    private(set) var callCooldownRemainingSeconds = 0
    private(set) var quietAlertHoldRemainingSeconds = 0
    private(set) var notificationMuteSyncState: NotificationMuteSyncState = .synced
    var selectedTargetIDs: Set<UUID> = []
    var isWidgetVoiceComposerPresented = false
    var errorMessage: String?

    let backendConfiguration: BackendConfiguration
    let push = PushRegistrationService.shared
    let dingDongPlayer = DingDongPlayer()
    let voiceMessagePlayer = VoiceMessagePlayer()
    let flashAlert = FlashAlertService()

    private let multipeer = MultipeerTransport()
    private let bluetooth = BluetoothTransport()
    private let demo = LocalDemoTransport()
    private let localNotifications = LocalCallNotificationService()
    private let historyStore: CallHistoryStore
    private let pendingRemoteCallStore: PendingRemoteCallStore
    private let knownMemberStore: KnownMemberStore
    private let homeRefreshSleep: @Sendable (Duration) async throws -> Void
    private let defaults: UserDefaults
    private let deviceID: UUID
    private var recentlyReceived: [UUID: Date] = [:]
    private var sentCallIDs: [UUID: Date] = [:]
    private var incomingDismissTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var quietAlertHoldTask: Task<Void, Never>?
    private var quietAlertHoldSirenTriggered = false
    private var callCooldown = CallCooldownGate(duration: 10)
    private var callCooldownTask: Task<Void, Never>?
    /// 위젯 쿨다운 저장소에 지금 이 기기가 쥐고 있는 예약(방 ID와 소유 토큰). 실패 롤백은
    /// 다시 self.space를 읽지 않고 이 값만 사용해, 그사이 활성 방이 바뀌거나 다른 요청이
    /// 새로 예약한 경우를 건드리지 않는다.
    private var activeWidgetCooldownReservation: (roomID: UUID, claim: UUID)?
    private var remoteDeliveryTasks: [UUID: Task<Void, Never>] = [:]
    private var notificationMuteTasks: [UUID: Task<Void, Never>] = [:]
    private var inboxPollTasks: [UUID: Task<Void, Never>] = [:]
    private var remoteRegistrationTask: Task<Void, Never>?
    private var pendingRegistrationTokenHex: String?
    private var remoteMembersRefreshTask: Task<Void, Never>?
    private var remoteMembersRefreshID: UUID?
    private var homeRefreshTask: Task<Void, Never>?
    private var isHomeVisible = false

    static let homeRefreshInterval: Duration = .seconds(30)

    private enum Keys {
        static let space = "familySpace"
        static let role = "familyRole"
        static let roomMemberships = "familyRoomMemberships"
        static let displayName = "displayName"
        static let demoMode = "demoMode"
        static let deviceID = "deviceID"
        static let pendingVoiceEventID = "pendingVoiceEventID"
        static let pendingVoiceReferences = "pendingVoiceReferences"
        static let pendingNotificationMuteChanges = "pendingNotificationMuteChanges"
        static let inboxCursors = "remoteEventInboxCursors"
    }

    var phase: Phase {
        if space == nil { return .setup }
        if role == nil { return .roleSelection }
        return .home
    }

    var activeTransport: CallTransport { isDemoMode ? demo : multipeer }

    var isCallCooldownActive: Bool { role == .child && callCooldownRemainingSeconds > 0 }

    var membersInCurrentSpace: [NearbyFamilyMember] {
        let own = NearbyFamilyMember(
            id: deviceID,
            name: displayName.isEmpty ? "이 기기" : displayName,
            role: role,
            notificationsMuted: isCurrentDeviceNotificationMuted,
            lastSeen: .now,
            isCurrentDevice: true,
            isLive: true
        )
        let cutoff = Date.now.addingTimeInterval(-600)
        let nearby = nearbyMembers.filter { $0.lastSeen > cutoff }
        let knownByID = Dictionary(uniqueKeysWithValues: knownMembers.map { ($0.id, $0) })
        let remoteByID = Dictionary(uniqueKeysWithValues: remoteMembers.map { ($0.id, $0) })
        let durable = knownByID.merging(remoteByID) { known, remote in
            // 서버 응답은 이름·역할·알림 상태의 최종 권위이며, 영구 known 상태는 누락된 행만 보완합니다.
            var combined = remote
            combined.isLive = known.isLive
            combined.lastSeen = max(known.lastSeen, remote.lastSeen)
            return combined
        }
        let merged = durable.merging(Dictionary(uniqueKeysWithValues: nearby.map { ($0.id, $0) })) {
            durable, nearby in
            // BLE는 연결 상태와 최근 시각만 보태고 내구 정보는 지우거나 덮지 않습니다.
            var combined = durable
            combined.lastSeen = max(durable.lastSeen, nearby.lastSeen)
            combined.isLive = true
            return combined
        }
        return ([own] + merged.values)
            .sorted {
                if $0.isCurrentDevice != $1.isCurrentDevice { return $0.isCurrentDevice }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    var selectedRecipients: [NearbyFamilyMember] {
        membersInCurrentSpace.filter { selectedTargetIDs.contains($0.id) && !$0.isCurrentDevice }
    }

    /// 서버에 등록된 구성원 수입니다. 현재 근거리 연결 수와 별도로 표시합니다.
    var durableMemberCount: Int { space == nil ? 0 : 1 + Set(knownMembers.map(\.id) + remoteMembers.map(\.id)).count }

    var isCurrentDeviceNotificationMuted: Bool {
        guard let spaceID = space?.id else { return false }
        return roomMemberships.first(where: { $0.id == spaceID })?.areNotificationsMuted ?? false
    }

    var selectedRecipientNames: String? {
        let names = selectedRecipients.map(\.name)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private func recipientNames(_ recipients: [NearbyFamilyMember]) -> String? {
        let names = recipients.map(\.name)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    init(defaults: UserDefaults = .standard,
         historyStore: CallHistoryStore = CallHistoryStore(),
         pendingRemoteCallStore: PendingRemoteCallStore = PendingRemoteCallStore(),
         knownMemberStore: KnownMemberStore = KnownMemberStore(),
         homeRefreshSleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
             try await Task.sleep(for: duration)
         },
         backendConfiguration: BackendConfiguration = BackendConfiguration.load()) {
        self.defaults = defaults
        self.historyStore = historyStore
        self.pendingRemoteCallStore = pendingRemoteCallStore
        self.knownMemberStore = knownMemberStore
        self.homeRefreshSleep = homeRefreshSleep
        self.backendConfiguration = backendConfiguration
        if let storedID = defaults.string(forKey: Keys.deviceID),
           let parsedID = UUID(uuidString: storedID) {
            self.deviceID = parsedID
        } else {
            let newID = UUID()
            self.deviceID = newID
            defaults.set(newID.uuidString, forKey: Keys.deviceID)
        }
        self.displayName = defaults.string(forKey: Keys.displayName) ?? ""
        self.isDemoMode = defaults.bool(forKey: Keys.demoMode)
        if let data = defaults.data(forKey: Keys.space) {
            self.space = try? JSONDecoder().decode(FamilySpace.self, from: data)
        }
        if let raw = defaults.string(forKey: Keys.role) {
            self.role = FamilyRole(rawValue: raw)
        }
        if let data = defaults.data(forKey: Keys.roomMemberships),
           let decoded = try? JSONDecoder().decode([FamilyRoomMembership].self, from: data) {
            self.roomMemberships = decoded
            if let activeSpace = self.space {
                if let membership = decoded.first(where: { $0.space.id == activeSpace.id }) {
                    self.space = membership.space
                    self.role = membership.role
                    self.displayName = membership.displayName
                } else {
                    // 활성 공간이 목록에서 빠져 있으면 다시 등록해 다른 공간에 참여해도 잃지 않는다.
                    self.roomMemberships.append(FamilyRoomMembership(
                        space: activeSpace,
                        displayName: self.displayName,
                        role: self.role
                    ))
                    persistMemberships()
                }
            } else if let membership = decoded.first {
                // 활성 공간 기록만 사라진 경우 저장된 공간을 되살려 설정 화면으로 돌아가지 않게 한다.
                self.space = membership.space
                self.role = membership.role
                self.displayName = membership.displayName
                persistActiveSpace(membership.space, role: membership.role)
            }
        } else if let space = self.space {
            self.roomMemberships = [FamilyRoomMembership(
                space: space,
                displayName: self.displayName,
                role: self.role
            )]
            persistMemberships()
        }
        knownMemberStore.backfillAcknowledgedMembers(from: historyStore.entries)
        self.knownMembers = Self.loadKnownMembers(
            from: knownMemberStore,
            spaceID: space?.id,
            excluding: deviceID
        )
        self.callHistory = historyStore.entries.filter { $0.spaceID == space?.id }
        wireTransport(multipeer)
        wireTransport(bluetooth)
        wireTransport(demo)
        push.onTokenChange = { [weak self] token in
            self?.registerRemoteDevice(tokenHex: token)
        }
        RemoteNotificationRouter.handler = { [weak self] reference in
            await self?.receiveRemoteEvent(reference) ?? .notHandled
        }
        restartTransport()
        registerRemoteDeviceIfPossible()
        retryPendingRemoteCalls()
        synchronizeAllPendingNotificationMutes()
        refreshNotificationMuteSyncState()
        mirrorStateForWidget()
        if role == .child {
            localNotifications.requestAuthorization()
        }
    }

    // MARK: - 설정 흐름

    func createSpace(named name: String, memberName: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let space = FamilySpace(name: String(trimmedName.prefix(QRInvite.maxNameLength)))
        setSpace(space, memberName: normalizedDisplayName(memberName))
    }

    func join(invite: QRInvite, memberName: String) {
        setSpace(invite.space, memberName: normalizedDisplayName(memberName))
    }

    func select(role: FamilyRole) {
        self.role = role
        reloadKnownMembers()
        defaults.set(role.rawValue, forKey: Keys.role)
        updateActiveMembership()
        if role.usesParentExperience {
            callCooldownTask?.cancel()
            callCooldown.reset()
            callCooldownRemainingSeconds = 0
        }
        if role == .child {
            localNotifications.requestAuthorization()
        }
        startPresenceBroadcasting()
        registerRemoteDeviceIfPossible()
    }

    /// 공간은 유지한 채 역할 선택 화면으로 되돌아간다.
    func leaveRoleOnly() {
        presenceTask?.cancel()
        cancelInboxPolling()
        quietAlertHoldTask?.cancel()
        quietAlertHoldRemainingSeconds = 0
        role = nil
        nearbyMembers = []
        remoteMembers = []
        defaults.removeObject(forKey: Keys.role)
        updateActiveMembership()
    }

    func switchRoom(to id: UUID) {
        guard let membership = roomMemberships.first(where: { $0.id == id }),
              membership.id != space?.id else { return }
        activate(membership)
    }

    func toggleCurrentDeviceNotifications() {
        guard let spaceID = space?.id,
              let index = roomMemberships.firstIndex(where: { $0.id == spaceID }) else { return }
        let shouldMute = !roomMemberships[index].areNotificationsMuted
        roomMemberships[index].notificationsMuted = shouldMute
        persistMemberships()
        setPendingNotificationMute(shouldMute, spaceID: spaceID)
        notificationMuteTasks[spaceID]?.cancel()
        notificationMuteTasks[spaceID] = nil
        notificationMuteSyncState = .syncing
        if shouldMute {
            incomingDismissTask?.cancel()
            incomingEvent = nil
            dingDongPlayer.stop()
            voiceMessagePlayer.stop()
            localNotifications.clearDeliveredCalls(spaceID: spaceID)
        }
        synchronizePendingNotificationMute(spaceID: spaceID)
    }

    func leaveSpace(preserveHistory: Bool = false) {
        incomingDismissTask?.cancel()
        presenceTask?.cancel()
        quietAlertHoldTask?.cancel()
        quietAlertHoldRemainingSeconds = 0
        callCooldownTask?.cancel()
        callCooldown.reset()
        callCooldownRemainingSeconds = 0
        dingDongPlayer.stop()
        voiceMessagePlayer.stop()
        let leavingSpaceID = space?.id
        if let leavingSpaceID {
            inboxPollTasks[leavingSpaceID]?.cancel()
            inboxPollTasks[leavingSpaceID] = nil
            removeInboxCursor(spaceID: leavingSpaceID)
            roomMemberships.removeAll { $0.id == leavingSpaceID }
            if !preserveHistory { historyStore.clear(spaceID: leavingSpaceID) }
            knownMemberStore.remove(spaceID: leavingSpaceID)
        }
        space = nil
        role = nil
        incomingEvent = nil
        lastCallActivity = nil
        selectedTargetIDs = []
        sentCallIDs = [:]
        nearbyMembers = []
        remoteMembers = []
        knownMembers = []
        callHistory = []
        defaults.removeObject(forKey: Keys.space)
        defaults.removeObject(forKey: Keys.role)
        defaults.removeObject(forKey: Keys.pendingVoiceEventID)
        removePendingVoiceReferences(spaceID: leavingSpaceID)
        removePendingNotificationMute(spaceID: leavingSpaceID)
        persistMemberships()
        if let next = roomMemberships.first {
            activate(next)
        } else {
            restartTransport()
        }
    }

    /// 새 공간을 만들거나 초대로 참여하면 즉시 현재 공간으로 저장한다.
    /// 이미 저장된 공간에 다시 참여하는 경우에는 고른 역할을 그대로 유지한다.
    private func setSpace(_ space: FamilySpace, memberName: String) {
        let knownRole = roomMemberships
            .first { $0.id == space.id && $0.space.secret == space.secret }?
            .role
        self.space = space
        self.role = knownRole
        self.displayName = memberName
        updateActiveMembership()
        persistActiveSpace(space, role: knownRole)
        selectedTargetIDs = []
        nearbyMembers = []
        remoteMembers = []
        reloadKnownMembers()
        refreshCallHistory()
        restartTransport()
        registerRemoteDeviceIfPossible()
        retryPendingRemoteCalls()
        synchronizeAllPendingNotificationMutes()
        playPendingVoiceIfNeeded()
        refreshNotificationMuteSyncState()
    }

    private func activate(_ membership: FamilyRoomMembership) {
        space = membership.space
        role = membership.role
        displayName = membership.displayName
        persistActiveSpace(membership.space, role: membership.role)
        selectedTargetIDs = []
        nearbyMembers = []
        remoteMembers = []
        reloadKnownMembers()
        refreshCallHistory()
        restartTransport()
        registerRemoteDeviceIfPossible()
        retryPendingRemoteCalls()
        synchronizeAllPendingNotificationMutes()
        playPendingVoiceIfNeeded()
        refreshNotificationMuteSyncState()
    }

    /// 현재 공간과 역할은 푸시 토큰이나 서버 응답과 무관하게 로컬에만 바로 저장한다.
    private func persistActiveSpace(_ space: FamilySpace, role: FamilyRole?) {
        if let data = try? JSONEncoder().encode(space) {
            defaults.set(data, forKey: Keys.space)
        }
        if let role {
            defaults.set(role.rawValue, forKey: Keys.role)
        } else {
            defaults.removeObject(forKey: Keys.role)
        }
        mirrorStateForWidget()
    }

    private func updateActiveMembership() {
        guard let space else { return }
        let savedMute = roomMemberships.first(where: { $0.id == space.id })?.notificationsMuted
        let membership = FamilyRoomMembership(
            space: space,
            displayName: displayName,
            role: role,
            notificationsMuted: savedMute
        )
        if let index = roomMemberships.firstIndex(where: { $0.id == space.id }) {
            roomMemberships[index] = membership
        } else {
            roomMemberships.append(membership)
        }
        persistMemberships()
    }

    private func persistMemberships() {
        guard let data = try? JSONEncoder().encode(roomMemberships) else { return }
        defaults.set(data, forKey: Keys.roomMemberships)
        mirrorStateForWidget()
    }

    /// 위젯이 방 선택과 띵동 전송에 쓰는 정보를 App Group 컨테이너에 복제한다.
    /// 방 목록·활성 방·백엔드 주소가 실제로 바뀐 경우에만 위젯 타임라인을 갱신한다.
    private func mirrorStateForWidget() {
        let state = WidgetSharedState(
            rooms: roomMemberships.map { membership in
                WidgetRoomInfo(id: membership.space.id,
                               name: membership.space.name,
                               secret: membership.space.secret,
                               displayName: membership.displayName,
                               role: membership.role?.rawValue)
            },
            activeRoomID: space?.id,
            deviceID: deviceID,
            backendURLString: backendConfiguration.baseURL?.absoluteString
        )
        if WidgetSharedStore.save(state) {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func normalizedDisplayName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
    }

    // MARK: - 전송

    private func wireTransport(_ transport: CallTransport) {
        transport.onEvent = { [weak self] event in self?.handleIncoming(event) }
        transport.onStatusChange = { [weak self] status in
            guard let self else { return }
            self.updateTransportStatus()
            self.pollAllInboxes()
        }
    }

    private func restartTransport() {
        presenceTask?.cancel()
        multipeer.stop()
        bluetooth.stop()
        demo.stop()
        guard let space else {
            transportStatus = .idle
            return
        }
        let name = displayName.isEmpty ? "가족" : displayName
        if isDemoMode {
            demo.start(space: space, displayName: name)
        } else {
            multipeer.start(space: space, displayName: name)
            bluetooth.start(space: space, displayName: name)
        }
        updateTransportStatus()
        startPresenceBroadcasting()
    }

    private func startPresenceBroadcasting() {
        presenceTask?.cancel()
        guard space != nil, role != nil, !isDemoMode else { return }
        sendPresence()
        refreshRemoteMembers()
        pollAllInboxes()
        presenceTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { return }
                self.sendPresence()
                ticks += 1
                if ticks.isMultiple(of: 8) {
                    self.retryPendingRemoteCalls()
                    self.synchronizeAllPendingNotificationMutes()
                    self.pollAllInboxes()
                }
            }
        }
    }

    private func sendPresence() {
        sendEvent(kind: .presence, reportErrors: false)
    }

    private func updateTransportStatus() {
        if isDemoMode {
            transportStatus = demo.status
            return
        }
        let connectedCounts = [multipeer.status, bluetooth.status].compactMap { status -> Int? in
            if case .connected(let count) = status { return count }
            return nil
        }
        if let count = connectedCounts.max() {
            transportStatus = .connected(peerCount: count)
        } else if space != nil {
            transportStatus = .searching
            markAllNearbyDisconnected()
        } else {
            transportStatus = .idle
            markAllNearbyDisconnected()
        }
    }

    /// 연결 종료는 live 표시만 내리고 영구 known 카드는 보존합니다.
    func markAllNearbyDisconnected() {
        nearbyMembers = []
    }

    @discardableResult
    func sendQuietAlert(to recipients: [NearbyFamilyMember] = []) -> Bool {
        sendEvent(kind: .quietAlert, targetIDs: recipients.map(\.id), targetName: recipientNames(recipients))
    }

    func beginQuietAlertHold() {
        quietAlertHoldTask?.cancel()
        quietAlertHoldSirenTriggered = false
        quietAlertHoldRemainingSeconds = 5
        quietAlertHoldTask = Task { [weak self] in
            for remaining in stride(from: 4, through: 1, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.quietAlertHoldRemainingSeconds = remaining
            }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.quietAlertHoldRemainingSeconds = 0
            self.quietAlertHoldSirenTriggered = true
            _ = self.sendSiren(to: self.selectedRecipients)
        }
    }

    func endQuietAlertHold() {
        quietAlertHoldTask?.cancel()
        quietAlertHoldTask = nil
        quietAlertHoldRemainingSeconds = 0
    }

    /// 길게 눌러 사이렌이 실행된 직후라면 이어지는 탭에서 평소의 톡톡 전송을 막는다.
    func shouldSuppressQuietAlertTap() -> Bool {
        guard quietAlertHoldSirenTriggered else { return false }
        quietAlertHoldSirenTriggered = false
        return true
    }

    @discardableResult
    func sendDingDong(to recipients: [NearbyFamilyMember] = []) -> Bool {
        sendEvent(kind: .dingDong, targetIDs: recipients.map(\.id), targetName: recipientNames(recipients))
    }

    @discardableResult
    func sendSiren(to recipients: [NearbyFamilyMember] = []) -> Bool {
        sendEvent(kind: .siren, targetIDs: recipients.map(\.id), targetName: recipientNames(recipients))
    }

    @discardableResult
    func sendVoiceMessage(_ data: Data, to recipients: [NearbyFamilyMember] = []) -> Bool {
        return sendEvent(kind: .voiceMessage, voiceData: data,
                         targetIDs: recipients.map(\.id), targetName: recipientNames(recipients))
    }

    func acknowledge(_ event: CallEvent) {
        incomingDismissTask?.cancel()
        voiceMessagePlayer.stop()
        incomingEvent = nil
        sendEvent(kind: .acknowledge, ackFor: event.id,
                  targetID: event.senderID, reportErrors: false)
    }

    func dismissIncoming() {
        incomingDismissTask?.cancel()
        voiceMessagePlayer.stop()
        incomingEvent = nil
    }

    func clearCallActivity() {
        lastCallActivity = nil
    }

    func replayVoice(from entry: CallHistoryEntry) {
        guard let data = historyStore.voiceData(for: entry) else { return }
        voiceMessagePlayer.play(data)
    }

    func toggleRecipient(_ member: NearbyFamilyMember) {
        if member.isCurrentDevice {
            toggleCurrentDeviceNotifications()
            return
        }
        if selectedTargetIDs.contains(member.id) {
            selectedTargetIDs.remove(member.id)
        } else {
            selectedTargetIDs.insert(member.id)
        }
    }

    func applicationDidEnterBackground() {
        presenceTask?.cancel()
        homeRefreshTask?.cancel()
        homeRefreshTask = nil
        cancelInboxPolling()
        markAllNearbyDisconnected()
        incomingDismissTask?.cancel()
        incomingEvent = nil
        quietAlertHoldTask?.cancel()
        quietAlertHoldRemainingSeconds = 0
        dingDongPlayer.stop()
        voiceMessagePlayer.stop()
        bluetooth.refreshConnections()
    }

    func applicationDidBecomeActive() {
        refreshCallCooldown()
        bluetooth.refreshConnections()
        multipeer.refreshConnections()
        startPresenceBroadcasting()
        registerRemoteDeviceIfPossible()
        refreshRemoteMembers()
        retryPendingRemoteCalls()
        synchronizeAllPendingNotificationMutes()
        pollAllInboxes()
        if isHomeVisible { startHomeRefreshLoop() }
        Task { [weak self] in
            guard let self else { return }
            for userInfo in await self.localNotifications.deliveredRemoteVoiceUserInfos() {
                _ = await RemoteNotificationRouter.route(userInfo)
            }
            self.playPendingVoiceIfNeeded()
            self.localNotifications.clearDeliveredCalls()
            await localNotifications.ensureAuthorization()
            await push.refreshRegistrationIfAuthorized()
        }
    }

    /// 홈이 보이는 동안에만 전체 상태를 즉시 한 번 맞춘 뒤 30초마다 보완 갱신합니다.
    func homeDidAppear() {
        isHomeVisible = true
        startHomeRefreshLoop()
    }

    func homeDidDisappear() {
        isHomeVisible = false
        homeRefreshTask?.cancel()
        homeRefreshTask = nil
    }

    /// 당겨서 새로고침은 카드·기록을 먼저 지우지 않고 가능한 모든 경로를 함께 갱신합니다.
    func refreshHomeState() async {
        bluetooth.refreshConnections()
        multipeer.refreshConnections()
        registerRemoteDeviceIfPossible()
        retryPendingRemoteCalls()
        synchronizeAllPendingNotificationMutes()
        pollAllInboxes()
        let membersTask = beginRemoteMembersRefresh()
        if let membersTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await membersTask.value }
                group.addTask { try? await Task.sleep(for: .seconds(10)) }
                _ = await group.next()
                group.cancelAll()
            }
        }
    }

    private func startHomeRefreshLoop() {
        homeRefreshTask?.cancel()
        guard isHomeVisible, phase == .home else { return }
        homeRefreshTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshHomeState()
            while !Task.isCancelled {
                do {
                    try await self.homeRefreshSleep(Self.homeRefreshInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self.refreshHomeState()
            }
        }
    }

    func ensureNotificationAuthorization() async {
        await localNotifications.ensureAuthorization()
        await push.refreshRegistrationIfAuthorized()
    }

    /// 홈 화면 위젯이 앱을 깨운 뒤 선택한 호출을 현재 가족 공간으로 즉시 전송한다.
    func handleWidgetURL(_ url: URL) {
        guard url.scheme == "buttonfamily", let action = url.host else { return }
        guard phase == .home else {
            errorMessage = "먼저 가족 공간에 참여해 주세요."
            return
        }

        bluetooth.refreshConnections()
        multipeer.refreshConnections()
        switch action {
        case "quiet":
            sendQuietAlert()
        case "ding":
            sendDingDong()
        case "voice":
            selectedTargetIDs = []
            isWidgetVoiceComposerPresented = true
        case "open":
            break
        default:
            return
        }
    }

    @discardableResult
    private func sendEvent(kind: CallEvent.Kind, voiceData: Data? = nil,
                           ackFor: UUID? = nil, targetID: UUID? = nil,
                           targetIDs: [UUID] = [],
                           targetName: String? = nil, reportErrors: Bool = true) -> Bool {
        guard let space else { return false }
        if role == .child,
           [.quietAlert, .siren, .dingDong, .voiceMessage].contains(kind),
           !beginCallCooldownIfAvailable() {
            return false
        }
        let uniqueTargetIDs = Array(Set(targetIDs))
        let legacyTargetID = uniqueTargetIDs.count > 1
            ? UUID(uuidString: "00000000-0000-4000-8000-000000000000")
            : uniqueTargetIDs.first ?? targetID
        let event = CallEvent(kind: kind, spaceID: space.id,
                              senderName: displayName.isEmpty ? "가족" : displayName,
                              senderID: deviceID, senderRole: role,
                              targetID: legacyTargetID,
                              targetIDs: uniqueTargetIDs.count > 1 ? uniqueTargetIDs : nil,
                              voiceData: voiceData, ackFor: ackFor)
        do {
            _ = try CallEventCoder.encode(event)
        } catch {
            cancelCallCooldownAfterFailedSend(kind: kind)
            if reportErrors { errorMessage = "보낼 내용을 확인하지 못했어요. 음성을 다시 녹음해 주세요." }
            return false
        }
        if isDemoMode {
            do {
                try demo.send(event)
            } catch {
                cancelCallCooldownAfterFailedSend(kind: kind)
                if reportErrors { errorMessage = error.localizedDescription }
                return false
            }
            recordAcceptedOutgoing(event, targetName: targetName,
                                   targetIDs: uniqueTargetIDs, targetID: targetID)
            return true
        }

        var didSend = false
        var lastError: Error?
        do {
            try multipeer.send(event)
            didSend = true
        } catch {
            lastError = error
        }
        if event.kind != .voiceMessage {
            do {
                try bluetooth.send(event)
                didSend = true
            } catch {
                lastError = error
            }
        }
        var queuedRemotely = false
        if event.kind != .presence {
            queuedRemotely = pendingRemoteCallStore.enqueue(event: event, space: space)
            if queuedRemotely, backendConfiguration.isConfigured {
                deliverPendingRemoteCall(id: event.id, reportErrors: reportErrors && !didSend)
            }
        }
        guard didSend || queuedRemotely else {
            cancelCallCooldownAfterFailedSend(kind: kind)
            if reportErrors {
                errorMessage = lastError?.localizedDescription ?? TransportError.noPeers.localizedDescription
            }
            return false
        }
        recordAcceptedOutgoing(event, targetName: targetName,
                               targetIDs: uniqueTargetIDs, targetID: targetID)
        return true
    }

    private func cancelCallCooldownAfterFailedSend(kind: CallEvent.Kind) {
        guard role == .child,
              [.quietAlert, .siren, .dingDong, .voiceMessage].contains(kind) else { return }
        callCooldownTask?.cancel()
        callCooldown.reset()
        callCooldownRemainingSeconds = 0
        if let reservation = activeWidgetCooldownReservation {
            WidgetCooldownStore.cancelReservation(roomID: reservation.roomID, claim: reservation.claim)
            activeWidgetCooldownReservation = nil
        }
    }

    private func recordAcceptedOutgoing(_ event: CallEvent, targetName: String?,
                                        targetIDs: [UUID], targetID: UUID?) {
        remember(event)
        guard [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind) else { return }
        let now = Date()
        sentCallIDs = sentCallIDs.filter { now.timeIntervalSince($0.value) < 600 }
        sentCallIDs[event.id] = now
        let destination = targetName.map { "\($0)에게" } ?? "모두에게"
        lastCallActivity = CallActivity(
            kind: .queued,
            message: "\(destination) 전송 대기 · 상대 기기 확인을 기다려요."
        )
        let recipientCount = targetIDs.isEmpty && targetID == nil
            ? membersInCurrentSpace.filter { !$0.isCurrentDevice }.count
            : max(targetIDs.count, 1)
        historyStore.recordSent(event, targetName: targetName,
                                intendedRecipientCount: recipientCount)
        refreshCallHistory()
    }

    private func retryPendingRemoteCalls() {
        guard backendConfiguration.isConfigured else { return }
        for pending in pendingRemoteCallStore.entries {
            deliverPendingRemoteCall(id: pending.id, reportErrors: false)
        }
    }

    private func deliverPendingRemoteCall(id: UUID, reportErrors: Bool) {
        guard remoteDeliveryTasks[id] == nil,
              let pending = pendingRemoteCallStore.entries.first(where: { $0.id == id }) else { return }
        let configuration = backendConfiguration
        remoteDeliveryTasks[id] = Task { [weak self] in
            for delay in [0.0, 1.0, 3.0] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                do {
                    try await HTTPBackendClient(configuration: configuration)
                        .send(pending.event, spaceSecret: pending.space.secret)
                    guard let self else { return }
                    self.pendingRemoteCallStore.remove(id: id)
                    self.remoteDeliveryTasks[id] = nil
                    return
                } catch {
                    continue
                }
            }
            guard let self else { return }
            self.remoteDeliveryTasks[id] = nil
            if reportErrors {
                self.lastCallActivity = CallActivity(
                    kind: .queued,
                    message: "전송 대기 · 연결되면 같은 호출로 다시 시도해요."
                )
            }
        }
    }

    private func beginCallCooldownIfAvailable(at date: Date = .now) -> Bool {
        guard callCooldown.beginIfAvailable(at: date) else {
            refreshCallCooldown(at: date)
            return false
        }
        activeWidgetCooldownReservation = nil
        if let space, WidgetCooldownStore.isStorageAvailable {
            guard let claim = WidgetCooldownStore.reserveIfAvailable(roomID: space.id, at: date) else {
                // 위젯이 같은 가족 호출 쿨다운을 먼저 예약했거나 공유 저장소에 쓰지 못한 경우:
                // 로컬 게이트도 되돌린다.
                callCooldown.reset()
                refreshCallCooldown(at: date)
                return false
            }
            activeWidgetCooldownReservation = (roomID: space.id, claim: claim)
        }
        refreshCallCooldown(at: date)
        callCooldownTask?.cancel()
        callCooldownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.refreshCallCooldown()
                if !self.isCallCooldownActive { return }
            }
        }
        return true
    }

    private func refreshCallCooldown(at date: Date = .now) {
        callCooldownRemainingSeconds = callCooldown.remainingSeconds(at: date)
    }

    private func handleIncoming(_ event: CallEvent, receivedRemotely: Bool = false) {
        let now = Date()
        applyAuthenticatedMemberEvent(event, at: now)
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        guard recentlyReceived[event.id] == nil else { return }
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind),
           historyStore.entries.contains(where: { $0.id == event.id && $0.direction == .received }) {
            remember(event, at: now)
            return
        }
        remember(event, at: now)

        // 받은 기기도 다시 Wi-Fi와 Bluetooth 양쪽으로 전달해 징검다리 망을 만든다.
        if !isDemoMode {
            try? multipeer.send(event)
            if event.kind != .voiceMessage {
                try? bluetooth.send(event)
            }
        }

        // 대상이 아닌 기기도 징검다리 중계는 하지만 화면·소리·플래시는 실행하지 않는다.
        guard event.isAddressed(to: deviceID) else { return }

        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind) {
            historyStore.recordReceived(event)
            refreshCallHistory()
        }

        // 알림을 끈 공간도 이벤트와 음성 파일은 기록하지만 화면·소리·플래시는 만들지 않는다.
        if notificationsMuted(in: event.spaceID),
           [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind) {
            incomingDismissTask?.cancel()
            incomingEvent = nil
            dingDongPlayer.stop()
            voiceMessagePlayer.stop()
            return
        }

        let isActive = UIApplication.shared.applicationState == .active
        if event.kind == .quietAlert || event.kind == .siren || event.kind == .dingDong || event.kind == .voiceMessage {
            flashAlert.flash()
        }
        switch event.kind {
        case .presence:
            return
        case .quietAlert:
            if isActive {
                incomingEvent = event
                scheduleAutomaticDismissal(of: event)
            } else {
                incomingEvent = nil
                if !receivedRemotely { localNotifications.schedule(for: event) }
            }
        case .siren:
            if isActive {
                incomingEvent = event
                dingDongPlayer.playSiren()
                scheduleAutomaticDismissal(of: event)
            } else {
                incomingEvent = nil
                if !receivedRemotely { localNotifications.schedule(for: event) }
            }
        case .dingDong:
            if isActive {
                incomingEvent = event
                dingDongPlayer.play()
                scheduleAutomaticDismissal(of: event)
            } else {
                incomingEvent = nil
                if !receivedRemotely { localNotifications.schedule(for: event) }
            }
        case .voiceMessage:
            incomingEvent = isActive ? event : nil
            if isActive, let voice = event.voiceData {
                voiceMessagePlayer.play(voice)
                defaults.removeObject(forKey: Keys.pendingVoiceEventID)
            } else if event.voiceData != nil {
                addPendingVoiceReference(event)
            }
            if isActive {
                scheduleAutomaticDismissal(of: event)
            }
        case .acknowledge:
            guard let ackFor = event.ackFor else { return }
            remoteDeliveryTasks[ackFor]?.cancel()
            remoteDeliveryTasks[ackFor] = nil
            pendingRemoteCallStore.remove(id: ackFor)
            let wasRecorded = historyStore.markAcknowledged(
                eventID: ackFor, by: event.senderName, recipientID: event.senderID
            )
            if wasRecorded { refreshCallHistory() }
            guard sentCallIDs[ackFor] != nil || wasRecorded else { return }
            lastCallActivity = CallActivity(
                kind: .acknowledged,
                message: "\(koreanSubject(event.senderName)) 호출을 확인했어요."
            )
        }
    }

    private func koreanSubject(_ name: String) -> String {
        guard let scalar = name.unicodeScalars.last?.value,
              (0xAC00...0xD7A3).contains(scalar) else {
            return "\(name)가"
        }
        return "\(name)\((scalar - 0xAC00) % 28 == 0 ? "가" : "이")"
    }

    private func registerRemoteDeviceIfPossible() {
        // 알림을 허용하지 않아도 공간 구성원 등록과 목록 동기화는 동작해야 한다.
        let tokenHex: String
        if case .registered(let registeredToken) = push.status {
            tokenHex = registeredToken
        } else {
            tokenHex = ""
        }
        registerRemoteDevice(tokenHex: tokenHex)
    }

    private static let remoteNotificationEnvironment: String = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil
              ) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any],
              let environment = entitlements["aps-environment"] as? String else {
            return "production"
        }
        return environment == "development" ? "sandbox" : "production"
    }()

    private func registerRemoteDevice(tokenHex: String) {
        guard backendConfiguration.isConfigured else { return }
        let environment = Self.remoteNotificationEnvironment
        pendingRegistrationTokenHex = tokenHex
        guard remoteRegistrationTask == nil else { return }
        remoteRegistrationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.remoteRegistrationTask = nil }
            while let nextToken = self.pendingRegistrationTokenHex {
                self.pendingRegistrationTokenHex = nil
                let memberships = self.roomMemberships.filter { $0.role != nil }
                for membership in memberships {
                    guard let role = membership.role else { continue }
                    do {
                        try await HTTPBackendClient(configuration: self.backendConfiguration)
                            .registerDevice(tokenHex: nextToken, space: membership.space,
                                            deviceID: self.deviceID,
                                            name: membership.displayName.isEmpty ? "가족" : membership.displayName,
                                            role: role, environment: environment)
                        let snapshot = try await HTTPBackendClient(configuration: self.backendConfiguration)
                            .fetchMembershipSnapshot(space: membership.space)
                        self.applyMembershipSnapshot(snapshot, for: membership.id)
                        self.notificationMuteTasks[membership.id]?.cancel()
                        self.notificationMuteTasks[membership.id] = nil
                        self.synchronizePendingNotificationMute(spaceID: membership.id)
                        if self.space?.id == membership.id { self.refreshRemoteMembers() }
                        self.pollInbox(for: membership)
                    } catch BackendError.httpError(410) {
                        self.removeDeletedRoom(membership.id)
                    } catch {
                        // 근거리 호출은 계속 동작해야 하므로 서버 재접속은 다음 활성화 시 다시 시도한다.
                    }
                }
            }
        }
    }

    private func refreshRemoteMembers() {
        _ = beginRemoteMembersRefresh()
    }

    /// 같은 공간의 동시 membership 요청은 하나로 합치고, 공간 전환 뒤 도착한 응답은 버립니다.
    private func beginRemoteMembersRefresh() -> Task<Void, Never>? {
        guard let space, role != nil, backendConfiguration.isConfigured, !isDemoMode else { return nil }
        if let remoteMembersRefreshTask { return remoteMembersRefreshTask }
        let refreshID = UUID()
        remoteMembersRefreshID = refreshID
        let task = Task { [weak self] in
            defer {
                if self?.remoteMembersRefreshID == refreshID {
                    self?.remoteMembersRefreshTask = nil
                    self?.remoteMembersRefreshID = nil
                }
            }
            guard let self else { return }
            do {
                let snapshot = try await HTTPBackendClient(configuration: backendConfiguration)
                    .fetchMembershipSnapshot(space: space)
                applyMembershipSnapshot(snapshot, for: space.id)
            } catch BackendError.httpError(410) {
                self.removeDeletedRoom(space.id)
            } catch {
                // 근거리 목록은 계속 유지하고 다음 활성화 또는 주기 갱신 때 다시 시도한다.
            }
        }
        remoteMembersRefreshTask = task
        return task
    }

    /// 푸시나 근거리 연결이 없어도 서버에 보관된 호출을 공간별로 회수합니다.
    /// 한 번에 최대 3페이지까지만 처리해 활성화와 주기 갱신이 무한 작업이 되지 않게 합니다.
    private func pollAllInboxes() {
        guard backendConfiguration.isConfigured, !isDemoMode,
              UIApplication.shared.applicationState != .background else { return }
        for membership in roomMemberships where membership.role != nil {
            pollInbox(for: membership)
        }
    }

    private func pollInbox(for membership: FamilyRoomMembership) {
        guard UIApplication.shared.applicationState != .background,
              inboxPollTasks[membership.id] == nil else { return }
        let configuration = backendConfiguration
        let pollingDeviceID = deviceID
        var cursor = inboxCursors()[membership.id.uuidString]
        inboxPollTasks[membership.id] = Task { [weak self] in
            defer { self?.inboxPollTasks[membership.id] = nil }
            let client = HTTPBackendClient(configuration: configuration)
            for _ in 0..<3 {
                guard !Task.isCancelled else { return }
                do {
                    let page = try await client.fetchEvents(
                        space: membership.space,
                        deviceID: pollingDeviceID,
                        cursor: cursor
                    )
                    for event in page.events {
                        guard event.spaceID == membership.id, event.isAddressed(to: pollingDeviceID) else {
                            return
                        }
                        guard let self else { return }
                        if self.space?.id == membership.id {
                            self.handleIncoming(event, receivedRemotely: true)
                        } else {
                            self.handleInactiveRoomEvent(event)
                        }
                        try await client.acknowledgeEvent(
                            id: event.id,
                            space: membership.space,
                            deviceID: pollingDeviceID
                        )
                    }
                    guard let self else { return }
                    if let nextCursor = page.cursor {
                        self.setInboxCursor(nextCursor, spaceID: membership.id)
                    }
                    guard page.hasMore,
                          let nextCursor = page.cursor,
                          nextCursor != cursor else { return }
                    cursor = nextCursor
                } catch BackendError.httpError(410) {
                    self?.removeDeletedRoom(membership.id)
                    return
                } catch {
                    // 서버·네트워크 오류는 호출 화면을 막지 않고 같은 cursor로 다음 기회에 다시 시도합니다.
                    return
                }
            }
        }
    }

    private func cancelInboxPolling() {
        inboxPollTasks.values.forEach { $0.cancel() }
        inboxPollTasks.removeAll()
    }

    private func inboxCursors() -> [String: String] {
        defaults.dictionary(forKey: Keys.inboxCursors) as? [String: String] ?? [:]
    }

    private func setInboxCursor(_ cursor: String, spaceID: UUID) {
        var cursors = inboxCursors()
        cursors[spaceID.uuidString] = cursor
        defaults.set(cursors, forKey: Keys.inboxCursors)
    }

    private func removeInboxCursor(spaceID: UUID) {
        var cursors = inboxCursors()
        cursors.removeValue(forKey: spaceID.uuidString)
        if cursors.isEmpty {
            defaults.removeObject(forKey: Keys.inboxCursors)
        } else {
            defaults.set(cursors, forKey: Keys.inboxCursors)
        }
    }

    private func applyMembershipSnapshot(_ snapshot: RemoteMembershipSnapshot, for spaceID: UUID) {
        guard let index = roomMemberships.firstIndex(where: { $0.id == spaceID }) else { return }
        let saved = roomMemberships[index]
        let updatedSpace = FamilySpace(id: saved.space.id,
            name: snapshot.spaceName ?? saved.space.name,
            secret: saved.space.secret, createdAt: saved.space.createdAt)
        let updatedRole = snapshot.members.first(where: { $0.deviceID == deviceID })?.role ?? saved.role
        roomMemberships[index] = FamilyRoomMembership(space: updatedSpace,
            displayName: saved.displayName, role: updatedRole,
            notificationsMuted: saved.notificationsMuted)
        persistMemberships()
        if space?.id == spaceID {
            let roleChanged = role != updatedRole
            space = updatedSpace
            role = updatedRole
            persistActiveSpace(updatedSpace, role: updatedRole)
            if roleChanged {
                callCooldownTask?.cancel()
                callCooldown.reset()
                callCooldownRemainingSeconds = 0
                startPresenceBroadcasting()
            }
            applyRemoteMembers(snapshot.members, for: spaceID)
        }
    }

    private func removeDeletedRoom(_ spaceID: UUID) {
        guard roomMemberships.contains(where: { $0.id == spaceID }) else { return }
        if space?.id == spaceID {
            leaveSpace(preserveHistory: true)
        } else {
            roomMemberships.removeAll { $0.id == spaceID }
            inboxPollTasks[spaceID]?.cancel()
            inboxPollTasks[spaceID] = nil
            notificationMuteTasks[spaceID]?.cancel()
            notificationMuteTasks[spaceID] = nil
            removeInboxCursor(spaceID: spaceID)
            removePendingNotificationMute(spaceID: spaceID)
            removePendingVoiceReferences(spaceID: spaceID)
            persistMemberships()
        }
        errorMessage = "관리자가 삭제한 방을 참여 목록에서 제거했어요."
    }

    /// 서버의 공간 구성원은 연결 여부와 무관하게 유지합니다. 공간이 바뀐 뒤 도착한 응답은 버립니다.
    func applyRemoteMembers(_ members: [RemoteFamilyMember], for spaceID: UUID, at date: Date = .now) {
        guard space?.id == spaceID else { return }
        let liveCutoff = date.addingTimeInterval(-600)
        var byDeviceID: [UUID: NearbyFamilyMember] = [:]
        for member in members where member.deviceID != deviceID {
            knownMemberStore.upsertServer(member, spaceID: spaceID, at: date)
            byDeviceID[member.deviceID] = NearbyFamilyMember(
                id: member.deviceID,
                name: member.name,
                role: member.role,
                notificationsMuted: member.notificationsMuted,
                lastSeen: date,
                isCurrentDevice: false,
                isLive: nearbyMembers.contains(where: {
                    $0.id == member.deviceID && $0.lastSeen > liveCutoff
                })
            )
        }
        remoteMembers = Array(byDeviceID.values)
        reloadKnownMembers()
        selectedTargetIDs.formIntersection(
            remoteMembers.map(\.id) + knownMembers.map(\.id) + nearbyMembers.map(\.id)
        )
    }

    private func receiveRemoteEvent(_ reference: RemoteCallReference) async -> RemoteNotificationRoutingResult {
        guard let membership = roomMemberships.first(where: { $0.id == reference.spaceID }),
              backendConfiguration.isConfigured else { return .notHandled }
        let shouldSuppress = membership.areNotificationsMuted
        let now = Date()
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        if recentlyReceived[reference.eventID] != nil { return shouldSuppress ? .suppressed : .handled }
        do {
            let event = try await HTTPBackendClient(configuration: backendConfiguration)
                .fetchEvent(id: reference.eventID, space: membership.space)
            if membership.id == space?.id {
                handleIncoming(event, receivedRemotely: true)
            } else {
                handleInactiveRoomEvent(event)
            }
            return shouldSuppress ? .suppressed : .handled
        } catch BackendError.httpError(404) {
            // 이미 처리했거나 보관 시간이 지난 알림을 눌러도 오류창을 띄우지 않는다.
            return shouldSuppress ? .suppressed : .handled
        } catch {
            errorMessage = "원격 호출을 불러오지 못했어요."
            return shouldSuppress ? .suppressed : .notHandled
        }
    }

    private func handleInactiveRoomEvent(_ event: CallEvent) {
        rememberKnownMember(from: event)
        let now = Date()
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        guard recentlyReceived[event.id] == nil else { return }
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind),
           historyStore.entries.contains(where: { $0.id == event.id && $0.direction == .received }) {
            remember(event, at: now)
            return
        }
        remember(event, at: now)
        guard event.isAddressed(to: deviceID) else { return }
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind) {
            historyStore.recordReceived(event)
            if event.kind == .voiceMessage, event.voiceData != nil {
                addPendingVoiceReference(event)
            }
        } else if event.kind == .acknowledge, let ackFor = event.ackFor {
            remoteDeliveryTasks[ackFor]?.cancel()
            remoteDeliveryTasks[ackFor] = nil
            pendingRemoteCallStore.remove(id: ackFor)
            _ = historyStore.markAcknowledged(
                eventID: ackFor, by: event.senderName, recipientID: event.senderID
            )
        }
    }

    private func remember(_ event: CallEvent, at date: Date = .now) {
        recentlyReceived[event.id] = date
    }

    private func rememberKnownMember(from event: CallEvent, at date: Date = .now) {
        guard event.senderID != deviceID,
              roomMemberships.contains(where: { $0.id == event.spaceID }) else { return }
        knownMemberStore.upsertAuthenticatedEvent(event, at: date)
        if event.spaceID == space?.id { reloadKnownMembers() }
    }

    /// 비밀값 검증이 끝난 transport/backend 이벤트만 이 진입점을 사용합니다.
    func applyAuthenticatedMemberEvent(_ event: CallEvent, at date: Date = .now) {
        guard event.spaceID == space?.id else { return }
        rememberKnownMember(from: event, at: date)
        updateNearbyMember(from: event, at: date)
    }

    private func reloadKnownMembers() {
        knownMembers = Self.loadKnownMembers(
            from: knownMemberStore,
            spaceID: space?.id,
            excluding: deviceID
        )
    }

    private static func loadKnownMembers(from store: KnownMemberStore,
                                         spaceID: UUID?, excluding deviceID: UUID) -> [NearbyFamilyMember] {
        guard let spaceID else { return [] }
        return store.members(in: spaceID)
            .filter { $0.deviceID != deviceID }
            .map {
                NearbyFamilyMember(
                    id: $0.deviceID,
                    name: $0.name,
                    role: $0.role,
                    notificationsMuted: $0.notificationsMuted,
                    lastSeen: $0.lastSeen,
                    isCurrentDevice: false,
                    isLive: false
                )
            }
    }

    private func refreshCallHistory() {
        callHistory = historyStore.entries.filter { $0.spaceID == space?.id }
    }

    private func playPendingVoiceIfNeeded() {
        guard let activeSpaceID = space?.id else { return }
        guard !notificationsMuted(in: activeSpaceID) else { return }
        var references = pendingVoiceReferences()
        if let text = defaults.string(forKey: Keys.pendingVoiceEventID),
           let eventID = UUID(uuidString: text) {
            references.append(PendingVoiceReference(spaceID: activeSpaceID, eventID: eventID))
            defaults.removeObject(forKey: Keys.pendingVoiceEventID)
        }
        guard let reference = references.last(where: { $0.spaceID == activeSpaceID }),
              let entry = historyStore.entries.first(where: {
                  $0.id == reference.eventID && $0.spaceID == activeSpaceID && $0.direction == .received
              }),
              Date.now.timeIntervalSince(entry.date) <= 600,
              let data = historyStore.voiceData(for: entry) else {
            references.removeAll { reference in
                reference.spaceID == activeSpaceID && !historyStore.entries.contains(where: {
                    $0.id == reference.eventID && $0.spaceID == activeSpaceID
                })
            }
            persistPendingVoiceReferences(references)
            return
        }
        references.removeAll { $0 == reference }
        persistPendingVoiceReferences(references)
        voiceMessagePlayer.play(data)
    }

    private struct PendingVoiceReference: Codable, Equatable {
        let spaceID: UUID
        let eventID: UUID
    }

    private func pendingVoiceReferences() -> [PendingVoiceReference] {
        guard let data = defaults.data(forKey: Keys.pendingVoiceReferences),
              let decoded = try? JSONDecoder().decode([PendingVoiceReference].self, from: data) else {
            return []
        }
        return decoded
    }

    private func addPendingVoiceReference(_ event: CallEvent) {
        var references = pendingVoiceReferences()
        let reference = PendingVoiceReference(spaceID: event.spaceID, eventID: event.id)
        references.removeAll { $0 == reference }
        references.append(reference)
        persistPendingVoiceReferences(Array(references.suffix(10)))
    }

    private func removePendingVoiceReferences(spaceID: UUID?) {
        guard let spaceID else { return }
        persistPendingVoiceReferences(pendingVoiceReferences().filter { $0.spaceID != spaceID })
    }

    private func persistPendingVoiceReferences(_ references: [PendingVoiceReference]) {
        if references.isEmpty {
            defaults.removeObject(forKey: Keys.pendingVoiceReferences)
        } else if let data = try? JSONEncoder().encode(references) {
            defaults.set(data, forKey: Keys.pendingVoiceReferences)
        }
    }

    private func updateNearbyMember(from event: CallEvent, at date: Date) {
        guard let senderID = event.senderID, senderID != deviceID else { return }
        if let index = nearbyMembers.firstIndex(where: { $0.id == senderID }) {
            nearbyMembers[index].name = event.senderName
            nearbyMembers[index].role = event.senderRole
            nearbyMembers[index].lastSeen = date
            nearbyMembers[index].isLive = true
        } else {
            nearbyMembers.append(NearbyFamilyMember(
                id: senderID,
                name: event.senderName,
                role: event.senderRole,
                notificationsMuted: remoteMembers.first(where: { $0.id == senderID })?.notificationsMuted,
                lastSeen: date,
                isCurrentDevice: false,
                isLive: true
            ))
        }
        nearbyMembers.removeAll { date.timeIntervalSince($0.lastSeen) > 600 }
        selectedTargetIDs.formIntersection(
            nearbyMembers.map(\.id) + remoteMembers.map(\.id) + knownMembers.map(\.id)
        )
    }

    private func notificationsMuted(in spaceID: UUID) -> Bool {
        roomMemberships.first(where: { $0.id == spaceID })?.areNotificationsMuted ?? false
    }

    private func pendingNotificationMutes() -> [String: Bool] {
        guard let data = defaults.data(forKey: Keys.pendingNotificationMuteChanges),
              let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func setPendingNotificationMute(_ muted: Bool, spaceID: UUID) {
        var pending = pendingNotificationMutes()
        pending[spaceID.uuidString] = muted
        persistPendingNotificationMutes(pending)
    }

    private func removePendingNotificationMute(spaceID: UUID?) {
        guard let spaceID else { return }
        var pending = pendingNotificationMutes()
        pending.removeValue(forKey: spaceID.uuidString)
        persistPendingNotificationMutes(pending)
    }

    private func persistPendingNotificationMutes(_ pending: [String: Bool]) {
        if pending.isEmpty {
            defaults.removeObject(forKey: Keys.pendingNotificationMuteChanges)
        } else if let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: Keys.pendingNotificationMuteChanges)
        }
    }

    private func refreshNotificationMuteSyncState() {
        guard let spaceID = space?.id else {
            notificationMuteSyncState = .synced
            return
        }
        notificationMuteSyncState = pendingNotificationMutes()[spaceID.uuidString] == nil
            ? .synced
            : .waitingForConnection
    }

    private func synchronizeAllPendingNotificationMutes() {
        for key in pendingNotificationMutes().keys {
            guard let spaceID = UUID(uuidString: key) else { continue }
            synchronizePendingNotificationMute(spaceID: spaceID)
        }
    }

    private func synchronizePendingNotificationMute(spaceID: UUID) {
        guard backendConfiguration.isConfigured else {
            if space?.id == spaceID { notificationMuteSyncState = .waitingForConnection }
            return
        }
        guard notificationMuteTasks[spaceID] == nil,
              let desired = pendingNotificationMutes()[spaceID.uuidString],
              let membership = roomMemberships.first(where: { $0.id == spaceID }) else { return }
        if space?.id == spaceID { notificationMuteSyncState = .syncing }
        let configuration = backendConfiguration
        let registrationDeviceID = deviceID
        notificationMuteTasks[spaceID] = Task { [weak self] in
            for delay in [0.0, 1.0, 3.0] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                do {
                    try await HTTPBackendClient(configuration: configuration)
                        .setNotificationsMuted(
                            desired,
                            space: membership.space,
                            deviceID: registrationDeviceID
                        )
                    guard let self else { return }
                    self.notificationMuteTasks[spaceID] = nil
                    var pending = self.pendingNotificationMutes()
                    if pending[spaceID.uuidString] == desired {
                        pending.removeValue(forKey: spaceID.uuidString)
                        self.persistPendingNotificationMutes(pending)
                    }
                    self.refreshNotificationMuteSyncState()
                    self.refreshRemoteMembers()
                    if pending[spaceID.uuidString] != nil {
                        self.synchronizePendingNotificationMute(spaceID: spaceID)
                    }
                    return
                } catch {
                    continue
                }
            }
            guard let self else { return }
            self.notificationMuteTasks[spaceID] = nil
            if self.space?.id == spaceID {
                self.notificationMuteSyncState = .waitingForConnection
            }
        }
    }

    private func scheduleAutomaticDismissal(of event: CallEvent) {
        incomingDismissTask?.cancel()
        incomingDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self?.incomingEvent?.id == event.id else { return }
            self?.incomingEvent = nil
        }
    }
}

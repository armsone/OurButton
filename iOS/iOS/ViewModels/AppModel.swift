import Foundation
import Observation
import UIKit

/// 앱 전역 상태. 화면 단계, 가족 공간·역할 영속화, 전송 계층 연결을 담당한다.
@MainActor
@Observable
final class AppModel {
    struct CallActivity: Equatable {
        enum Kind: Equatable { case sent, acknowledged }
        let kind: Kind
        let message: String
    }

    enum Phase: Equatable {
        case setup
        case roleSelection
        case home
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
    private(set) var callHistory: [CallHistoryEntry] = []
    private(set) var callCooldownRemainingSeconds = 0
    private(set) var quietAlertHoldRemainingSeconds = 0
    var selectedTargetIDs: Set<UUID> = []
    var isWidgetVoiceComposerPresented = false
    var errorMessage: String?

    let backendConfiguration = BackendConfiguration.load()
    let push = PushRegistrationService.shared
    let dingDongPlayer = DingDongPlayer()
    let voiceMessagePlayer = VoiceMessagePlayer()
    let flashAlert = FlashAlertService()

    private let multipeer = MultipeerTransport()
    private let bluetooth = BluetoothTransport()
    private let demo = LocalDemoTransport()
    private let localNotifications = LocalCallNotificationService()
    private let historyStore: CallHistoryStore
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

    private enum Keys {
        static let space = "familySpace"
        static let role = "familyRole"
        static let roomMemberships = "familyRoomMemberships"
        static let displayName = "displayName"
        static let demoMode = "demoMode"
        static let deviceID = "deviceID"
        static let pendingVoiceEventID = "pendingVoiceEventID"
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
            lastSeen: .now,
            isCurrentDevice: true
        )
        let cutoff = Date.now.addingTimeInterval(-600)
        let nearby = nearbyMembers.filter { $0.lastSeen > cutoff }
        let remoteByID = Dictionary(uniqueKeysWithValues: remoteMembers.map { ($0.id, $0) })
        let merged = remoteByID.merging(
            Dictionary(uniqueKeysWithValues: nearby.map { ($0.id, $0) })
        ) { _, nearby in nearby }
        return ([own] + merged.values)
            .sorted {
                if $0.isCurrentDevice != $1.isCurrentDevice { return $0.isCurrentDevice }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    var selectedRecipients: [NearbyFamilyMember] {
        membersInCurrentSpace.filter { selectedTargetIDs.contains($0.id) && !$0.isCurrentDevice }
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
         historyStore: CallHistoryStore = CallHistoryStore()) {
        self.defaults = defaults
        self.historyStore = historyStore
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
            if let activeSpace = self.space,
               let membership = decoded.first(where: { $0.space.id == activeSpace.id }) {
                self.space = membership.space
                self.role = membership.role
                self.displayName = membership.displayName
            }
        } else if let space = self.space {
            self.roomMemberships = [FamilyRoomMembership(
                space: space,
                displayName: self.displayName,
                role: self.role
            )]
            persistMemberships()
        }
        self.callHistory = historyStore.entries.filter { $0.spaceID == space?.id }
        wireTransport(multipeer)
        wireTransport(bluetooth)
        wireTransport(demo)
        push.onTokenChange = { [weak self] token in
            self?.registerRemoteDevice(tokenHex: token)
        }
        RemoteNotificationRouter.handler = { [weak self] reference in
            await self?.receiveRemoteEvent(reference) ?? false
        }
        restartTransport()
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
        defaults.set(role.rawValue, forKey: Keys.role)
        updateActiveMembership()
        if role == .parent {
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

    func leaveSpace() {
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
            roomMemberships.removeAll { $0.id == leavingSpaceID }
            historyStore.clear(spaceID: leavingSpaceID)
        }
        space = nil
        role = nil
        incomingEvent = nil
        lastCallActivity = nil
        selectedTargetIDs = []
        sentCallIDs = [:]
        nearbyMembers = []
        remoteMembers = []
        callHistory = []
        defaults.removeObject(forKey: Keys.space)
        defaults.removeObject(forKey: Keys.role)
        defaults.removeObject(forKey: Keys.pendingVoiceEventID)
        persistMemberships()
        if let next = roomMemberships.first {
            activate(next)
        } else {
            restartTransport()
        }
    }

    private func setSpace(_ space: FamilySpace, memberName: String) {
        self.space = space
        self.role = nil
        self.displayName = memberName
        let membership = FamilyRoomMembership(space: space, displayName: memberName, role: nil)
        roomMemberships.removeAll { $0.id == space.id }
        roomMemberships.append(membership)
        persistMemberships()
        if let data = try? JSONEncoder().encode(space) {
            defaults.set(data, forKey: Keys.space)
        }
        defaults.removeObject(forKey: Keys.role)
        refreshCallHistory()
        restartTransport()
        registerRemoteDeviceIfPossible()
    }

    private func activate(_ membership: FamilyRoomMembership) {
        space = membership.space
        role = membership.role
        displayName = membership.displayName
        if let data = try? JSONEncoder().encode(membership.space) {
            defaults.set(data, forKey: Keys.space)
        }
        if let role = membership.role {
            defaults.set(role.rawValue, forKey: Keys.role)
        } else {
            defaults.removeObject(forKey: Keys.role)
        }
        selectedTargetIDs = []
        nearbyMembers = []
        remoteMembers = []
        refreshCallHistory()
        restartTransport()
        registerRemoteDeviceIfPossible()
    }

    private func updateActiveMembership() {
        guard let space else { return }
        let membership = FamilyRoomMembership(space: space, displayName: displayName, role: role)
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
        presenceTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { return }
                self.sendPresence()
                ticks += 1
                if ticks.isMultiple(of: 8) { self.refreshRemoteMembers() }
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
        } else {
            transportStatus = .idle
        }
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
        guard !member.isCurrentDevice else { return }
        if selectedTargetIDs.contains(member.id) {
            selectedTargetIDs.remove(member.id)
        } else {
            selectedTargetIDs.insert(member.id)
        }
    }

    func applicationDidEnterBackground() {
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
        refreshRemoteMembers()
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
        remember(event)
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(kind) {
            let now = Date()
            sentCallIDs = sentCallIDs.filter { now.timeIntervalSince($0.value) < 600 }
            sentCallIDs[event.id] = now
            let destination = targetName.map { "\($0)에게" } ?? "모두에게"
            lastCallActivity = CallActivity(
                kind: .sent,
                message: "\(destination) \(kind.title)\(kind == .voiceMessage ? "를" : "을") 보냈어요."
            )
            let recipientCount = uniqueTargetIDs.isEmpty && targetID == nil
                ? membersInCurrentSpace.filter { !$0.isCurrentDevice }.count
                : max(uniqueTargetIDs.count, 1)
            historyStore.recordSent(event, targetName: targetName,
                                    intendedRecipientCount: recipientCount)
            refreshCallHistory()
        }
        if isDemoMode {
            do {
                try demo.send(event)
            } catch {
                if reportErrors { errorMessage = error.localizedDescription }
            }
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
        if backendConfiguration.isConfigured && event.kind != .presence {
            let locallySent = didSend
            didSend = true
            Task { [weak self] in
                do {
                    try await HTTPBackendClient(configuration: self?.backendConfiguration ?? .init(baseURL: nil))
                        .send(event, spaceSecret: space.secret)
                } catch {
                    guard reportErrors, !locallySent else { return }
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
        if !didSend, reportErrors {
            errorMessage = lastError?.localizedDescription ?? TransportError.noPeers.localizedDescription
        }
        return true
    }

    private func beginCallCooldownIfAvailable(at date: Date = .now) -> Bool {
        guard callCooldown.beginIfAvailable(at: date) else {
            refreshCallCooldown(at: date)
            return false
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
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        guard recentlyReceived[event.id] == nil else { return }
        remember(event, at: now)
        updateNearbyMember(from: event, at: now)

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
                defaults.set(event.id.uuidString, forKey: Keys.pendingVoiceEventID)
            }
            if isActive {
                scheduleAutomaticDismissal(of: event)
            }
        case .acknowledge:
            guard let ackFor = event.ackFor else { return }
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
        guard case .registered(let tokenHex) = push.status else { return }
        registerRemoteDevice(tokenHex: tokenHex)
    }

    private func registerRemoteDevice(tokenHex: String) {
        guard backendConfiguration.isConfigured else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        let memberships = roomMemberships.filter { $0.role != nil }
        let registrationDeviceID = deviceID
        Task { [weak self] in
            for membership in memberships {
                guard let role = membership.role else { continue }
                do {
                    try await HTTPBackendClient(configuration: self?.backendConfiguration ?? .init(baseURL: nil))
                        .registerDevice(tokenHex: tokenHex, space: membership.space,
                                        deviceID: registrationDeviceID,
                                        name: membership.displayName.isEmpty ? "가족" : membership.displayName,
                                        role: role, environment: environment)
                } catch {
                    // 근거리 호출은 계속 동작해야 하므로 서버 재접속은 다음 활성화 시 다시 시도한다.
                }
            }
        }
    }

    private func refreshRemoteMembers() {
        guard let space, role != nil, backendConfiguration.isConfigured, !isDemoMode else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let members = try await HTTPBackendClient(configuration: backendConfiguration)
                    .fetchMembers(space: space)
                guard self.space?.id == space.id else { return }
                let now = Date.now
                remoteMembers = members.compactMap { member in
                    guard member.deviceID != self.deviceID else { return nil }
                    return NearbyFamilyMember(
                        id: member.deviceID,
                        name: member.name,
                        role: member.role,
                        lastSeen: now,
                        isCurrentDevice: false
                    )
                }
                selectedTargetIDs.formIntersection(remoteMembers.map(\.id) + nearbyMembers.map(\.id))
            } catch {
                // 근거리 목록은 계속 유지하고 다음 활성화 또는 주기 갱신 때 다시 시도한다.
            }
        }
    }

    private func receiveRemoteEvent(_ reference: RemoteCallReference) async -> Bool {
        guard let membership = roomMemberships.first(where: { $0.id == reference.spaceID }),
              backendConfiguration.isConfigured else { return false }
        let now = Date()
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        if recentlyReceived[reference.eventID] != nil { return true }
        do {
            let event = try await HTTPBackendClient(configuration: backendConfiguration)
                .fetchEvent(id: reference.eventID, space: membership.space)
            if membership.id == space?.id {
                handleIncoming(event, receivedRemotely: true)
            } else {
                handleInactiveRoomEvent(event)
            }
            return true
        } catch BackendError.httpError(404) {
            // 이미 처리했거나 보관 시간이 지난 알림을 눌러도 오류창을 띄우지 않는다.
            return true
        } catch {
            errorMessage = "원격 호출을 불러오지 못했어요."
            return false
        }
    }

    private func handleInactiveRoomEvent(_ event: CallEvent) {
        let now = Date()
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        guard recentlyReceived[event.id] == nil else { return }
        remember(event, at: now)
        guard event.isAddressed(to: deviceID) else { return }
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind) {
            historyStore.recordReceived(event)
        } else if event.kind == .acknowledge, let ackFor = event.ackFor {
            _ = historyStore.markAcknowledged(
                eventID: ackFor, by: event.senderName, recipientID: event.senderID
            )
        }
    }

    private func remember(_ event: CallEvent, at date: Date = .now) {
        recentlyReceived[event.id] = date
    }

    private func refreshCallHistory() {
        callHistory = historyStore.entries.filter { $0.spaceID == space?.id }
    }

    private func playPendingVoiceIfNeeded() {
        guard let text = defaults.string(forKey: Keys.pendingVoiceEventID),
              let eventID = UUID(uuidString: text),
              let entry = historyStore.entries.first(where: {
                  $0.id == eventID && $0.spaceID == space?.id && $0.direction == .received
              }),
              Date.now.timeIntervalSince(entry.date) <= 600,
              let data = historyStore.voiceData(for: entry) else {
            defaults.removeObject(forKey: Keys.pendingVoiceEventID)
            return
        }
        defaults.removeObject(forKey: Keys.pendingVoiceEventID)
        voiceMessagePlayer.play(data)
    }

    private func updateNearbyMember(from event: CallEvent, at date: Date) {
        guard let senderID = event.senderID, senderID != deviceID else { return }
        if let index = nearbyMembers.firstIndex(where: { $0.id == senderID }) {
            nearbyMembers[index].name = event.senderName
            nearbyMembers[index].role = event.senderRole
            nearbyMembers[index].lastSeen = date
        } else {
            nearbyMembers.append(NearbyFamilyMember(
                id: senderID,
                name: event.senderName,
                role: event.senderRole,
                lastSeen: date,
                isCurrentDevice: false
            ))
        }
        nearbyMembers.removeAll { date.timeIntervalSince($0.lastSeen) > 600 }
        selectedTargetIDs.formIntersection(nearbyMembers.map(\.id) + remoteMembers.map(\.id))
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

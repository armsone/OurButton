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
    var displayName: String {
        didSet {
            defaults.set(displayName, forKey: Keys.displayName)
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
    private(set) var callHistory: [CallHistoryEntry] = []
    private(set) var callCooldownRemainingSeconds = 0
    private(set) var quietAlertHoldRemainingSeconds = 0
    var selectedTargetID: UUID?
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
        return ([own] + nearbyMembers.filter { $0.lastSeen > cutoff })
            .sorted {
                if $0.isCurrentDevice != $1.isCurrentDevice { return $0.isCurrentDevice }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    var selectedRecipient: NearbyFamilyMember? {
        guard let selectedTargetID else { return nil }
        return membersInCurrentSpace.first { $0.id == selectedTargetID && !$0.isCurrentDevice }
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
        displayName = normalizedDisplayName(memberName)
        setSpace(space)
    }

    func join(invite: QRInvite, memberName: String) {
        displayName = normalizedDisplayName(memberName)
        setSpace(invite.space)
    }

    func select(role: FamilyRole) {
        self.role = role
        defaults.set(role.rawValue, forKey: Keys.role)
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
        defaults.removeObject(forKey: Keys.role)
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
        space = nil
        role = nil
        incomingEvent = nil
        lastCallActivity = nil
        selectedTargetID = nil
        sentCallIDs = [:]
        nearbyMembers = []
        historyStore.clear()
        callHistory = []
        defaults.removeObject(forKey: Keys.space)
        defaults.removeObject(forKey: Keys.role)
        defaults.removeObject(forKey: Keys.pendingVoiceEventID)
        restartTransport()
    }

    private func setSpace(_ space: FamilySpace) {
        if let currentSpace = self.space, currentSpace.id != space.id {
            historyStore.clear()
            callHistory = []
        }
        self.space = space
        if let data = try? JSONEncoder().encode(space) {
            defaults.set(data, forKey: Keys.space)
        }
        restartTransport()
        registerRemoteDeviceIfPossible()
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
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { return }
                self.sendPresence()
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
    func sendQuietAlert(to recipient: NearbyFamilyMember? = nil) -> Bool {
        sendEvent(kind: .quietAlert, targetID: recipient?.id, targetName: recipient?.name)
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
            _ = self.sendSiren(to: self.selectedRecipient)
        }
    }

    func endQuietAlertHold() {
        quietAlertHoldTask?.cancel()
        quietAlertHoldTask = nil
        quietAlertHoldRemainingSeconds = 0
    }

    /// 길게 눌러 사이렌이 실행된 직후라면 이어지는 탭에서 평소의 조용히 알림 전송을 막는다.
    func shouldSuppressQuietAlertTap() -> Bool {
        guard quietAlertHoldSirenTriggered else { return false }
        quietAlertHoldSirenTriggered = false
        return true
    }

    @discardableResult
    func sendDingDong(to recipient: NearbyFamilyMember? = nil) -> Bool {
        sendEvent(kind: .dingDong, targetID: recipient?.id, targetName: recipient?.name)
    }

    @discardableResult
    func sendSiren(to recipient: NearbyFamilyMember? = nil) -> Bool {
        sendEvent(kind: .siren, targetID: recipient?.id, targetName: recipient?.name)
    }

    @discardableResult
    func sendVoiceMessage(_ data: Data, to recipient: NearbyFamilyMember? = nil) -> Bool {
        guard role == .parent else { return false }
        return sendEvent(kind: .voiceMessage, voiceData: data,
                         targetID: recipient?.id, targetName: recipient?.name)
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
        selectedTargetID = selectedTargetID == member.id ? nil : member.id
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
            guard role == .parent else { return }
            selectedTargetID = nil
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
                           targetName: String? = nil, reportErrors: Bool = true) -> Bool {
        guard let space else { return false }
        if role == .child,
           [.quietAlert, .siren, .dingDong, .voiceMessage].contains(kind),
           !beginCallCooldownIfAvailable() {
            return false
        }
        let event = CallEvent(kind: kind, spaceID: space.id,
                              senderName: displayName.isEmpty ? "가족" : displayName,
                              senderID: deviceID, senderRole: role,
                              targetID: targetID, voiceData: voiceData, ackFor: ackFor)
        remember(event)
        if [.quietAlert, .siren, .dingDong, .voiceMessage].contains(kind) {
            let now = Date()
            sentCallIDs = sentCallIDs.filter { now.timeIntervalSince($0.value) < 600 }
            sentCallIDs[event.id] = now
            let destination = targetName.map { "\($0)님에게" } ?? "모두에게"
            lastCallActivity = CallActivity(
                kind: .sent,
                message: "\(destination) \(kind.title)을 보냈어요."
            )
            historyStore.recordSent(event, targetName: targetName)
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
        if let targetID = event.targetID, targetID != deviceID { return }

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
            let wasRecorded = historyStore.markAcknowledged(eventID: ackFor, by: event.senderName)
            if wasRecorded { refreshCallHistory() }
            guard sentCallIDs[ackFor] != nil || wasRecorded else { return }
            lastCallActivity = CallActivity(
                kind: .acknowledged,
                message: "\(event.senderName)님이 호출을 확인했어요."
            )
        }
    }

    private func registerRemoteDeviceIfPossible() {
        guard case .registered(let tokenHex) = push.status else { return }
        registerRemoteDevice(tokenHex: tokenHex)
    }

    private func registerRemoteDevice(tokenHex: String) {
        guard let space, let role, backendConfiguration.isConfigured else { return }
        let name = displayName.isEmpty ? "가족" : displayName
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        let registrationDeviceID = deviceID
        Task { [weak self] in
            do {
                try await HTTPBackendClient(configuration: self?.backendConfiguration ?? .init(baseURL: nil))
                    .registerDevice(tokenHex: tokenHex, space: space, deviceID: registrationDeviceID,
                                    name: name, role: role, environment: environment)
            } catch {
                // 근거리 호출은 계속 동작해야 하므로 서버 재접속은 다음 활성화 시 다시 시도한다.
            }
        }
    }

    private func receiveRemoteEvent(_ reference: RemoteCallReference) async -> Bool {
        guard let space, space.id == reference.spaceID, backendConfiguration.isConfigured else { return false }
        let now = Date()
        recentlyReceived = recentlyReceived.filter { now.timeIntervalSince($0.value) < 600 }
        if recentlyReceived[reference.eventID] != nil { return true }
        do {
            let event = try await HTTPBackendClient(configuration: backendConfiguration)
                .fetchEvent(id: reference.eventID, space: space)
            handleIncoming(event, receivedRemotely: true)
            return true
        } catch BackendError.httpError(404) {
            // 이미 처리했거나 보관 시간이 지난 알림을 눌러도 오류창을 띄우지 않는다.
            return true
        } catch {
            errorMessage = "원격 호출을 불러오지 못했어요."
            return false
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
        if selectedRecipient == nil { selectedTargetID = nil }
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

import Foundation

/// 위젯이 방을 고르고 띵동을 직접 보내는 데 필요한 최소 정보.
/// 앱과 위젯 익스텐션이 App Group 컨테이너를 통해 공유한다.
struct WidgetRoomInfo: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    /// 공간 공유 비밀. App Group 컨테이너 밖으로 내보내거나 로그·화면에 노출하지 않는다.
    let secret: String
    let displayName: String
    let role: String?
}

struct WidgetSharedState: Codable, Equatable {
    var rooms: [WidgetRoomInfo]
    var activeRoomID: UUID?
    var deviceID: UUID?
    var backendURLString: String?

    static let empty = WidgetSharedState(rooms: [], activeRoomID: nil,
                                         deviceID: nil, backendURLString: nil)

    func room(id: UUID) -> WidgetRoomInfo? {
        rooms.first { $0.id == id }
    }

    var activeRoom: WidgetRoomInfo? {
        guard let activeRoomID else { return nil }
        return room(id: activeRoomID)
    }
}

enum WidgetSharedStore {
    static let appGroupID = "group.com.armsone.button"
    private static let stateKey = "widgetSharedState"

    static func load() -> WidgetSharedState {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = defaults.data(forKey: stateKey),
              let state = try? JSONDecoder().decode(WidgetSharedState.self, from: data) else {
            return .empty
        }
        return state
    }

    /// 상태가 실제로 바뀐 경우에만 저장하고 true를 돌려준다.
    @discardableResult
    static func save(_ state: WidgetSharedState) -> Bool {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return false }
        guard load() != state else { return false }
        guard let data = try? JSONEncoder().encode(state) else { return false }
        defaults.set(data, forKey: stateKey)
        return true
    }
}

/// 방별 띵동류 호출 쿨다운 예약. 앱과 위젯 익스텐션이 같은 App Group 파일을
/// NSFileCoordinator로 원자적으로 읽고 써서, 서로 다른 프로세스에서 동시에
/// 보내도 같은 가족 호출 쿨다운을 이중으로 뚫지 못하게 한다.
/// 예약 한 건의 만료 시각과, 그 예약을 만든 쪽만 취소할 수 있게 하는 소유 토큰.
private struct WidgetCooldownClaimRecord: Codable {
    var expiresAt: Date
    var claim: UUID
}

private struct WidgetSharedCooldownState: Codable {
    var entriesByRoomID: [String: WidgetCooldownClaimRecord]

    init(entriesByRoomID: [String: WidgetCooldownClaimRecord] = [:]) {
        self.entriesByRoomID = entriesByRoomID
    }

    private enum CodingKeys: String, CodingKey {
        case entriesByRoomID
        case legacyExpiresAtByRoomID = "expiresAtByRoomID"
    }

    /// 이전 빌드는 방 ID당 만료 시각만 저장했다(소유 토큰 없음). 그 형식을 읽을 때는
    /// 각 항목에 새 토큰을 부여해 디코딩이 깨지지 않게 한다.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let records = try container.decodeIfPresent([String: WidgetCooldownClaimRecord].self,
                                                         forKey: .entriesByRoomID) {
            entriesByRoomID = records
        } else if let legacy = try container.decodeIfPresent([String: Date].self,
                                                               forKey: .legacyExpiresAtByRoomID) {
            entriesByRoomID = legacy.mapValues { WidgetCooldownClaimRecord(expiresAt: $0, claim: UUID()) }
        } else {
            entriesByRoomID = [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(entriesByRoomID, forKey: .entriesByRoomID)
    }
}

enum WidgetCooldownStore {
    static let duration: TimeInterval = 10
    private static let fileName = "callCooldown.json"

    /// App Group 컨테이너를 쓸 수 없으면 쿨다운을 판단할 수 없다는 뜻이다.
    /// 호출자는 이 경우 보호 없이 그냥 보내지 말고 명시적으로 실패해야 한다.
    static var isStorageAvailable: Bool { fileURL != nil }

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetSharedStore.appGroupID)?
            .appendingPathComponent(fileName)
    }

    /// 사용 가능하고 실제로 공유 파일에 기록됐을 때만 소유 토큰을 돌려준다. App Group 컨테이너를
    /// 쓸 수 없거나, 기존 파일이 손상돼 안전하게 읽을 수 없거나, 쓰기 자체가 실패하면 nil을 돌려줘서
    /// 호출자가 보호 없이 그냥 보내지 않도록 한다.
    static func reserveIfAvailable(roomID: UUID, at date: Date = .now) -> UUID? {
        guard let fileURL else { return nil }
        var reservedClaim: UUID?
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(writingItemAt: fileURL, options: [], error: &coordinationError) { url in
            guard var state = load(at: url) else { return }
            state.entriesByRoomID = state.entriesByRoomID.filter { $0.value.expiresAt > date }
            let key = roomID.uuidString
            guard state.entriesByRoomID[key] == nil else { return }
            let claim = UUID()
            state.entriesByRoomID[key] = WidgetCooldownClaimRecord(expiresAt: date.addingTimeInterval(duration),
                                                                    claim: claim)
            guard save(state, to: url) else { return }
            reservedClaim = claim
        }
        return coordinationError == nil ? reservedClaim : nil
    }

    /// 전송에 실패했을 때 예약을 되돌린다(앱의 실패 롤백과 동일한 의미). 자신이 만든 예약(claim)과
    /// 정확히 일치할 때만 지운다. 그사이 다른 요청이 같은 방을 새로 예약했다면 그 예약은 건드리지 않는다.
    static func cancelReservation(roomID: UUID, claim: UUID) {
        guard let fileURL else { return }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(writingItemAt: fileURL, options: [], error: &coordinationError) { url in
            guard var state = load(at: url) else { return }
            let key = roomID.uuidString
            guard state.entriesByRoomID[key]?.claim == claim else { return }
            state.entriesByRoomID.removeValue(forKey: key)
            _ = save(state, to: url)
        }
    }

    static func remainingSeconds(roomID: UUID, at date: Date = .now) -> Int {
        guard let fileURL else { return 0 }
        var seconds = 0
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { url in
            guard let expiresAt = load(at: url)?.entriesByRoomID[roomID.uuidString]?.expiresAt else { return }
            seconds = max(0, Int(ceil(expiresAt.timeIntervalSince(date))))
        }
        return seconds
    }

    /// 파일이 없으면 아직 예약이 없는 것으로 본다. 파일이 있는데 읽거나 디코딩할 수 없으면(손상)
    /// 알 수 없는 기존 예약을 빈 상태로 덮어쓰지 않도록 nil을 돌려줘서 호출자가 쓰기를 포기하게 한다.
    private static func load(at url: URL) -> WidgetSharedCooldownState? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return WidgetSharedCooldownState()
        }
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(WidgetSharedCooldownState.self, from: data) else {
            return nil
        }
        return state
    }

    private static func save(_ state: WidgetSharedCooldownState, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

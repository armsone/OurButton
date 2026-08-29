import Foundation

/// 가족 구성원 사이에 오가는 호출 이벤트. 근거리(MultipeerConnectivity)와
/// 원격(백엔드) 전송 모두 이 JSON 페이로드를 그대로 사용한다.
struct CallEvent: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        /// 소리 없이 알림 화면만 띄우는 "톡톡".
        case quietAlert
        case siren
        case dingDong
        case voiceMessage
        case acknowledge
        /// 같은 가족 공간에 현재 참여 중임을 알리는 내부 연결 신호.
        case presence

        var title: String {
            switch self {
            case .quietAlert: return "톡톡"
            case .siren: return "사이렌 호출"
            case .dingDong: return "띵동"
            case .voiceMessage: return "음성"
            case .acknowledge: return "확인"
            case .presence: return "연결 확인"
            }
        }

        var arrivalTitle: String {
            "\(title)이"
        }
    }

    /// 페이로드 형식 버전. 하위 호환을 위해 디코딩 시 검증한다.
    static let currentVersion = 1
    /// 15초 AAC 녹음이 여유 있게 들어가는 상한.
    static let maxVoiceBytes = 2 * 1024 * 1024

    var version: Int = CallEvent.currentVersion
    let id: UUID
    let kind: Kind
    let spaceID: UUID
    let senderName: String
    /// 징검다리 전달과 가족 목록에서 기기를 구분하는 설치별 식별자.
    var senderID: UUID?
    var senderRole: FamilyRole?
    /// nil이면 공간 전체, 값이 있으면 해당 설치 기기만 실제로 알림을 표시한다.
    var targetID: UUID?
    /// 두 명 이상을 고른 호출의 대상. 구버전 기기의 전체 수신을 막기 위해 targetID와 함께 사용한다.
    var targetIDs: [UUID]?
    let sentAt: Date
    /// voiceMessage일 때만 존재하는 m4a(AAC) 데이터.
    var voiceData: Data?
    /// acknowledge일 때 원본 이벤트의 id.
    var ackFor: UUID?

    init(id: UUID = UUID(), kind: Kind, spaceID: UUID, senderName: String,
         senderID: UUID? = nil, senderRole: FamilyRole? = nil,
         targetID: UUID? = nil, targetIDs: [UUID]? = nil, sentAt: Date = .now,
         voiceData: Data? = nil, ackFor: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.spaceID = spaceID
        self.senderName = senderName
        self.senderID = senderID
        self.senderRole = senderRole
        self.targetID = targetID
        self.targetIDs = targetIDs
        self.sentAt = sentAt
        self.voiceData = voiceData
        self.ackFor = ackFor
    }

    func isAddressed(to deviceID: UUID) -> Bool {
        if let targetIDs, !targetIDs.isEmpty { return targetIDs.contains(deviceID) }
        return targetID == nil || targetID == deviceID
    }
}

enum CallEventCodingError: Error, Equatable {
    case unsupportedVersion(Int)
    case missingVoiceData
    case voiceDataTooLarge(Int)
    case emptySenderName
    case malformed
}

enum CallEventCoder {
    static func encode(_ event: CallEvent) throws -> Data {
        try validate(event)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(event)
    }

    static func decode(_ data: Data) throws -> CallEvent {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let event = try? decoder.decode(CallEvent.self, from: data) else {
            throw CallEventCodingError.malformed
        }
        try validate(event)
        return event
    }

    static func validate(_ event: CallEvent) throws {
        guard event.version == CallEvent.currentVersion else {
            throw CallEventCodingError.unsupportedVersion(event.version)
        }
        guard !event.senderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CallEventCodingError.emptySenderName
        }
        if event.kind == .voiceMessage {
            guard let voice = event.voiceData, !voice.isEmpty else {
                throw CallEventCodingError.missingVoiceData
            }
            guard voice.count <= CallEvent.maxVoiceBytes else {
                throw CallEventCodingError.voiceDataTooLarge(voice.count)
            }
        }
    }
}

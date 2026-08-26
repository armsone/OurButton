import Foundation

/// 가족 공간. 초대 QR로 공유되는 공용 비밀값을 가진다.
struct FamilySpace: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    /// 32자리 소문자 16진수 문자열. 근거리 초대 검증에만 사용하는 낮은 강도의 공유 비밀이다.
    let secret: String
    let createdAt: Date

    init(id: UUID = UUID(), name: String, secret: String = FamilySpace.makeSecret(), createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.secret = secret
        self.createdAt = createdAt
    }

    static func makeSecret() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

/// 이 기기가 저장한 가족 공간별 이름과 역할입니다.
struct FamilyRoomMembership: Codable, Equatable, Identifiable {
    var id: UUID { space.id }
    let space: FamilySpace
    var displayName: String
    var role: FamilyRole?
    /// nil은 이 필드가 없던 기존 저장 형식이며, 알림 켜짐과 같습니다.
    var notificationsMuted: Bool?

    init(space: FamilySpace, displayName: String, role: FamilyRole?,
         notificationsMuted: Bool? = nil) {
        self.space = space
        self.displayName = displayName
        self.role = role
        self.notificationsMuted = notificationsMuted
    }

    var areNotificationsMuted: Bool { notificationsMuted ?? false }
}

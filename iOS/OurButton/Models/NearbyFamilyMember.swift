import Foundation

struct NearbyFamilyMember: Identifiable, Equatable {
    let id: UUID
    var name: String
    var role: FamilyRole?
    var notificationsMuted: Bool? = nil
    var lastSeen: Date
    var isCurrentDevice: Bool
    var isLive: Bool = false
}

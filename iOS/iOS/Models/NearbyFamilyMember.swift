import Foundation

struct NearbyFamilyMember: Identifiable, Equatable {
    let id: UUID
    var name: String
    var role: FamilyRole?
    var lastSeen: Date
    var isCurrentDevice: Bool
}

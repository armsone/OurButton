import Foundation

/// 기기에 저장되는 사용자 역할.
enum FamilyRole: String, Codable, CaseIterable, Identifiable {
    case parent
    case general
    case child

    var id: String { rawValue }

    var title: String {
        switch self {
        case .parent: return "부모"
        case .general: return "일반"
        case .child: return "자녀"
        }
    }

    var subtitle: String {
        switch self {
        case .parent: return "음성과 호출을 주고받아요"
        case .general: return "음성과 호출을 주고받아요"
        case .child: return "음성과 호출을 주고받아요"
        }
    }

    var symbolName: String {
        switch self {
        case .parent: return "figure.and.child.holdinghands"
        case .general: return "person.fill"
        case .child: return "face.smiling"
        }
    }

    var usesParentExperience: Bool { self != .child }
}

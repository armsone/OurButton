import Foundation

/// 기기에 저장되는 사용자 역할.
enum FamilyRole: String, Codable, CaseIterable, Identifiable {
    case parent
    case child

    var id: String { rawValue }

    var title: String {
        switch self {
        case .parent: return "부모"
        case .child: return "자녀"
        }
    }

    var subtitle: String {
        switch self {
        case .parent: return "호출과 목소리를 주고받아요"
        case .child: return "목소리 없이 호출을 주고받아요"
        }
    }

    var symbolName: String {
        switch self {
        case .parent: return "figure.and.child.holdinghands"
        case .child: return "face.smiling"
        }
    }
}

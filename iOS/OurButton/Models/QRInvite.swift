import Foundation

/// 가족 공간 초대. QR 코드에는 `buttonapp://invite/v1?...` URL 문자열이 담긴다.
struct QRInvite: Equatable {
    static let scheme = "buttonapp"
    static let host = "invite"
    static let version = "v1"
    static let maxNameLength = 30

    let spaceID: UUID
    let spaceName: String
    let secret: String

    init(space: FamilySpace) {
        self.spaceID = space.id
        self.spaceName = space.name
        self.secret = space.secret
    }

    init(spaceID: UUID, spaceName: String, secret: String) {
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.secret = secret
    }

    var urlString: String {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.path = "/\(Self.version)"
        components.queryItems = [
            URLQueryItem(name: "space", value: spaceID.uuidString),
            URLQueryItem(name: "name", value: spaceName),
            URLQueryItem(name: "secret", value: secret),
        ]
        return components.url?.absoluteString ?? ""
    }

    var space: FamilySpace {
        FamilySpace(id: spaceID, name: spaceName, secret: secret)
    }

    static func parse(_ string: String) throws -> QRInvite {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed) else {
            throw QRInviteError.notAnInvite
        }
        guard components.scheme == scheme, components.host == host else {
            throw QRInviteError.notAnInvite
        }
        let versionPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard versionPath == version else {
            throw QRInviteError.unsupportedVersion(versionPath)
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        guard let spaceValue = value("space"), let spaceID = UUID(uuidString: spaceValue) else {
            throw QRInviteError.invalidSpaceID
        }
        guard let name = value("name")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.count <= maxNameLength else {
            throw QRInviteError.invalidName
        }
        guard let secret = value("secret"), isValidSecret(secret) else {
            throw QRInviteError.invalidSecret
        }
        return QRInvite(spaceID: spaceID, spaceName: name, secret: secret)
    }

    static func isValidSecret(_ secret: String) -> Bool {
        secret.count == 32 && secret.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
    }
}

enum QRInviteError: Error, Equatable, LocalizedError {
    case notAnInvite
    case unsupportedVersion(String)
    case invalidSpaceID
    case invalidName
    case invalidSecret

    var errorDescription: String? {
        switch self {
        case .notAnInvite: return "OurButton 앱의 초대 코드가 아니에요."
        case .unsupportedVersion: return "이 초대는 새 버전의 앱에서 만든 것이에요. 앱을 업데이트해 주세요."
        case .invalidSpaceID: return "초대 코드의 공간 정보가 올바르지 않아요."
        case .invalidName: return "초대 코드의 공간 이름이 올바르지 않아요."
        case .invalidSecret: return "초대 코드가 손상되었어요. 다시 스캔해 주세요."
        }
    }
}

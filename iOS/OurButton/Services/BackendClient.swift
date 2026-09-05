import Foundation

/// 원격 전송용 백엔드 구성. 비밀값은 없고, 서버 주소만 Info.plist의
/// `OurButtonBackendURL` 키 또는 UserDefaults(`backendURL`)에서 읽는다.
struct BackendConfiguration: Equatable {
    var baseURL: URL?

    var isConfigured: Bool { baseURL != nil }

    static func load(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> BackendConfiguration {
        if let stored = defaults.string(forKey: "backendURL"), let url = URL(string: stored) {
            return BackendConfiguration(baseURL: url)
        }
        if let plistValue = bundle.object(forInfoDictionaryKey: "OurButtonBackendURL") as? String,
           let url = URL(string: plistValue) {
            return BackendConfiguration(baseURL: url)
        }
        return BackendConfiguration(baseURL: nil)
    }
}

enum BackendError: Error, LocalizedError {
    case notConfigured
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "서버가 아직 구성되지 않았어요."
        case .httpError(let code): return "서버 오류 (HTTP \(code))"
        }
    }
}

/// 원격 전송 백엔드 추상화. MVP에는 실제 서버가 없으며,
/// HTTP 형태만 프로덕션과 같게 잡아 둔다.
protocol BackendClient: Sendable {
    func registerDevice(tokenHex: String, space: FamilySpace, deviceID: UUID,
                        name: String, role: FamilyRole, environment: String) async throws
    func send(_ event: CallEvent, spaceSecret: String) async throws
    func fetchEvent(id: UUID, space: FamilySpace) async throws -> CallEvent
    func fetchMembers(space: FamilySpace) async throws -> [RemoteFamilyMember]
    func fetchEvents(space: FamilySpace, deviceID: UUID, cursor: String?) async throws -> RemoteEventPage
    func acknowledgeEvent(id: UUID, space: FamilySpace, deviceID: UUID) async throws
    func setNotificationsMuted(_ muted: Bool, space: FamilySpace, deviceID: UUID) async throws
}

struct RemoteFamilyMember: Decodable, Sendable {
    let deviceID: UUID
    let name: String
    let role: FamilyRole
    let notificationsMuted: Bool?
}

struct RemoteMembershipSnapshot: Decodable, Sendable {
    let spaceName: String?
    let members: [RemoteFamilyMember]
}

struct RemoteEventPage: Sendable, Equatable {
    let events: [CallEvent]
    let cursor: String?
    let hasMore: Bool
}

struct HTTPBackendClient: BackendClient {
    let configuration: BackendConfiguration
    var session: URLSession = .shared

    func registerDevice(tokenHex: String, space: FamilySpace, deviceID: UUID,
                        name: String, role: FamilyRole, environment: String) async throws {
        struct Body: Encodable {
            let token: String
            let spaceID: UUID
            let spaceName: String
            let secret: String
            let deviceID: UUID
            let name: String
            let role: FamilyRole
            let environment: String
            let platform = "ios"
        }
        try await post(path: "v1/devices", body: Body(
            token: tokenHex,
            spaceID: space.id,
            spaceName: space.name,
            secret: space.secret,
            deviceID: deviceID,
            name: name,
            role: role,
            environment: environment
        ))
    }

    func send(_ event: CallEvent, spaceSecret: String) async throws {
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var request = URLRequest(url: baseURL.appending(path: "v1/spaces/\(event.spaceID.uuidString)/calls"))
        request.timeoutInterval = 12
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(spaceSecret, forHTTPHeaderField: "X-Space-Secret")
        request.httpBody = try CallEventCoder.encode(event)
        try await perform(request)
    }

    func fetchEvent(id: UUID, space: FamilySpace) async throws -> CallEvent {
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var request = URLRequest(url: baseURL.appending(
            path: "v1/spaces/\(space.id.uuidString)/calls/\(id.uuidString)"
        ))
        request.timeoutInterval = 12
        request.setValue(space.secret, forHTTPHeaderField: "X-Space-Secret")
        let data = try await perform(request)
        return try CallEventCoder.decode(data)
    }

    func fetchMembers(space: FamilySpace) async throws -> [RemoteFamilyMember] {
        try await fetchMembershipSnapshot(space: space).members
    }

    func fetchMembershipSnapshot(space: FamilySpace) async throws -> RemoteMembershipSnapshot {
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var request = URLRequest(url: baseURL.appending(
            path: "v1/spaces/\(space.id.uuidString)/members"
        ))
        request.timeoutInterval = 12
        request.setValue(space.secret, forHTTPHeaderField: "X-Space-Secret")
        return try JSONDecoder().decode(RemoteMembershipSnapshot.self, from: await perform(request))
    }

    func fetchEvents(space: FamilySpace, deviceID: UUID, cursor: String?) async throws -> RemoteEventPage {
        struct Response: Decodable {
            let events: [CallEvent]
            let cursor: String?
            let hasMore: Bool
        }
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var components = URLComponents(
            url: baseURL.appending(path: "v1/spaces/\(space.id.uuidString)/events"),
            resolvingAgainstBaseURL: false
        )
        var queryItems = [URLQueryItem(name: "deviceID", value: deviceID.uuidString)]
        if let cursor { queryItems.append(URLQueryItem(name: "cursor", value: cursor)) }
        components?.queryItems = queryItems
        guard let url = components?.url else { throw BackendError.notConfigured }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(space.secret, forHTTPHeaderField: "X-Space-Secret")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let response = try decoder.decode(Response.self, from: await perform(request))
        for event in response.events { try CallEventCoder.validate(event) }
        return RemoteEventPage(events: response.events, cursor: response.cursor, hasMore: response.hasMore)
    }

    func acknowledgeEvent(id: UUID, space: FamilySpace, deviceID: UUID) async throws {
        struct Body: Encodable { let deviceID: UUID }
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var request = URLRequest(url: baseURL.appending(
            path: "v1/spaces/\(space.id.uuidString)/events/\(id.uuidString)/ack"
        ))
        request.timeoutInterval = 12
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(space.secret, forHTTPHeaderField: "X-Space-Secret")
        request.httpBody = try JSONEncoder().encode(Body(deviceID: deviceID))
        try await perform(request)
    }

    func setNotificationsMuted(_ muted: Bool, space: FamilySpace, deviceID: UUID) async throws {
        struct Body: Encodable {
            let spaceID: UUID
            let secret: String
            let deviceID: UUID
            let notificationsMuted: Bool
        }
        try await post(path: "v1/devices", body: Body(
            spaceID: space.id,
            secret: space.secret,
            deviceID: deviceID,
            notificationsMuted: muted
        ))
    }

    private func post(path: String, body: some Encodable) async throws {
        guard let baseURL = configuration.baseURL else { throw BackendError.notConfigured }
        var request = URLRequest(url: baseURL.appending(path: path))
        request.timeoutInterval = 12
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        try await perform(request)
    }

    @discardableResult
    private func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BackendError.httpError(http.statusCode)
        }
        return data
    }
}

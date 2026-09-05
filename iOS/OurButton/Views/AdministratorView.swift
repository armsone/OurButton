import SwiftUI
import Observation

struct AdministratorSpace: Decodable, Identifiable {
    var id: UUID { spaceID }
    let spaceID: UUID
    var name: String
    var members: [AdministratorMember]
}

struct AdministratorMember: Decodable, Identifiable {
    var id: UUID { deviceID }
    let deviceID: UUID
    let name: String
    var role: FamilyRole
}

@MainActor
@Observable
private final class AdministratorSession {
    var spaces: [AdministratorSpace] = []
    var isBusy = false
    var errorMessage: String?
    private(set) var token: String?
    private var expiresAt: Date?
    var configuration = BackendConfiguration.load()

    func login(username: String, password: String) async {
        await execute {
            struct Session: Decodable { let token: String; let expiresAt: String }
            let data = try await self.request("v1/admin/sessions", method: "POST",
                body: ["username": username.trimmingCharacters(in: .whitespacesAndNewlines), "password": password],
                authenticated: false)
            let result = try JSONDecoder().decode(Session.self, from: data)
            self.token = result.token
            self.expiresAt = ISO8601DateFormatter().date(from: result.expiresAt)
                ?? ISO8601DateFormatter.fractional.date(from: result.expiresAt)
            try await self.loadSpaces()
        }
    }

    func refresh() async {
        await execute { try await self.loadSpaces() }
    }

    func logout() async {
        guard !isBusy else { return }
        isBusy = true
        _ = try? await request("v1/admin/sessions/current", method: "DELETE")
        clearSession()
        isBusy = false
    }

    func rename(_ space: AdministratorSpace, name: String) async {
        await execute {
            _ = try await self.request("v1/admin/spaces/\(space.id.uuidString)", method: "PATCH",
                body: ["name": name.trimmingCharacters(in: .whitespacesAndNewlines)])
            try await self.loadSpaces()
        }
    }

    func changeRole(space: AdministratorSpace, member: AdministratorMember, role: FamilyRole) async {
        await execute {
            _ = try await self.request("v1/admin/spaces/\(space.id.uuidString)/members/\(member.id.uuidString)",
                method: "PATCH", body: ["role": role.rawValue])
            try await self.loadSpaces()
        }
    }

    func delete(_ space: AdministratorSpace) async {
        await execute {
            _ = try await self.request("v1/admin/spaces/\(space.id.uuidString)", method: "DELETE")
            self.spaces.removeAll { $0.id == space.id }
        }
    }

    private func loadSpaces() async throws {
        struct Response: Decodable { let spaces: [AdministratorSpace] }
        spaces = try JSONDecoder().decode(Response.self,
            from: await request("v1/admin/spaces")).spaces
    }

    private func clearSession() {
        token = nil
        expiresAt = nil
        spaces = []
    }

    private func execute(_ operation: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await operation()
        } catch let error as AdminError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "서버에 연결하지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }

    private func request(_ path: String, method: String = "GET", body: [String: String]? = nil,
                         authenticated: Bool = true) async throws -> Data {
        guard let baseURL = configuration.baseURL else { throw AdminError.unavailable }
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if authenticated {
            guard let token, expiresAt.map({ $0 > .now }) ?? true else {
                clearSession()
                throw AdminError.expired
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AdminError.unavailable }
        switch http.statusCode {
        case 200..<300: return data
        case 401:
            if authenticated { clearSession() }
            throw authenticated ? AdminError.expired : AdminError.invalidLogin
        case 429: throw AdminError.tooManyAttempts
        case 503: throw AdminError.notConfigured
        case 404: throw AdminError.missing
        default: throw AdminError.unavailable
        }
    }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}

private enum AdminError: LocalizedError {
    case unavailable, invalidLogin, expired, tooManyAttempts, notConfigured, missing
    var errorDescription: String? {
        switch self {
        case .unavailable: return "요청을 처리하지 못했어요. 잠시 후 다시 시도해 주세요."
        case .invalidLogin: return "아이디 또는 비밀번호가 올바르지 않아요."
        case .expired: return "관리자 로그인이 만료됐어요. 다시 로그인해 주세요."
        case .tooManyAttempts: return "로그인 시도가 많아요. 잠시 후 다시 시도해 주세요."
        case .notConfigured: return "서버의 관리자 계정이 아직 준비되지 않았어요."
        case .missing: return "방 또는 참여자가 더 이상 존재하지 않아요. 목록을 새로고침해 주세요."
        }
    }
}

struct AdministratorView: View {
    @Environment(AppModel.self) private var model
    @State private var session = AdministratorSession()
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        Form {
            if session.token == nil {
                Section {
                    TextField("아이디", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("비밀번호", text: $password)
                        .textContentType(.password)
                    Button("로그인") {
                        let enteredPassword = password
                        password = ""
                        Task { await session.login(username: username, password: enteredPassword) }
                    }
                    .disabled(session.isBusy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                } header: {
                    Label("관리자 로그인", systemImage: "person.badge.key.fill")
                } footer: {
                    Text("참여하지 않은 방도 관리할 수 있어요. 관리자 조회는 참여자 목록에 표시되지 않고 알림을 등록하지 않아요.")
                }
            } else {
                Section {
                    if session.spaces.isEmpty {
                        Text("현재 만들어진 방이 없어요.").foregroundStyle(.secondary)
                    }
                    ForEach(session.spaces) { space in
                        NavigationLink {
                            AdministratorSpaceView(session: session, spaceID: space.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(space.name)
                                Text("참여자 \(space.members.count)명")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("목록 새로고침") { Task { await session.refresh() } }
                        .disabled(session.isBusy)
                } header: {
                    Label("전체 방 · \(session.spaces.count)개", systemImage: "person.3.fill")
                }
                Section {
                    Button("관리자 로그아웃") { Task { await session.logout() } }
                        .disabled(session.isBusy)
                }
            }
            if session.isBusy { ProgressView("처리 중…") }
            if let message = session.errorMessage {
                Section { Text(message).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(CalmBackground())
        .bkNavigationTitle("관리자 모드", symbolName: "person.badge.key.fill")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.configuration = model.backendConfiguration }
    }
}

private struct AdministratorSpaceView: View {
    let session: AdministratorSession
    let spaceID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var showDeleteConfirmation = false

    private var space: AdministratorSpace? { session.spaces.first { $0.id == spaceID } }

    var body: some View {
        Form {
            if let space {
                Section {
                    TextField("방 이름", text: $name)
                    Button("방 이름 저장") { Task { await session.rename(space, name: name) } }
                        .disabled(session.isBusy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80 || name == space.name)
                } header: {
                    Label("방 이름", systemImage: "pencil")
                }
                Section {
                    if space.members.isEmpty {
                        Text("참여자가 없어요.").foregroundStyle(.secondary)
                    }
                    ForEach(space.members) { member in
                        Picker(member.name, selection: Binding(
                            get: { member.role },
                            set: { role in Task { await session.changeRole(space: space, member: member, role: role) } }
                        )) {
                            ForEach(FamilyRole.allCases) { role in Text(role.title).tag(role) }
                        }
                        .disabled(session.isBusy)
                    }
                } header: {
                    Label("참여자 · \(space.members.count)명", systemImage: "person.3.fill")
                }
                Section {
                    Button("방 삭제", role: .destructive) { showDeleteConfirmation = true }
                        .disabled(session.isBusy)
                } footer: {
                    Text("삭제하면 모든 참여자가 이 방을 더 이상 사용할 수 없어요.")
                }
                if session.isBusy { ProgressView("처리 중…") }
                if let message = session.errorMessage { Text(message).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(CalmBackground())
        .bkNavigationTitle("방 관리", symbolName: "person.3.fill")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = space?.name ?? "" }
        .onChange(of: space == nil) { _, missing in if missing { dismiss() } }
        .confirmationDialog("‘\(space?.name ?? "")’ 방을 삭제할까요?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            if let space {
                Button("방 삭제", role: .destructive) { Task { await session.delete(space) } }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("모든 참여자가 이 방을 사용할 수 없게 돼요. 삭제한 방은 복구할 수 없어요.")
        }
    }
}

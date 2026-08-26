import Foundation

struct KnownFamilyMember: Codable, Equatable, Identifiable {
    var id: UUID { deviceID }
    let spaceID: UUID
    let deviceID: UUID
    var name: String
    var role: FamilyRole?
    var notificationsMuted: Bool?
    var lastSeen: Date
}

/// 인증된 동일 공간 통신으로 한 번 확인한 기기를 연결 종료 뒤에도 유지합니다.
final class KnownMemberStore {
    private let fileManager: FileManager
    private let fileURL: URL
    private(set) var entries: [KnownFamilyMember]

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseURL = directoryURL ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("ButtonKnownMembers", isDirectory: true)
        self.fileURL = baseURL.appendingPathComponent("members.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([KnownFamilyMember].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
    }

    func members(in spaceID: UUID) -> [KnownFamilyMember] {
        entries.filter { $0.spaceID == spaceID }
    }

    func upsertAuthenticatedEvent(_ event: CallEvent, at date: Date = .now) {
        guard let deviceID = event.senderID,
              let name = normalizedName(event.senderName) else { return }
        upsert(
            spaceID: event.spaceID,
            deviceID: deviceID,
            name: name,
            role: event.senderRole,
            notificationsMuted: nil,
            at: date,
            serverAuthoritative: false
        )
    }

    func upsertServer(_ member: RemoteFamilyMember, spaceID: UUID, at date: Date = .now) {
        guard let name = normalizedName(member.name) else { return }
        upsert(
            spaceID: spaceID,
            deviceID: member.deviceID,
            name: name,
            role: member.role,
            notificationsMuted: member.notificationsMuted,
            at: date,
            serverAuthoritative: true
        )
    }

    /// 구버전 이력 중 실제 deviceID가 남아 있는 ACK만 안전하게 복원합니다.
    /// 이름만 있는 이력은 다른 사람과 충돌할 수 있어 식별자로 만들지 않습니다.
    func backfillAcknowledgedMembers(from history: [CallHistoryEntry]) {
        for entry in history {
            if entry.direction == .received,
               let deviceID = entry.counterpartID,
               let name = normalizedName(entry.counterpartName) {
                upsert(
                    spaceID: entry.spaceID,
                    deviceID: deviceID,
                    name: name,
                    role: entry.counterpartRole,
                    notificationsMuted: nil,
                    at: entry.date,
                    serverAuthoritative: false
                )
                continue
            }
            guard entry.direction == .sent else { continue }
            for (index, key) in (entry.acknowledgementKeys ?? []).enumerated() {
                guard let deviceID = UUID(uuidString: key),
                      entry.acknowledgedBy.indices.contains(index),
                      let name = normalizedName(entry.acknowledgedBy[index]) else { continue }
                upsert(
                    spaceID: entry.spaceID,
                    deviceID: deviceID,
                    name: name,
                    role: nil,
                    notificationsMuted: nil,
                    at: entry.date,
                    serverAuthoritative: false
                )
            }
        }
    }

    func remove(spaceID: UUID) {
        entries.removeAll { $0.spaceID == spaceID }
        persist()
    }

    private func upsert(spaceID: UUID, deviceID: UUID, name: String, role: FamilyRole?,
                        notificationsMuted: Bool?, at date: Date, serverAuthoritative: Bool) {
        if let index = entries.firstIndex(where: {
            $0.spaceID == spaceID && $0.deviceID == deviceID
        }) {
            entries[index].name = name
            if serverAuthoritative || role != nil { entries[index].role = role ?? entries[index].role }
            if serverAuthoritative { entries[index].notificationsMuted = notificationsMuted ?? false }
            entries[index].lastSeen = max(entries[index].lastSeen, date)
        } else {
            entries.append(KnownFamilyMember(
                spaceID: spaceID,
                deviceID: deviceID,
                name: name,
                role: role,
                notificationsMuted: serverAuthoritative ? (notificationsMuted ?? false) : nil,
                lastSeen: date
            ))
        }
        persist()
    }

    private func normalizedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    private func persist() {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            // 연결 목록은 캐시이며 호출 전송을 막지 않습니다.
        }
    }
}

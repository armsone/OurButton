import Foundation

/// 서버가 잠시 끊겨도 같은 이벤트 ID로 다시 보낼 수 있도록 보관하는 작은 전송함입니다.
struct PendingRemoteCall: Codable, Equatable, Identifiable {
    var id: UUID { event.id }
    let event: CallEvent
    let space: FamilySpace
    let queuedAt: Date
}

final class PendingRemoteCallStore {
    static let maximumCount = 12
    static let retention: TimeInterval = 24 * 60 * 60

    private let fileManager: FileManager
    private let fileURL: URL
    private(set) var entries: [PendingRemoteCall]

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let applicationSupportURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        let baseURL = directoryURL ?? applicationSupportURL
            .appendingPathComponent("ButtonPendingCalls", isDirectory: true)
        self.fileURL = baseURL.appendingPathComponent("outbox.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([PendingRemoteCall].self, from: data) {
            let cutoff = Date.now.addingTimeInterval(-Self.retention)
            self.entries = Array(decoded.filter { $0.queuedAt >= cutoff }.suffix(Self.maximumCount))
        } else {
            self.entries = []
        }
    }

    @discardableResult
    func enqueue(event: CallEvent, space: FamilySpace, at date: Date = .now) -> Bool {
        guard event.spaceID == space.id else { return false }
        entries.removeAll { date.timeIntervalSince($0.queuedAt) > Self.retention }
        entries.removeAll { $0.id == event.id }
        guard entries.count < Self.maximumCount else { return false }
        entries.append(PendingRemoteCall(event: event, space: space, queuedAt: date))
        return persist()
    }

    func remove(id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        _ = persist()
    }

    private func persist() -> Bool {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

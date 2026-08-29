import Foundation

struct CallHistoryEntry: Codable, Equatable, Identifiable {
    enum Direction: String, Codable {
        case sent
        case received
    }

    let id: UUID
    let spaceID: UUID
    let kind: CallEvent.Kind
    let direction: Direction
    let counterpartName: String
    var counterpartID: UUID?
    var counterpartRole: FamilyRole?
    let date: Date
    var acknowledgedBy: [String]
    var acknowledgementKeys: [String]?
    var intendedRecipientCount: Int?
    var voiceFileName: String?

    var hasReplayableVoice: Bool {
        kind == .voiceMessage && voiceFileName != nil
    }

    var pendingRecipientCount: Int {
        guard direction == .sent, let intendedRecipientCount else { return 0 }
        return max(0, intendedRecipientCount - Set(acknowledgementKeys ?? acknowledgedBy).count)
    }
}

/// 호출 메타데이터와 짧은 음성을 Application Support에 기기 내부 보관한다.
/// 같은 호출이 Wi-Fi·Bluetooth·APNs로 중복 도착해도 event id로 한 번만 기록한다.
final class CallHistoryStore {
    static let maxEntries = 20
    static let maxVoiceEntries = 10

    private(set) var entries: [CallHistoryEntry]

    private let fileManager: FileManager
    private let directoryURL: URL
    private let indexURL: URL
    private let maxEntries: Int
    private let maxVoiceEntries: Int

    init(directoryURL: URL? = nil,
         fileManager: FileManager = .default,
         maxEntries: Int = CallHistoryStore.maxEntries,
         maxVoiceEntries: Int = CallHistoryStore.maxVoiceEntries) {
        self.fileManager = fileManager
        self.maxEntries = max(1, maxEntries)
        self.maxVoiceEntries = max(0, maxVoiceEntries)
        let baseURL = directoryURL ?? fileManager.urls(for: .applicationSupportDirectory,
                                                       in: .userDomainMask)[0]
            .appendingPathComponent("ButtonCallHistory", isDirectory: true)
        self.directoryURL = baseURL
        self.indexURL = baseURL.appendingPathComponent("history.json")
        try? fileManager.createDirectory(at: baseURL, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excludedURL = baseURL
        try? excludedURL.setResourceValues(values)
        self.entries = Self.loadEntries(from: indexURL)
        removeMissingVoiceReferences()
        trimIfNeeded()
        removeOrphanedVoiceFiles()
        persist()
    }

    func recordSent(_ event: CallEvent, targetName: String?, intendedRecipientCount: Int = 0) {
        record(event, direction: .sent, counterpartName: targetName ?? "모두",
               counterpartID: event.targetIDs == nil ? event.targetID : nil,
               counterpartRole: nil,
               intendedRecipientCount: max(0, intendedRecipientCount))
    }

    func recordReceived(_ event: CallEvent) {
        record(event, direction: .received, counterpartName: event.senderName,
               counterpartID: event.senderID, counterpartRole: event.senderRole)
    }

    @discardableResult
    func markAcknowledged(eventID: UUID, by name: String, recipientID: UUID? = nil) -> Bool {
        guard let index = entries.firstIndex(where: {
            $0.id == eventID && $0.direction == .sent
        }) else { return false }
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = recipientID?.uuidString.lowercased() ?? "name:\(normalizedName)"
        guard !normalizedName.isEmpty,
              !(entries[index].acknowledgementKeys ?? []).contains(key) else { return true }
        entries[index].acknowledgedBy.append(normalizedName)
        entries[index].acknowledgementKeys = (entries[index].acknowledgementKeys ?? []) + [key]
        persist()
        return true
    }

    func voiceData(for entry: CallHistoryEntry) -> Data? {
        guard let fileName = entry.voiceFileName else { return nil }
        return try? Data(contentsOf: directoryURL.appendingPathComponent(fileName))
    }

    func clear() {
        removeAllVoiceFiles()
        entries = []
        persist()
    }

    func clear(spaceID: UUID) {
        let removed = entries.filter { $0.spaceID == spaceID }
        removed.forEach(removeVoiceFile)
        entries.removeAll { $0.spaceID == spaceID }
        persist()
    }

    private func record(_ event: CallEvent,
                        direction: CallHistoryEntry.Direction,
                        counterpartName: String,
                        counterpartID: UUID? = nil,
                        counterpartRole: FamilyRole? = nil,
                        intendedRecipientCount: Int? = nil) {
        guard [.quietAlert, .siren, .dingDong, .voiceMessage].contains(event.kind),
              !entries.contains(where: { $0.id == event.id }) else { return }

        var voiceFileName: String?
        if event.kind == .voiceMessage, let data = event.voiceData, !data.isEmpty {
            let fileName = "\(event.id.uuidString).m4a"
            let fileURL = directoryURL.appendingPathComponent(fileName)
            if (try? data.write(to: fileURL, options: .atomic)) != nil {
                voiceFileName = fileName
            }
        }

        entries.insert(CallHistoryEntry(
            id: event.id,
            spaceID: event.spaceID,
            kind: event.kind,
            direction: direction,
            counterpartName: counterpartName,
            counterpartID: counterpartID,
            counterpartRole: counterpartRole,
            date: event.sentAt,
            acknowledgedBy: [],
            acknowledgementKeys: [],
            intendedRecipientCount: intendedRecipientCount,
            voiceFileName: voiceFileName
        ), at: 0)
        trimIfNeeded()
        persist()
    }

    private func trimIfNeeded() {
        while entries.count > maxEntries {
            removeVoiceFile(for: entries.removeLast())
        }

        let voiceIndexes = entries.indices.filter { entries[$0].voiceFileName != nil }
        for index in voiceIndexes.dropFirst(maxVoiceEntries) {
            removeVoiceFile(for: entries[index])
            entries[index].voiceFileName = nil
        }
    }

    private func removeMissingVoiceReferences() {
        for index in entries.indices {
            guard let fileName = entries[index].voiceFileName else { continue }
            if !fileManager.fileExists(atPath: directoryURL.appendingPathComponent(fileName).path) {
                entries[index].voiceFileName = nil
            }
        }
    }

    private func removeVoiceFile(for entry: CallHistoryEntry) {
        guard let fileName = entry.voiceFileName else { return }
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(fileName))
    }

    private func removeOrphanedVoiceFiles() {
        let referencedNames = Set(entries.compactMap(\.voiceFileName))
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files where file.pathExtension == "m4a" && !referencedNames.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    private func removeAllVoiceFiles() {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files where file.pathExtension == "m4a" {
            try? fileManager.removeItem(at: file)
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func loadEntries(from url: URL) -> [CallHistoryEntry] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([CallHistoryEntry].self, from: data) else {
            return []
        }
        return decoded.filter { [.quietAlert, .siren, .dingDong, .voiceMessage].contains($0.kind) }
    }
}

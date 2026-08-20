import Foundation

struct RemoteCallReference: Sendable {
    let eventID: UUID
    let spaceID: UUID
}

@MainActor
enum RemoteNotificationRouter {
    static var handler: ((RemoteCallReference) async -> Bool)?

    @discardableResult
    static func route(_ userInfo: [AnyHashable: Any]) async -> Bool {
        guard let button = userInfo["button"] as? [String: Any],
              let eventText = button["eventID"] as? String,
              let eventID = UUID(uuidString: eventText),
              let spaceText = button["spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceText) else { return false }
        return await handler?(RemoteCallReference(eventID: eventID, spaceID: spaceID)) ?? false
    }
}

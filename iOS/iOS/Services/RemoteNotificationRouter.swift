import Foundation

struct RemoteCallReference: Sendable {
    let eventID: UUID
    let spaceID: UUID
}

enum RemoteNotificationRoutingResult: Equatable {
    case notHandled
    case handled
    case suppressed

    var receivedData: Bool { self != .notHandled }
}

@MainActor
enum RemoteNotificationRouter {
    static var handler: ((RemoteCallReference) async -> RemoteNotificationRoutingResult)?

    @discardableResult
    static func route(_ userInfo: [AnyHashable: Any]) async -> RemoteNotificationRoutingResult {
        guard let button = userInfo["button"] as? [String: Any],
              let eventText = button["eventID"] as? String,
              let eventID = UUID(uuidString: eventText),
              let spaceText = button["spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceText) else { return .notHandled }
        return await handler?(RemoteCallReference(eventID: eventID, spaceID: spaceID)) ?? .notHandled
    }
}

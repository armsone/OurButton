import Foundation
import UserNotifications

/// 백그라운드에서 BLE 호출을 받았을 때 시스템 알림으로 전달한다.
@MainActor
final class LocalCallNotificationService {
    static let dingDongSoundName = UNNotificationSoundName("dingdong3.wav")
    static let sirenSoundName = UNNotificationSoundName("siren.wav")

    func requestAuthorization() {
        Task { await ensureAuthorization() }
    }

    func ensureAuthorization() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func schedule(for event: CallEvent) {
        guard event.kind == .quietAlert || event.kind == .siren || event.kind == .dingDong else { return }

        let content = UNMutableNotificationContent()
        content.title = "버튼"
        content.subtitle = switch event.kind {
        case .siren: "사이렌 알림"
        case .dingDong: "띵동 알림"
        default: "조용히 알림"
        }
        content.body = "\(event.senderName)님이 불렀어요."
        content.threadIdentifier = "family-call-\(event.spaceID.uuidString)"
        content.sound = switch event.kind {
        case .siren: UNNotificationSound(named: Self.sirenSoundName)
        case .dingDong: UNNotificationSound(named: Self.dingDongSoundName)
        default: nil
        }

        let identifier = "family-call-\(event.id.uuidString)"
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func clearDeliveredCalls() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            let identifiers = notifications
                .filter {
                    $0.request.identifier.hasPrefix("family-call-") ||
                    $0.request.content.threadIdentifier.hasPrefix("family-call-")
                }
                .map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    }

    func deliveredRemoteVoiceUserInfos() async -> [[AnyHashable: Any]] {
        await UNUserNotificationCenter.current().deliveredNotifications()
            .compactMap { notification in
                let userInfo = notification.request.content.userInfo
                guard let button = userInfo["button"] as? [String: Any],
                      button["kind"] as? String == CallEvent.Kind.voiceMessage.rawValue else {
                    return nil
                }
                return userInfo
            }
    }

}

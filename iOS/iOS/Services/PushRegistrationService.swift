import UIKit
import UserNotifications
import Observation

/// APNs 등록 상태. 알림 권한과 디바이스 토큰 확보까지가 앱의 책임이고,
/// 토큰을 서버에 올려 실제 원격 호출을 보내는 일은 백엔드 구성이 필요하다.
enum PushStatus: Equatable {
    case notRequested
    case denied
    case waitingForToken
    case registered(tokenHex: String)
    case failed(String)

    var description: String {
        switch self {
        case .notRequested: return "알림 권한을 아직 요청하지 않음"
        case .denied: return "알림 권한이 거부됨 (설정에서 변경 가능)"
        case .waitingForToken: return "APNs 토큰 발급 대기 중"
        case .registered: return "APNs 등록 완료"
        case .failed(let reason): return "APNs 등록 실패: \(reason)"
        }
    }
}

@MainActor
@Observable
final class PushRegistrationService {
    static let shared = PushRegistrationService()

    private(set) var status: PushStatus = .notRequested
    var onTokenChange: ((String) -> Void)?

    private init() {}

    /// 사용자가 원격 알림 기능을 켤 때만 호출한다.
    func requestRegistration() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else {
                status = .denied
                return
            }
            status = .waitingForToken
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// 이미 알림을 허용한 기기는 앱을 열 때마다 APNs 토큰을 갱신한다.
    func refreshRegistrationIfAuthorized() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized ||
                settings.authorizationStatus == .provisional ||
                settings.authorizationStatus == .ephemeral else { return }
        status = .waitingForToken
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didReceiveDeviceToken(_ token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        status = .registered(tokenHex: hex)
        onTokenChange?(hex)
    }

    func didFailToRegister(_ error: Error) {
        status = .failed(error.localizedDescription)
    }
}

import Foundation

enum TransportStatus: Equatable {
    case idle
    case searching
    case connected(peerCount: Int)
    case demo

    var description: String {
        switch self {
        case .idle: return "꺼짐"
        case .searching: return "가족 기기를 찾는 중…"
        case .connected(let count): return "근처 기기 \(count)대와 연결됨"
        case .demo: return "데모 모드"
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        if case .demo = self { return true }
        return false
    }
}

enum TransportError: Error, LocalizedError {
    case noPeers
    case sendFailed(String)

    var errorDescription: String? {
        switch self {
        case .noPeers:
            return "연결된 가족 기기가 없어요. 상대 기기에서 앱이 켜져 있는지 확인해 주세요."
        case .sendFailed(let reason):
            return "전송에 실패했어요. (\(reason))"
        }
    }
}

/// 호출 이벤트를 실어 나르는 전송 계층. 등록된 가족 공간 안에서만 동작해야 한다.
@MainActor
protocol CallTransport: AnyObject {
    var status: TransportStatus { get }
    var onEvent: ((CallEvent) -> Void)? { get set }
    var onStatusChange: ((TransportStatus) -> Void)? { get set }

    func start(space: FamilySpace, displayName: String)
    func stop()
    func send(_ event: CallEvent) throws
}

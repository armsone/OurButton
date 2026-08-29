import Foundation

/// 상대 기기 없이 흐름을 확인하기 위한 데모 전송.
/// 보낸 이벤트를 잠시 후 이 기기로 되돌려 수신 화면까지 보여 준다.
@MainActor
final class LocalDemoTransport: CallTransport {
    private(set) var status: TransportStatus = .idle {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    var onEvent: ((CallEvent) -> Void)?
    var onStatusChange: ((TransportStatus) -> Void)?

    private var space: FamilySpace?

    func start(space: FamilySpace, displayName: String) {
        self.space = space
        status = .demo
    }

    func stop() {
        space = nil
        status = .idle
    }

    func send(_ event: CallEvent) throws {
        let data = try CallEventCoder.encode(event)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self, self.space != nil,
                  let echoed = try? CallEventCoder.decode(data) else { return }
            self.onEvent?(echoed)
        }
    }
}

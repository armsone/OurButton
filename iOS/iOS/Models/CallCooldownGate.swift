import Foundation

/// 가족 호출을 연속으로 보내지 못하도록 일정 시간 동안 잠그는 단순한 시간 게이트다.
struct CallCooldownGate {
    let duration: TimeInterval
    private(set) var expiresAt: Date?

    mutating func beginIfAvailable(at date: Date = .now) -> Bool {
        guard remainingSeconds(at: date) == 0 else { return false }
        expiresAt = date.addingTimeInterval(duration)
        return true
    }

    func remainingSeconds(at date: Date = .now) -> Int {
        guard let expiresAt else { return 0 }
        return max(0, Int(ceil(expiresAt.timeIntervalSince(date))))
    }

    mutating func reset() {
        expiresAt = nil
    }
}

import AVFoundation
import UIKit

/// 가족 호출을 받았을 때 후면 LED를 짧게 반복 점멸한다.
@MainActor
final class FlashAlertService {
    private var flashTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func flash(times: Int = 3) {
        stop()

        guard let device = AVCaptureDevice.default(for: .video),
              device.hasTorch,
              device.isTorchAvailable else { return }

        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.stop() }
        }

        flashTask = Task { [weak self] in
            guard let self else { return }
            defer {
                setTorch(false, on: device)
                endBackgroundTask()
                flashTask = nil
            }

            for index in 0..<times {
                guard !Task.isCancelled else { return }
                setTorch(true, on: device)
                try? await Task.sleep(for: .milliseconds(220))
                setTorch(false, on: device)

                if index < times - 1 {
                    try? await Task.sleep(for: .milliseconds(220))
                }
            }
        }
    }

    func stop() {
        flashTask?.cancel()
        flashTask = nil
        if let device = AVCaptureDevice.default(for: .video), device.hasTorch {
            setTorch(false, on: device)
        }
        endBackgroundTask()
    }

    private func setTorch(_ enabled: Bool, on device: AVCaptureDevice) {
        guard device.isTorchAvailable else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if enabled {
                try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else {
                device.torchMode = .off
            }
        } catch {
            // 잠금 화면이나 시스템 카메라 사용 중에는 iOS가 토치를 거부할 수 있다.
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

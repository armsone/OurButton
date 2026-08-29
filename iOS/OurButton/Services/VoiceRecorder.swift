import AVFoundation
import Observation

/// "직접 부르기"용 짧은 음성 메시지 녹음기. 최대 15초, AAC(m4a).
@MainActor
@Observable
final class VoiceRecorder {
    enum State: Equatable {
        case idle
        case denied
        /// 마이크 권한 응답을 기다리는 중. 이 사이에 손을 떼면 녹음을 시작하지 않는다.
        case requestingPermission
        case recording(started: Date)
        case recorded(duration: TimeInterval)
    }

    static let maxDuration: TimeInterval = 15

    private(set) var state: State = .idle
    private(set) var recordedData: Data?

    private var recorder: AVAudioRecorder?
    private var stopTask: Task<Void, Never>?
    /// 사용자가 현재 버튼을 누르고 있는지. 권한 응답이 늦게 와도 이 값으로
    /// "이미 손을 뗐으면 녹음을 시작하지 않는다"를 판별한다.
    private var isHeld = false
    private let fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("voice-message.m4a")

    /// 권한 창이 버튼을 누르는 제스처를 끊지 않도록 화면 진입 시 먼저 권한을 확인한다.
    func preparePermission() async {
        guard recorder == nil, !isHeld else { return }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            state = .idle
        case .denied:
            state = .denied
        case .undetermined:
            state = .requestingPermission
            let granted = await AVAudioApplication.requestRecordPermission()
            state = granted ? .idle : .denied
        @unknown default:
            state = .denied
        }
    }

    /// 버튼을 누른 순간 호출한다. 최초 호출 시 마이크 권한을 비동기로 확인한다.
    func beginPressHold() {
        guard !isHeld else { return }
        isHeld = true
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            startRecordingInternal()
        case .denied:
            state = .denied
            isHeld = false
        case .undetermined:
            state = .requestingPermission
            Task { [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                self?.permissionResolved(granted: granted)
            }
        @unknown default:
            state = .denied
            isHeld = false
        }
    }

    /// 버튼에서 손을 뗀 순간 호출한다. 녹음 중이면 멈추고 결과를 확정한다.
    func endPressHold() {
        guard isHeld else { return }
        isHeld = false
        stopTask?.cancel()
        if case .recording = state {
            finishRecording()
        }
        // .requestingPermission 상태였다면 permissionResolved에서 isHeld == false를 보고 시작을 취소한다.
    }

    func reset() {
        isHeld = false
        stopTask?.cancel()
        recorder?.stop()
        recorder = nil
        recordedData = nil
        state = .idle
    }

    private func permissionResolved(granted: Bool) {
        guard state == .requestingPermission else { return }
        guard granted else {
            state = .denied
            isHeld = false
            return
        }
        guard isHeld else {
            // 권한 응답이 오기 전에 이미 손을 뗐다.
            state = .idle
            return
        }
        startRecordingInternal()
    }

    private func startRecordingInternal() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try audioSession.setActive(true)

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            recorder.record(forDuration: Self.maxDuration)
            self.recorder = recorder
            recordedData = nil
            state = .recording(started: .now)

            stopTask?.cancel()
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.maxDuration))
                guard !Task.isCancelled else { return }
                self?.endPressHold()
            }
        } catch {
            state = .idle
            isHeld = false
        }
    }

    private func finishRecording() {
        guard case .recording(let started) = state else { return }
        recorder?.stop()
        recorder = nil
        let duration = min(Date.now.timeIntervalSince(started), Self.maxDuration)
        if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
            recordedData = data
            state = .recorded(duration: duration)
        } else {
            state = .idle
        }
    }
}

/// 수신된 음성 메시지 재생기.
@MainActor
final class VoiceMessagePlayer {
    private var player: AVAudioPlayer?

    func play(_ data: Data) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(data: data)
            player?.play()
        } catch {
            // 재생 실패는 조용히 무시한다.
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

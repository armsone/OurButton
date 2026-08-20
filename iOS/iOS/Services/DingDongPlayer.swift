import AVFoundation

/// "띵동" 두 음(E5 → C5)을 세 번 실시간 합성해 재생한다. 별도 음원 파일이 필요 없다.
@MainActor
final class DingDongPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var isSetUp = false
    private var autoStopTask: Task<Void, Never>?

    func play() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)

            if !isSetUp {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                isSetUp = true
            }
            if !engine.isRunning {
                try engine.start()
            }
            guard let buffer = makeDingDongBuffer() else { return }
            player.stop()
            player.scheduleBuffer(buffer, at: nil)
            player.play()
        } catch {
            // 오디오는 부가 기능이므로 실패해도 앱 흐름을 막지 않는다.
        }
    }

    /// 5초 동안 사이렌 음을 재생한 뒤 자동으로 멈춘다. 별도 음원 파일이 필요 없다.
    func playSiren() {
        autoStopTask?.cancel()
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)

            if !isSetUp {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                isSetUp = true
            }
            if !engine.isRunning {
                try engine.start()
            }
            guard let buffer = makeSirenBuffer() else { return }
            player.stop()
            player.scheduleBuffer(buffer, at: nil)
            player.play()
        } catch {
            // 오디오는 부가 기능이므로 실패해도 앱 흐름을 막지 않는다.
        }
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        autoStopTask?.cancel()
        autoStopTask = nil
        player.stop()
        engine.pause()
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func makeDingDongBuffer() -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        // (주파수, 길이) — 초인종처럼 높은 음 다음에 낮은 음.
        let tones: [(frequency: Double, duration: Double)] = [
            (659.25, 0.45),  // E5 "띵"
            (523.25, 0.70),  // C5 "동"
        ]
        let toneGapFrames = Int(0.06 * sampleRate)
        let repetitionGapFrames = Int(0.28 * sampleRate)
        let repetitionCount = 3
        let toneFrameCounts = tones.map { Int($0.duration * sampleRate) }
        let singleDingDongFrames = toneFrameCounts.reduce(0, +) + toneGapFrames
        let totalFrames = (singleDingDongFrames * repetitionCount)
            + (repetitionGapFrames * (repetitionCount - 1))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        samples.update(repeating: 0, count: totalFrames)

        var offset = 0
        for repetition in 0..<repetitionCount {
            for (index, tone) in tones.enumerated() {
                let toneFrames = toneFrameCounts[index]
                for frame in 0..<toneFrames {
                    let time = Double(frame) / sampleRate
                    // 타격음 느낌의 지수 감쇠 + 옥타브 배음으로 종소리에 가깝게.
                    let envelope = exp(-4.0 * time / tone.duration)
                    let fundamental = sin(2 * .pi * tone.frequency * time)
                    let overtone = 0.3 * sin(2 * .pi * tone.frequency * 2 * time)
                    samples[offset + frame] = Float(0.55 * envelope * (fundamental + overtone))
                }
                offset += toneFrames
                if index == 0 {
                    offset += toneGapFrames
                }
            }
            if repetition < repetitionCount - 1 {
                offset += repetitionGapFrames
            }
        }
        return buffer
    }

    private func makeSirenBuffer() -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        let duration = 5.0
        let totalFrames = Int(duration * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)

        let lowFrequency = 600.0
        let highFrequency = 1200.0
        let sweepPeriod = 1.0
        var phase = 0.0
        for frame in 0..<totalFrames {
            let time = Double(frame) / sampleRate
            let sweep = 0.5 * (1 - cos(2 * .pi * time / sweepPeriod))
            let frequency = lowFrequency + (highFrequency - lowFrequency) * sweep
            phase += 2 * .pi * frequency / sampleRate
            samples[frame] = Float(0.5 * sin(phase))
        }
        return buffer
    }
}

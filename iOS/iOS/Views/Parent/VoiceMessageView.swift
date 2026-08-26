import SwiftUI
import UIKit

/// "음성": 버튼을 누르고 있는 동안만 녹음하고(최대 15초), 확인 후 전송한다.
/// 실시간 통화(VoIP)가 아니라 녹음 후 전송 방식임을 UI에 그대로 드러낸다.
struct VoiceMessageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var recorder = VoiceRecorder()
    @GestureState private var isPressing = false
    @State private var sentPulse = false
    @State private var pendingVoiceData: Data?

    var body: some View {
        NavigationStack {
            ZStack {
                CalmBackground()
                VStack(spacing: 28) {
                    Text("버튼을 누르고 있는 동안 녹음되고,\n손을 떼면 보낼지 확인해요.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 24)

                    recordingControl

                    statusText

                    if sentPulse {
                        Label("전송을 시작했어요", systemImage: "paperplane.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                }
                .padding(24)
                .frame(maxWidth: 560)
            }
            .bkNavigationTitle("음성", symbolName: "mic.fill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") {
                        recorder.reset()
                        dismiss()
                    }
                }
            }
        }
        .confirmationDialog(
            "음성을 보낼까요?",
            isPresented: Binding(
                get: { pendingVoiceData != nil },
                set: { if !$0 { pendingVoiceData = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("보내기") { sendPendingVoice() }
            Button("취소", role: .cancel) { pendingVoiceData = nil }
        } message: {
            Text(model.selectedRecipientNames.map { "\($0)에게 녹음한 음성을 보내요." }
                 ?? "모두에게 녹음한 음성을 보내요.")
        }
        .onChange(of: recorder.state) { _, newState in
            guard case .recorded = newState, let data = recorder.recordedData else { return }
            pendingVoiceData = data
            recorder.reset()
        }
        .task {
            await recorder.preparePermission()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await recorder.preparePermission() }
        }
    }

    private var recordingControl: some View {
        recordCircle
            .accessibilityLabel("음성 버튼")
            .accessibilityHint("누르고 있는 동안 최대 15초 녹음하고, 손을 떼면 보낼지 확인해요")
            .accessibilityAddTraits(.isButton)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressing) { _, pressing, _ in
                        pressing = true
                    }
            )
            .onChange(of: isPressing) { _, pressing in
                if pressing {
                    guard !model.isCallCooldownActive else { return }
                    sentPulse = false
                    recorder.beginPressHold()
                } else {
                    recorder.endPressHold()
                }
            }
    }

    @ViewBuilder
    private var recordCircle: some View {
        circle(symbol: recordSymbol, color: recordColor, pulsing: isRecordPulsing)
    }

    private var recordSymbol: String {
        if case .recording = recorder.state { return "waveform" }
        if case .denied = recorder.state { return "mic.slash.fill" }
        return "mic.fill"
    }

    private var recordColor: Color {
        if model.isCallCooldownActive { return .gray }
        if case .recording = recorder.state { return BKStyle.signatureRed }
        if case .denied = recorder.state { return .gray }
        return BKStyle.voice
    }

    private var isRecordPulsing: Bool {
        if case .recording = recorder.state { return true }
        if case .requestingPermission = recorder.state { return true }
        return false
    }

    private func circle(symbol: String, color: Color, pulsing: Bool) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.15))
                .frame(width: 160, height: 160)
            Circle()
                .fill(color)
                .frame(width: 110, height: 110)
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.white)
        }
        .symbolEffect(.pulse, isActive: pulsing)
        .scaleEffect(isPressing ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.15), value: isPressing)
    }

    @ViewBuilder
    private var statusText: some View {
        if model.isCallCooldownActive {
            Text("\(model.callCooldownRemainingSeconds)초 후 다시 보낼 수 있어요.")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            switch recorder.state {
        case .idle, .recorded:
            Text("버튼을 누르고 있으면 녹음이 시작돼요. (최대 15초)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .denied:
            VStack(spacing: 6) {
                Text("마이크 접근이 꺼져 있어요.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button("마이크 설정 열기") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .buttonStyle(.borderedProminent)
            }
        case .requestingPermission:
            Text("마이크 권한을 확인하는 중…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .recording:
            Text("녹음 중… 손을 떼면 보낼지 확인해요.")
                .font(.footnote)
                .foregroundStyle(.red)
            }
        }
    }

    private func sendPendingVoice() {
        guard let data = pendingVoiceData else { return }
        pendingVoiceData = nil
        sentPulse = model.sendVoiceMessage(data, to: model.selectedRecipients)
        Task {
            try? await Task.sleep(for: .seconds(2))
            sentPulse = false
        }
    }
}

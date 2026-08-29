import SwiftUI
import UIKit

struct ParentHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var dingDongSent = false
    @State private var quietAlertSent = false
    @State private var isHoldingQuietAlert = false
    @State private var recorder = VoiceRecorder()
    @State private var isHoldingVoice = false
    @State private var suppressVoiceTap = false
    @State private var voiceSent = false
    @State private var pendingVoiceData: Data?

    var body: some View {
        ZStack {
            CalmBackground()
            AdaptiveContainer {
                VStack(spacing: 18) {
                    FamilyPresenceList(
                        members: model.membersInCurrentSpace,
                        durableMemberCount: model.durableMemberCount,
                        selectedIDs: model.selectedTargetIDs,
                        status: model.transportStatus,
                        notificationMuteSyncState: model.notificationMuteSyncState,
                        onSelect: model.toggleRecipient
                    )
                    actionCards
                    if let activity = model.lastCallActivity {
                        CallActivityBanner(activity: activity, dismiss: model.clearCallActivity)
                    }
                    CallHistoryList(entries: model.callHistory, onReplayVoice: model.replayVoice)
                    if model.isDemoMode {
                        Text("데모 모드: 보낸 호출이 이 기기로 다시 전달돼요.")
                            .font(.caption)
                            .foregroundStyle(.purple)
                    }
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HomeNavigationTitle(
                    title: model.space?.name ?? "OurButton",
                    status: homeStatusText
                )
            }
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: SetupRoute.spaceSelection) {
                    Image(systemName: "rectangle.stack.fill")
                }
                .accessibilityLabel("공간 선택")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SetupRoute.settings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("설정")
            }
        }
        .sensoryFeedback(.success, trigger: dingDongSent)
        .sensoryFeedback(.success, trigger: quietAlertSent)
        .sensoryFeedback(.success, trigger: voiceSent)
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
        .onChange(of: recorder.state) { _, state in
            guard case .recorded = state, let data = recorder.recordedData else { return }
            pendingVoiceData = data
            recorder.reset()
        }
        .refreshable { await model.refreshHomeState() }
        .onAppear { model.homeDidAppear() }
        .onDisappear { model.homeDidDisappear() }
    }

    private var actionCards: some View {
        HStack(spacing: 8) {
            HomeActionButton(
                title: "톡톡",
                symbolName: "hand.tap.fill",
                color: BKStyle.quiet
            ) {
                guard !model.shouldSuppressQuietAlertTap() else { return }
                if model.sendQuietAlert(to: model.selectedRecipients) {
                    quietAlertSent.toggle()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isHoldingQuietAlert else { return }
                        isHoldingQuietAlert = true
                        model.beginQuietAlertHold()
                    }
                    .onEnded { _ in
                        isHoldingQuietAlert = false
                        model.endQuietAlertHold()
                    }
            )
            .accessibilityHint("탭하면 소리 없이 알리고, 5초간 누르면 상대 기기에 사이렌을 보내요")

            HomeActionButton(
                title: "띵동",
                symbolName: "bell.badge.fill",
                color: BKStyle.dingDong
            ) {
                if model.sendDingDong(to: model.selectedRecipients) {
                    dingDongSent.toggle()
                }
            }
            .accessibilityHint("띵동 소리와 함께 알림 화면을 상대 기기에 보여요")

            HomeActionButton(
                title: voiceButtonTitle,
                symbolName: voiceButtonSymbol,
                color: voiceButtonColor
            ) {
                if suppressVoiceTap {
                    suppressVoiceTap = false
                } else {
                    recordAccessibleVoice()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isHoldingVoice else { return }
                        isHoldingVoice = true
                        suppressVoiceTap = true
                        voiceSent = false
                        if case .denied = recorder.state {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            return
                        }
                        recorder.beginPressHold()
                    }
                    .onEnded { _ in
                        isHoldingVoice = false
                        recorder.endPressHold()
                    }
            )
            .accessibilityHint("누르고 있는 동안 최대 15초 녹음하고, 손을 떼면 보낼지 확인해요")
        }
    }

    private var voiceButtonTitle: String {
        if voiceSent { return "전송 시작" }
        switch recorder.state {
        case .requestingPermission: return "권한 확인 중…"
        case .recording: return "녹음 중…"
        case .denied: return "마이크 설정 필요"
        case .idle, .recorded: return "음성"
        }
    }

    private var homeStatusText: String? {
        if case .recording = recorder.state { return "녹음 중…" }
        if model.quietAlertHoldRemainingSeconds > 0 {
            return "사이렌까지 \(model.quietAlertHoldRemainingSeconds)초"
        }
        return nil
    }

    private var voiceButtonSymbol: String {
        switch recorder.state {
        case .recording: return "waveform.circle.fill"
        case .denied: return "mic.slash.circle.fill"
        default: return voiceSent ? "checkmark.circle.fill" : "mic.circle.fill"
        }
    }

    private var voiceButtonColor: Color {
        if voiceSent { return BKStyle.quiet }
        switch recorder.state {
        case .recording: return BKStyle.signatureRed
        case .denied: return .gray
        default: return BKStyle.voice
        }
    }

    private func recordAccessibleVoice() {
        if case .denied = recorder.state {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            return
        }
        voiceSent = false
        recorder.beginPressHold()
        Task {
            try? await Task.sleep(for: .seconds(1))
            recorder.endPressHold()
        }
    }

    private func sendPendingVoice() {
        guard let data = pendingVoiceData else { return }
        pendingVoiceData = nil
        guard model.sendVoiceMessage(data, to: model.selectedRecipients) else { return }
        voiceSent = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            voiceSent = false
        }
    }

}

struct HomeActionButton: View {
    let title: String
    let symbolName: String
    let color: Color
    var cooldownSeconds = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    Image(systemName: symbolName)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(color, in: Circle())
                        .shadow(color: color.opacity(0.28), radius: 5, y: 3)
                    Text(title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(BKStyle.charcoal)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if cooldownSeconds > 0 {
                    Text("\(cooldownSeconds)초")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.thinMaterial, in: Capsule())
                        .padding(6)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .bkActionButton(color: color)
        }
        .buttonStyle(BKPressableButtonStyle())
        .disabled(cooldownSeconds > 0)
        .opacity(cooldownSeconds > 0 ? 0.58 : 1)
        .accessibilityValue(cooldownSeconds > 0 ? "\(cooldownSeconds)초 후 사용 가능" : "사용 가능")
    }
}

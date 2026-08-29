import SwiftUI

struct ChildHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var dingDongSent = false
    @State private var quietAlertSent = false
    @State private var isHoldingQuietAlert = false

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
                        Text("데모 모드: 보낸 호출이 이 기기로 돌아와요.")
                            .font(.caption)
                            .foregroundStyle(.purple)
                    }

                    Button {
                        model.dingDongPlayer.play()
                    } label: {
                        Label("띵동 소리 미리 듣기", systemImage: "speaker.wave.2.fill")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: SetupRoute.spaceSelection) {
                    Image(systemName: "rectangle.stack.fill")
                }
                .accessibilityLabel("공간 선택")
            }
            ToolbarItem(placement: .principal) {
                HomeNavigationTitle(
                    title: model.space?.name ?? "OurButton",
                    status: model.quietAlertHoldRemainingSeconds > 0
                        ? "사이렌까지 \(model.quietAlertHoldRemainingSeconds)초"
                        : nil
                )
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
        .refreshable { await model.refreshHomeState() }
        .onAppear { model.homeDidAppear() }
        .onDisappear { model.homeDidDisappear() }
    }

    private var actionCards: some View {
        HStack(spacing: 8) {
            HomeActionButton(
                title: "톡톡",
                symbolName: "hand.tap.fill",
                color: BKStyle.quiet,
                cooldownSeconds: model.callCooldownRemainingSeconds
            ) {
                guard !model.shouldSuppressQuietAlertTap() else { return }
                if model.sendQuietAlert(to: model.selectedRecipients) {
                    quietAlertSent.toggle()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isHoldingQuietAlert, !model.isCallCooldownActive else { return }
                        isHoldingQuietAlert = true
                        model.beginQuietAlertHold()
                    }
                    .onEnded { _ in
                        isHoldingQuietAlert = false
                        model.endQuietAlertHold()
                    }
            )
            .accessibilityHint("탭하면 소리 없이 알리고, 5초간 누르면 부모와 가족 기기에 사이렌을 보내요")

            HomeActionButton(
                title: "띵동",
                symbolName: "bell.badge.fill",
                color: BKStyle.dingDong,
                cooldownSeconds: model.callCooldownRemainingSeconds
            ) {
                if model.sendDingDong(to: model.selectedRecipients) {
                    dingDongSent.toggle()
                }
            }
            .accessibilityHint("띵동 소리와 함께 부모와 가족에게 호출을 보내요")

            HomeActionButton(
                title: "음성",
                symbolName: "mic.circle.fill",
                color: BKStyle.voice,
                cooldownSeconds: model.callCooldownRemainingSeconds
            ) {
                guard !model.isCallCooldownActive else { return }
                model.isWidgetVoiceComposerPresented = true
            }
            .accessibilityHint("녹음한 음성을 보낼지 확인한 뒤 가족에게 보내요")
        }
    }
}

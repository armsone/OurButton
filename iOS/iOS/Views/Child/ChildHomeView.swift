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
                    actionCards
                    FamilyPresenceList(
                        members: model.membersInCurrentSpace,
                        selectedID: model.selectedTargetID,
                        onSelect: model.toggleRecipient
                    )

                    if let activity = model.lastCallActivity {
                        CallActivityBanner(activity: activity, dismiss: model.clearCallActivity)
                    }

                    TransportStatusBadge(status: model.transportStatus)

                    VStack(spacing: 16) {
                        Image(systemName: "bell.and.waves.left.and.right")
                            .font(.system(size: 64))
                            .foregroundStyle(Color.accentColor)
                            .symbolEffect(.bounce, options: .repeat(1), value: model.transportStatus.isConnected)
                        Text("기다리는 중이에요")
                            .font(.title2.bold())
                        Text("가족이 부르면 화면에 표시돼요. “띵동 알림”은 소리와 함께,\n“조용히 알림”은 소리 없이 와요. 가까이 있으면 화면을 닫아도 블루투스로 받을 수 있어요.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                    .background(.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.05), radius: 10, y: 4)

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
        .navigationTitle(model.space?.name ?? "버튼")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .sensoryFeedback(.success, trigger: dingDongSent)
        .sensoryFeedback(.success, trigger: quietAlertSent)
    }

    private var actionCards: some View {
        HStack(spacing: 8) {
            HomeActionButton(
                title: "조용히 알림",
                symbolName: "bell.slash.circle.fill",
                color: .secondary
            ) {
                guard !model.shouldSuppressQuietAlertTap() else { return }
                model.sendQuietAlert(to: model.selectedRecipient)
                quietAlertSent.toggle()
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
            .accessibilityHint("소리 없이 부모와 가족에게 호출을 보내요")

            HomeActionButton(
                title: "띵동 알림",
                symbolName: "bell.badge.fill",
                color: .accentColor
            ) {
                model.sendDingDong(to: model.selectedRecipient)
                dingDongSent.toggle()
            }
            .accessibilityHint("띵동 소리와 함께 부모와 가족에게 호출을 보내요")
        }
    }
}

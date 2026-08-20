import SwiftUI

struct ParentHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showVoiceSheet = false
    @State private var showInviteSheet = false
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
                    header
                    if let activity = model.lastCallActivity {
                        CallActivityBanner(activity: activity, dismiss: model.clearCallActivity)
                    }
                }
            }
        }
        .navigationTitle(model.space?.name ?? "버튼")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showInviteSheet = true
                } label: {
                    Image(systemName: "qrcode")
                }
                .accessibilityLabel("가족 초대 QR 보기")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showVoiceSheet) {
            VoiceMessageView()
        }
        .sheet(isPresented: $showInviteSheet) {
            InviteQRView()
        }
        .sensoryFeedback(.success, trigger: dingDongSent)
        .sensoryFeedback(.success, trigger: quietAlertSent)
    }

    private var header: some View {
        VStack(spacing: 10) {
            TransportStatusBadge(status: model.transportStatus)
            if model.isDemoMode {
                Text("데모 모드: 보낸 호출이 이 기기로 다시 전달돼요.")
                    .font(.caption)
                    .foregroundStyle(.purple)
            }
        }
        .padding(.top, 8)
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
            .accessibilityHint("소리 없이 알림 화면만 상대 기기에 보여요")

            HomeActionButton(
                title: "띵동 알림",
                symbolName: "bell.badge.fill",
                color: .accentColor
            ) {
                model.sendDingDong(to: model.selectedRecipient)
                dingDongSent.toggle()
            }
            .accessibilityHint("띵동 소리와 함께 알림 화면을 상대 기기에 보여요")

            HomeActionButton(
                title: "목소리 전달",
                symbolName: "mic.circle.fill",
                color: .orange
            ) {
                showVoiceSheet = true
            }
            .accessibilityHint("누르고 있는 동안 최대 15초 녹음해 손을 떼면 전송돼요")
        }
    }

}

struct HomeActionButton: View {
    let title: String
    let symbolName: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbolName)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .padding(.horizontal, 4)
            .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(color.opacity(0.25), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

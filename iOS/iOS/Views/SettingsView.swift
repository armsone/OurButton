import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showLeaveConfirmation = false
    @State private var notificationAuthorization: UNAuthorizationStatus = .notDetermined

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if let space = model.space {
                    LabeledContent("이름", value: space.name)
                    LabeledContent("역할", value: model.role?.title ?? "-")
                    LabeledContent("내 이름", value: model.displayName.isEmpty ? "-" : model.displayName)
                }
                ForEach(model.roomMemberships) { membership in
                    Button {
                        model.switchRoom(to: membership.id)
                    } label: {
                        HStack {
                            Text(membership.space.name)
                            Spacer()
                            if membership.id == model.space?.id {
                                Label("사용 중", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                            } else {
                                Text("전환")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(membership.id == model.space?.id)
                }
                NavigationLink(value: SetupRoute.createSpace) {
                    Label("새 가족 공간 만들기", systemImage: "plus.circle")
                }
                NavigationLink(value: SetupRoute.joinSpace) {
                    Label("다른 공간 초대로 참여", systemImage: "qrcode.viewfinder")
                }
                Button("역할 다시 고르기") {
                    model.leaveRoleOnly()
                }
                Button("공간 나가기", role: .destructive) {
                    showLeaveConfirmation = true
                }
            } header: {
                Label("가족 공간", systemImage: "person.3.fill")
            }

            Section {
                Toggle("데모 모드", isOn: $model.isDemoMode)
                LabeledContent("근거리 연결") {
                    Text(model.transportStatus.description)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("잠금화면 알림") {
                    Text(notificationAuthorizationText)
                        .foregroundStyle(notificationAuthorization == .denied ? Color.red : Color.secondary)
                }
                if notificationAuthorization == .notDetermined {
                    Button("잠금화면 알림 허용") {
                        Task {
                            _ = try? await UNUserNotificationCenter.current()
                                .requestAuthorization(options: [.alert, .sound])
                            await refreshNotificationAuthorization()
                        }
                    }
                } else if notificationAuthorization == .denied {
                    Button("iPhone 알림 설정 열기") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            } header: {
                Label("근거리 연결 (Wi-Fi + Bluetooth)", systemImage: "antenna.radiowaves.left.and.right")
            } footer: {
                Text("같은 공간에서는 Wi-Fi와 백그라운드 Bluetooth를 함께 사용해요. 앱을 강제로 종료하면 iOS가 Bluetooth 수신을 다시 시작하지 않으므로 앱을 한 번 열어 주세요. 데모 모드에서는 상대 기기 없이 호출이 이 기기로 되돌아와요.")
            }

            Section {
                LabeledContent("알림/APNs") {
                    Text(model.push.status.description)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                if case .notRequested = model.push.status {
                    Button("원격 알림 켜기") {
                        Task { await model.push.requestRegistration() }
                    }
                }
                LabeledContent("서버") {
                    Text(model.backendConfiguration.isConfigured
                         ? model.backendConfiguration.baseURL?.absoluteString ?? ""
                         : "구성되지 않음 (오프라인)")
                        .foregroundStyle(model.backendConfiguration.isConfigured ? Color.secondary : Color.orange)
                }
            } header: {
                Label("원격 호출", systemImage: "network")
            } footer: {
                Text("NAS 버튼 서버와 APNs가 연결되면 앱이 화면에 없거나 멀리 있어도 호출 알림을 받아요. 음성은 iOS가 앱을 실행할 수 있는 상태에서 바로 재생돼요.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(CalmBackground())
        .bkNavigationTitle("설정", symbolName: "gearshape.fill")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshNotificationAuthorization()
        }
        .confirmationDialog("공간을 나가면 이 기기의 설정이 초기화돼요.",
                            isPresented: $showLeaveConfirmation, titleVisibility: .visible) {
            Button("공간 나가기", role: .destructive) {
                model.leaveSpace()
            }
            Button("취소", role: .cancel) {}
        }
    }

    private var notificationAuthorizationText: String {
        switch notificationAuthorization {
        case .authorized, .provisional, .ephemeral: return "허용됨"
        case .denied: return "차단됨"
        case .notDetermined: return "허용 필요"
        @unknown default: return "확인 필요"
        }
    }

    private func refreshNotificationAuthorization() async {
        notificationAuthorization = await UNUserNotificationCenter.current()
            .notificationSettings().authorizationStatus
    }
}

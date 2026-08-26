import SwiftUI

/// 홈에서 바로 여는 공간 허브. 공간 전환은 설정과 분리해 첫 참여 흐름과 한곳에 둡니다.
struct SpaceSelectionView: View {
    private enum UpdateState: Equatable {
        case idle
        case checking
        case latest
        case available(version: String, destination: URL)
        case failed(message: String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var isInvitePresented = false
    @State private var updateState: UpdateState = .idle

    var body: some View {
        Form {
            Section {
                ForEach(model.roomMemberships) { membership in
                    Button {
                        model.switchRoom(to: membership.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: membership.id == model.space?.id
                                  ? "checkmark.circle.fill"
                                  : "circle")
                                .foregroundStyle(membership.id == model.space?.id
                                                 ? BKStyle.accent
                                                 : Color.secondary)
                            Text(membership.space.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(BKStyle.charcoal)
                            Spacer()
                            if membership.id == model.space?.id {
                                Text(currentSpaceStatus)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("선택")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(BKStyle.accent)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(membership.id == model.space?.id)
                    .accessibilityLabel("\(membership.space.name), \(membership.id == model.space?.id ? "현재 공간" : "공간 선택")")
                    .accessibilityHint(membership.id == model.space?.id ? "현재 사용 중인 공간이에요" : "두 번 탭하면 이 공간으로 이동해요")
                }
            } header: {
                Text("저장된 공간")
            } footer: {
                Text("공간을 누르면 바로 이동해요.")
            }

            Section {
                NavigationLink(value: SetupRoute.createSpace) {
                    Label("새 공간 만들기", systemImage: "plus.circle.fill")
                }
                NavigationLink(value: SetupRoute.joinSpace) {
                    Label("다른 공간 참여하기", systemImage: "qrcode.viewfinder")
                }
                if model.role?.usesParentExperience == true {
                    Button {
                        isInvitePresented = true
                    } label: {
                        Label("현재 공간 초대 QR 보기", systemImage: "qrcode")
                    }
                }
            } header: {
                Text("공간 추가")
            }

            Section {
                updateButton
            } footer: {
                if case .failed(let message) = updateState {
                    Text(message)
                        .foregroundStyle(.orange)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(CalmBackground())
        .bkNavigationTitle("공간 선택", symbolName: "rectangle.stack.fill")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isInvitePresented) {
            InviteQRView()
        }
    }

    private var currentSpaceStatus: String {
        switch model.notificationMuteSyncState {
        case .synced: return "사용 중"
        case .syncing: return "사용 중 · 동기화 중"
        case .waitingForConnection: return "사용 중 · 동기화 필요"
        }
    }

    @ViewBuilder
    private var updateButton: some View {
        switch updateState {
        case .idle:
            fullWidthUpdateButton("최신 버전 확인", symbolName: "arrow.triangle.2.circlepath") {
                checkForUpdate()
            }
        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                Text("확인 중…")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityLabel("최신 버전 확인 중")
        case .latest:
            Label("최신 버전이에요", systemImage: "checkmark.circle.fill")
                .foregroundStyle(BKStyle.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("최신 버전이에요")
        case .available(let version, let destination):
            fullWidthUpdateButton("버전 \(version) 업데이트 열기", symbolName: "arrow.down.circle.fill") {
                openURL(destination)
            }
            .accessibilityHint("App Store 또는 TestFlight에서 업데이트할 수 있어요")
        case .failed:
            VStack(spacing: 8) {
                fullWidthUpdateButton("다시 확인", symbolName: "arrow.clockwise.circle.fill") {
                    checkForUpdate()
                }
                fullWidthUpdateButton("TestFlight 열기", symbolName: "paperplane.circle.fill") {
                    openTestFlight()
                }
            }
        }
    }

    private func fullWidthUpdateButton(
        _ title: String,
        symbolName: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbolName)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func checkForUpdate() {
        guard updateState != .checking else { return }
        updateState = .checking
        let bundleID = Bundle.main.bundleIdentifier ?? "com.armsone.button"
        let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        Task {
            do {
                switch try await AppUpdateChecker().check(bundleID: bundleID, currentVersion: currentVersion) {
                case .latest:
                    updateState = .latest
                case .available(let version, let destination):
                    updateState = .available(version: version, destination: destination)
                }
            } catch {
                updateState = .failed(message: (error as? LocalizedError)?.errorDescription
                    ?? "확인하지 못했어요. 연결을 확인하고 다시 시도해 주세요.")
            }
        }
    }

    private func openTestFlight() {
        guard let testFlightURL = URL(string: "itms-beta://"),
              let installURL = URL(string: "https://apps.apple.com/app/testflight/id899247664") else { return }
        openURL(testFlightURL) { accepted in
            if !accepted { openURL(installURL) }
        }
    }
}

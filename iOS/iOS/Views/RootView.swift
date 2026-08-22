import SwiftUI
import UIKit

enum SetupRoute: Hashable {
    case createSpace
    case joinSpace
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var setupPath = NavigationPath()

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $setupPath) {
            Group {
                switch model.phase {
                case .setup:
                    SetupWelcomeView()
                case .roleSelection:
                    RoleSelectionView()
                case .home:
                    if model.role == .parent {
                        ParentHomeView()
                    } else {
                        ChildHomeView()
                    }
                }
            }
            .navigationDestination(for: SetupRoute.self) { route in
                switch route {
                case .createSpace:
                    CreateSpaceView()
                case .joinSpace:
                    JoinSpaceView()
                }
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .setup {
                setupPath = NavigationPath()
            }
        }
        .sheet(item: incomingBinding) { event in
            IncomingCallView(event: event)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $model.isWidgetVoiceComposerPresented) {
            VoiceMessageView()
        }
        .alert("전송 안내", isPresented: errorBinding) {
            Button("확인", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BuildVersionFooter()
        }
        .onChange(of: scenePhase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .active
            switch phase {
            case .background:
                model.applicationDidEnterBackground()
            case .active:
                model.applicationDidBecomeActive()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .task(id: model.phase) {
            guard model.phase == .home else { return }
            await model.ensureNotificationAuthorization()
        }
        .onOpenURL { model.handleWidgetURL($0) }
    }

    private var incomingBinding: Binding<CallEvent?> {
        Binding(
            get: { model.incomingEvent },
            set: { if $0 == nil { model.dismissIncoming() } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }
}

private struct BuildVersionFooter: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }

    var body: some View {
        Text("버전 \(version) · 빌드 \(build)")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)
            .accessibilityLabel("버전 \(version), 빌드 \(build)")
    }
}

import SwiftUI

struct JoinSpaceView: View {
    @Environment(AppModel.self) private var model
    @State private var memberName = ""
    @State private var manualCode = ""
    @State private var parsedInvite: QRInvite?
    @State private var parseError: String?

    #if targetEnvironment(simulator)
    private let cameraAvailable = false
    #else
    private let cameraAvailable = true
    #endif

    var body: some View {
        ZStack {
            CalmBackground()
            AdaptiveContainer {
                VStack(spacing: 24) {
                    if let invite = parsedInvite {
                        confirmedSection(invite)
                    } else {
                        scanSection
                    }
                }
                .padding(.top, 12)
            }
        }
        .navigationTitle("초대로 참여")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var scanSection: some View {
        if cameraAvailable {
            QRScannerView { code in
                handleScanned(code)
            }
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text("가족 기기의 초대 QR 코드를 화면에 맞춰 주세요.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "camera.on.rectangle")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("시뮬레이터에서는 카메라를 쓸 수 없어요.\n아래에 초대 링크를 붙여 넣어 주세요.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }

        VStack(alignment: .leading, spacing: 8) {
            Text("초대 링크 직접 입력")
                .font(.subheadline.weight(.semibold))
            TextField("buttonapp://invite/v1?...", text: $manualCode)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("확인") {
                handleScanned(manualCode)
            }
            .buttonStyle(.bordered)
            .disabled(manualCode.trimmingCharacters(in: .whitespaces).isEmpty)
        }

        if let parseError {
            Label(parseError, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func confirmedSection(_ invite: QRInvite) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("“\(invite.spaceName)” 공간 초대를 확인했어요.")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

        VStack(alignment: .leading, spacing: 8) {
            Text("내 이름 (호출할 때 표시돼요)")
                .font(.subheadline.weight(.semibold))
            TextField("예: 첫째", text: $memberName)
                .textFieldStyle(.roundedBorder)
        }

        Button {
            model.join(invite: invite, memberName: memberName)
        } label: {
            Text("참여하기")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .disabled(memberName.trimmingCharacters(in: .whitespaces).isEmpty)

        Button("다른 초대 스캔하기") {
            parsedInvite = nil
            manualCode = ""
        }
        .font(.footnote)
    }

    private func handleScanned(_ code: String) {
        do {
            parsedInvite = try QRInvite.parse(code)
            parseError = nil
        } catch {
            parseError = (error as? QRInviteError)?.errorDescription ?? "초대 코드를 읽지 못했어요."
        }
    }
}

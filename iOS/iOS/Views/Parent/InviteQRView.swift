import SwiftUI

/// 가족을 초대하기 위한 QR 코드 표시 화면.
struct InviteQRView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                CalmBackground()
                VStack(spacing: 24) {
                    if let space = model.space {
                        let invite = QRInvite(space: space)
                        Text("가족 기기에서 이 QR을 스캔하면\n“\(space.name)” 공간에 참여해요.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 24)

                        if let image = QRCodeGenerator.image(from: invite.urlString) {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 280)
                                .padding(20)
                                .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                                .shadow(color: .black.opacity(0.08), radius: 12, y: 5)
                                .accessibilityLabel("가족 공간 초대 QR 코드")
                        }

                        // 시뮬레이터 등 카메라가 없는 기기를 위한 폴백.
                        VStack(spacing: 8) {
                            Text("카메라를 쓸 수 없는 기기는 링크로 참여할 수 있어요.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ShareLink(item: invite.urlString) {
                                Label("초대 링크 공유", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    Spacer()
                }
                .padding(24)
                .frame(maxWidth: 560)
            }
            .navigationTitle("가족 초대")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
    }
}

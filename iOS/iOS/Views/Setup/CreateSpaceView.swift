import SwiftUI

struct CreateSpaceView: View {
    @Environment(AppModel.self) private var model
    @State private var spaceName = "우리 가족"
    @State private var memberName = ""

    private var canCreate: Bool {
        !spaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            CalmBackground()
            AdaptiveContainer {
                VStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("가족 공간 이름", systemImage: "house.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BKStyle.charcoal)
                        TextField("예: 우리 가족", text: $spaceName)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(16)
                    .bkEnamelCard(cornerRadius: 16)
                    VStack(alignment: .leading, spacing: 8) {
                        Label("내 이름 (호출할 때 표시돼요)", systemImage: "person.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BKStyle.charcoal)
                        TextField("예: 엄마", text: $memberName)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(16)
                    .bkEnamelCard(cornerRadius: 16)
                    Button {
                        model.createSpace(named: spaceName, memberName: memberName)
                    } label: {
                        Text("공간 만들기")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)

                    if memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Label("내 이름을 입력하면 공간을 만들 수 있어요.", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Text("공간을 만든 뒤 홈 화면에서 초대 QR을 보여 줄 수 있어요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 20)
            }
        }
        .bkNavigationTitle("새 가족 공간", symbolName: "house.fill")
        .navigationBarTitleDisplayMode(.inline)
    }
}

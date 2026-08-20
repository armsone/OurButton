import SwiftUI

struct RoleSelectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack {
            CalmBackground()
            AdaptiveContainer {
                VStack(spacing: 28) {
                    VStack(spacing: 8) {
                        Text("이 기기의 역할을 골라 주세요")
                            .font(.title2.bold())
                        Text("나중에 설정에서 바꿀 수 있어요.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 40)

                    roleCards
                }
            }
        }
        .navigationTitle("역할 선택")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var roleCards: some View {
        let layout = sizeClass == .regular
            ? AnyLayout(HStackLayout(spacing: 16))
            : AnyLayout(VStackLayout(spacing: 16))
        layout {
            ForEach(FamilyRole.allCases) { role in
                BigActionButton(
                    title: role.title,
                    subtitle: role.subtitle,
                    symbolName: role.symbolName,
                    color: role == .parent ? .accentColor : .orange
                ) {
                    model.select(role: role)
                }
            }
        }
    }
}

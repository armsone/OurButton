import SwiftUI

struct SetupWelcomeView: View {
    var body: some View {
        ZStack {
            CalmBackground()
            AdaptiveContainer {
                VStack(spacing: 28) {
                    VStack(spacing: 12) {
                        Image(systemName: "bell.and.waves.left.and.right.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(BKStyle.dingDong)
                        Text("OurButton")
                            .font(.largeTitle.bold())
                        Text("멀리 있는 가족을 부드럽게 부르는\n우리 집 초인종이에요.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 40)

                    VStack(spacing: 14) {
                        NavigationLink(value: SetupRoute.createSpace) {
                            setupRow(title: "새 가족 공간 만들기",
                                     subtitle: "첫 기기에서 공간을 만들고 QR로 초대해요",
                                     symbol: "plus.circle.fill")
                        }
                        NavigationLink(value: SetupRoute.joinSpace) {
                            setupRow(title: "초대 QR로 참여하기",
                                     subtitle: "가족 기기에 표시된 QR 코드를 스캔해요",
                                     symbol: "qrcode.viewfinder")
                        }
                    }
                }
            }
        }
        .bkNavigationTitle("시작하기", symbolName: "sparkles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SetupRoute.settings) {
                    Label("설정", systemImage: "gearshape.fill")
                }
            }
        }
    }

    private func setupRow(title: String, subtitle: String, symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(BKStyle.accent)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .bkEnamelCard(cornerRadius: 20)
    }
}

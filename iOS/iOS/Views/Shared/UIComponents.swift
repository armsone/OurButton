import SwiftUI

/// 은은한 그러데이션 배경. 모든 화면에 공통으로 깔린다.
struct CalmBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(.systemGroupedBackground), Color.accentColor.opacity(0.08)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

/// iPhone·iPad 공용: 내용을 읽기 좋은 폭으로 가운데 정렬한다.
struct AdaptiveContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: 560)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
    }
}

/// 전송 상태 배지.
struct TransportStatusBadge: View {
    let status: TransportStatus

    var body: some View {
        Label(status.description, systemImage: symbol)
            .font(.footnote.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var symbol: String {
        switch status {
        case .idle: return "moon.zzz"
        case .searching: return "antenna.radiowaves.left.and.right"
        case .connected: return "checkmark.circle.fill"
        case .demo: return "sparkles"
        }
    }

    private var color: Color {
        switch status {
        case .idle: return .secondary
        case .searching: return .orange
        case .connected: return .green
        case .demo: return .purple
        }
    }
}

/// 홈 화면의 간결한 카드형 액션 버튼.
struct BigActionButton: View {
    let title: String
    let subtitle: String
    let symbolName: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbolName)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(color)
                VStack(spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 116)
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(color.opacity(0.25), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }
}

/// 같은 가족 공간에서 최근 연결된 기기를 보여 주는 간결한 목록.
struct FamilyPresenceList: View {
    let members: [NearbyFamilyMember]
    let selectedID: UUID?
    let onSelect: (NearbyFamilyMember) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("우리 공간", systemImage: "person.3.fill")
                    .font(.headline)
                Spacer()
                Text("\(members.count)명")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ForEach(members) { member in
                Button {
                    onSelect(member)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: member.role?.symbolName ?? "iphone")
                            .foregroundStyle(member.isCurrentDevice ? Color.accentColor : Color.green)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(member.name)
                                .font(.subheadline.weight(.medium))
                            Text(member.isCurrentDevice
                                 ? "이 기기 · \(member.role?.title ?? "역할 미정")"
                                 : "징검다리 연결 · \(member.role?.title ?? "가족")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selectedID == member.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Circle()
                                .fill(member.isCurrentDevice ? Color.accentColor : Color.green)
                                .frame(width: 8, height: 8)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(member.isCurrentDevice)
                .accessibilityHint(member.isCurrentDevice ? "현재 기기" : "이 사람에게만 보내려면 선택하세요")
            }

            Text(selectedID == nil ? "선택하지 않으면 모두에게 보내요." : "선택한 한 사람에게만 보내요.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }
}

struct CallActivityBanner: View {
    let activity: AppModel.CallActivity
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: activity.kind == .acknowledged ? "hand.thumbsup.fill" : "paperplane.fill")
                .foregroundStyle(activity.kind == .acknowledged ? Color.green : Color.accentColor)
            Text(activity.message)
                .font(.subheadline)
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

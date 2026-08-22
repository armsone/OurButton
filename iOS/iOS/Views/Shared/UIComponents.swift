import SwiftUI

struct HomeNavigationTitle: View {
    let title: String
    let status: String?

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
            Text(status ?? " ")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.red)
                .frame(height: 14)
                .accessibilityHidden(status == nil)
        }
        .accessibilityElement(children: .combine)
    }
}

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
    let selectedIDs: Set<UUID>
    let status: TransportStatus
    let onSelect: (NearbyFamilyMember) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("우리 공간", systemImage: "person.3.fill")
                    .font(.headline)
                Spacer()
                CompactTransportStatus(status: status)
                Text("\(members.count)명")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(members) { member in
                    Button {
                        onSelect(member)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: member.role?.symbolName ?? "iphone")
                                .foregroundStyle(member.isCurrentDevice ? Color.accentColor : Color.green)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(member.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(member.isCurrentDevice
                                     ? "이 기기 · \(member.role?.title ?? "역할 미정")"
                                     : "전송 가능 · \(member.role?.title ?? "가족")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            Spacer(minLength: 2)
                            if selectedIDs.contains(member.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                Circle()
                                    .fill(member.isCurrentDevice ? Color.accentColor : Color.green)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(member.isCurrentDevice)
                    .accessibilityHint(member.isCurrentDevice ? "현재 기기" : "함께 받을 사람으로 선택하거나 해제하세요")
                }
            }

            Text(selectedIDs.isEmpty ? "선택하지 않으면 모두에게 보내요." : "선택한 사람들에게만 보내요.")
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

private struct CompactTransportStatus: View {
    let status: TransportStatus

    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(shortDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.description)
    }

    private var shortDescription: String {
        switch status {
        case .idle: return "대기"
        case .searching: return "연결 중"
        case .connected(let count): return "\(count)대 연결"
        case .demo: return "데모"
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

struct CallHistoryList: View {
    let entries: [CallHistoryEntry]
    let onReplayVoice: (CallHistoryEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("최근 기록", systemImage: "clock.arrow.circlepath")
                .font(.headline)

            if entries.isEmpty {
                Text("아직 호출 기록이 없어요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(entries.prefix(20)) { entry in
                    historyRow(entry)
                    if entry.id != entries.prefix(20).last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private func historyRow(_ entry: CallHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(for: entry))
                .foregroundStyle(color(for: entry))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(message(for: entry))
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !entry.acknowledgedBy.isEmpty {
                    Label("확인: \(entry.acknowledgedBy.joined(separator: ", "))", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }

            Spacer(minLength: 4)

            if entry.hasReplayableVoice {
                Button {
                    onReplayVoice(entry)
                } label: {
                    Label("다시 듣기", systemImage: "play.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .accessibilityLabel("\(entry.counterpartName) 음성 다시 듣기")
            }

            if entry.pendingRecipientCount > 0 {
                Text("\(entry.pendingRecipientCount)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(Color.white)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Color.accentColor, in: Capsule())
                    .accessibilityLabel("확인하지 않은 사람 \(entry.pendingRecipientCount)명")
            }
        }
    }

    private func message(for entry: CallHistoryEntry) -> String {
        switch entry.direction {
        case .sent:
            let destination = entry.counterpartName == "모두"
                ? "모두에게"
                : "\(entry.counterpartName)에게"
            let particle = entry.kind == .voiceMessage ? "를" : "을"
            return "\(destination) \(entry.kind.title)\(particle) 보냈어요."
        case .received:
            return "\(entry.counterpartName)의 \(entry.kind.arrivalTitle) 왔어요."
        }
    }

    private func symbol(for entry: CallHistoryEntry) -> String {
        if entry.kind == .siren { return "exclamationmark.triangle.fill" }
        if entry.kind == .voiceMessage { return "waveform.circle.fill" }
        return entry.direction == .sent ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
    }

    private func color(for entry: CallHistoryEntry) -> Color {
        if entry.kind == .siren { return .red }
        if entry.kind == .voiceMessage { return .orange }
        if entry.kind == .dingDong { return Color.accentColor }
        return .secondary
    }
}

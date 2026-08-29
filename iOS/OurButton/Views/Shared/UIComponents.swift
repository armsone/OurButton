import SwiftUI

enum BKStyle {
    static let canvasTop = Color(red: 0.99, green: 0.97, blue: 0.93)
    static let canvasBottom = Color(red: 0.95, green: 0.92, blue: 0.87)
    static let charcoal = Color(red: 0.19, green: 0.18, blue: 0.17)
    static let secondary = Color(red: 0.43, green: 0.40, blue: 0.36)
    static let chrome = Color(red: 0.72, green: 0.70, blue: 0.67)
    static let signatureRed = Color(red: 0.894, green: 0.118, blue: 0.145)
    static let quiet = Color(red: 0.19, green: 0.66, blue: 0.56)
    static let dingDong = Color(red: 0.94, green: 0.65, blue: 0.16)
    static let voice = Color(red: 0.85, green: 0.40, blue: 0.51)
    static let accent = Color(red: 0.32, green: 0.43, blue: 0.50)
}

private struct BKEnamelCard: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                LinearGradient(
                    colors: [.white, Color(red: 0.985, green: 0.975, blue: 0.955)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(BKStyle.accent.opacity(0.38), lineWidth: 1.5)
            }
            .shadow(color: BKStyle.charcoal.opacity(0.14), radius: 13, y: 7)
            .shadow(color: .white.opacity(0.9), radius: 1, y: -1)
    }
}

private struct BKActionButtonSurface: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content
            .background(
                LinearGradient(
                    colors: [color.opacity(0.20), .white, color.opacity(0.10)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(color.opacity(0.62), lineWidth: 2)
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.94))
                    .frame(width: 46, height: 4)
                    .padding(.top, 7)
                    .accessibilityHidden(true)
            }
            .shadow(color: color.opacity(0.20), radius: 12, y: 7)
            .shadow(color: BKStyle.charcoal.opacity(0.10), radius: 3, y: 2)
    }
}

struct BKPressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .offset(y: configuration.isPressed ? 2 : 0)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

extension View {
    func bkEnamelCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(BKEnamelCard(cornerRadius: cornerRadius))
    }

    func bkActionButton(color: Color) -> some View {
        modifier(BKActionButtonSurface(color: color))
    }

    func bkNavigationTitle(_ title: String, symbolName: String) -> some View {
        navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 7) {
                        BKTitleIcon(symbolName: symbolName)
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(BKStyle.charcoal)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
    }
}

struct BKTitleIcon: View {
    let symbolName: String
    var tint = BKStyle.accent

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(
                LinearGradient(colors: [.white, BKStyle.canvasTop], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(BKStyle.chrome.opacity(0.7), lineWidth: 1)
            }
            .shadow(color: BKStyle.charcoal.opacity(0.08), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

struct HomeNavigationTitle: View {
    let title: String
    let status: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                BKTitleIcon(symbolName: "bell.fill", tint: BKStyle.dingDong)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(BKStyle.charcoal)
                    .lineLimit(1)
            }
            Text(status ?? " ")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(BKStyle.signatureRed)
                .frame(height: 14)
                .accessibilityHidden(status == nil)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 밝은 아이보리 위에 은은한 온기를 더한 병기 스타일 공용 배경.
struct CalmBackground: View {
    var body: some View {
        LinearGradient(
            colors: [BKStyle.canvasTop, .white, BKStyle.canvasBottom],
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
                .foregroundStyle(BKStyle.charcoal)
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
            .background(.white.opacity(0.82), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 1))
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
            .bkEnamelCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }
}

/// 같은 가족 공간에 등록된 모든 기기와 현재 연결 상태를 구분해 보여 주는 목록.
struct FamilyPresenceList: View {
    let members: [NearbyFamilyMember]
    let durableMemberCount: Int
    let selectedIDs: Set<UUID>
    let status: TransportStatus
    let notificationMuteSyncState: AppModel.NotificationMuteSyncState
    let onSelect: (NearbyFamilyMember) -> Void

    private let columns = [GridItem(.adaptive(minimum: FamilyPresenceLayout.minimumCardWidth), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BKTitleIcon(symbolName: "person.3.fill", tint: BKStyle.quiet)
                Text("우리 공간")
                    .font(.headline)
                    .foregroundStyle(BKStyle.charcoal)
                Spacer()
                CompactTransportStatus(status: status)
                Text("\(durableMemberCount)명 등록")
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
                                    .foregroundStyle(member.isCurrentDevice ? BKStyle.accent : BKStyle.quiet)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(FamilyPresenceLayout.visibleName(
                                    member.name,
                                    isCurrentDevice: member.isCurrentDevice
                                ))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(BKStyle.charcoal)
                                    .lineLimit(FamilyPresenceLayout.nameLineLimit)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("\(memberRole(member)) · \(memberState(member))")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(member.notificationsMuted == true ? Color.orange : Color.secondary)
                                    .lineLimit(FamilyPresenceLayout.metadataLineLimit)
                                    .minimumScaleFactor(FamilyPresenceLayout.metadataMinimumScaleFactor)
                                    .allowsTightening(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                            Spacer(minLength: 2)
                            if selectedIDs.contains(member.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(BKStyle.signatureRed)
                            } else if member.isCurrentDevice {
                                Image(systemName: member.notificationsMuted == true ? "bell.slash.fill" : "bell.fill")
                                    .foregroundStyle(member.notificationsMuted == true ? Color.orange : BKStyle.accent)
                            } else {
                                Circle()
                                    .fill(member.isCurrentDevice ? BKStyle.accent : BKStyle.quiet)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(BKStyle.canvasTop.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selectedIDs.contains(member.id) ? BKStyle.signatureRed.opacity(0.55) : BKStyle.chrome.opacity(0.35), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessibilityLabel(member))
                    .accessibilityHint(member.isCurrentDevice
                        ? (member.notificationsMuted == true ? "두 번 탭하여 알림을 켜세요" : "두 번 탭하여 알림을 끄세요")
                        : "함께 받을 사람으로 선택하거나 해제하세요")
                }
            }

            Text(selectedIDs.isEmpty
                 ? "선택하지 않으면 모두에게 보내요. 내 기기를 누르면 이 공간 알림을 끄거나 켤 수 있어요."
                 : "선택한 사람들에게만 보내요.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .bkEnamelCard(cornerRadius: 18)
    }

    private func memberRole(_ member: NearbyFamilyMember) -> String {
        member.role?.title ?? (member.isCurrentDevice ? "역할 미정" : "가족")
    }

    private func memberState(_ member: NearbyFamilyMember) -> String {
        if member.isCurrentDevice {
            let alert = member.notificationsMuted == true ? "알림 꺼짐" : "알림 켜짐"
            switch notificationMuteSyncState {
            case .synced: return "\(alert) · 이 기기"
            case .syncing: return "\(alert) · 이 기기 · 동기화 중"
            case .waitingForConnection: return "\(alert) · 이 기기 · 동기화 필요"
            }
        }
        let connection = member.isLive ? "근처 연결됨" : "공간에 등록됨"
        let alert = member.notificationsMuted == true ? "알림 꺼짐" : "알림 켜짐"
        return "\(alert) · \(connection)"
    }

    private func accessibilityLabel(_ member: NearbyFamilyMember) -> String {
        "\(FamilyPresenceLayout.visibleName(member.name, isCurrentDevice: member.isCurrentDevice)), \(memberRole(member)), \(memberState(member))"
    }
}

enum FamilyPresenceLayout {
    static let minimumCardWidth: CGFloat = 280
    static let nameLineLimit = 2
    static let metadataLineLimit = 1
    static let metadataMinimumScaleFactor: CGFloat = 0.75

    static func visibleName(_ name: String, isCurrentDevice: Bool) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return isCurrentDevice ? "이 기기" : "이름 없는 기기" }
        return trimmed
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
        .bkEnamelCard(cornerRadius: 16)
    }
}

struct CallHistoryList: View {
    let entries: [CallHistoryEntry]
    let onReplayVoice: (CallHistoryEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                BKTitleIcon(symbolName: "clock.arrow.circlepath", tint: BKStyle.accent)
                Text("최근 기록")
                    .font(.headline)
                    .foregroundStyle(BKStyle.charcoal)
            }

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
        .bkEnamelCard(cornerRadius: 18)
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
                    .background(BKStyle.accent, in: Capsule())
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

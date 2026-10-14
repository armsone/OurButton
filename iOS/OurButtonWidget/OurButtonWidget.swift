import AppIntents
import SwiftUI
import WidgetKit

// MARK: - 방 선택(위젯 편집) 구성

struct WidgetRoomEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "방")
    static let defaultQuery = WidgetRoomQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetRoomQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetRoomEntity] {
        let state = WidgetSharedStore.load()
        return identifiers.compactMap { identifier in
            guard let id = UUID(uuidString: identifier),
                  let room = state.room(id: id) else { return nil }
            return WidgetRoomEntity(id: identifier, name: room.name)
        }
    }

    func suggestedEntities() async throws -> [WidgetRoomEntity] {
        WidgetSharedStore.load().rooms.map {
            WidgetRoomEntity(id: $0.id.uuidString, name: $0.name)
        }
    }

    func defaultResult() async -> WidgetRoomEntity? {
        guard let room = WidgetSharedStore.load().activeRoom else { return nil }
        return WidgetRoomEntity(id: room.id.uuidString, name: room.name)
    }
}

struct OurButtonWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "버튼 위젯 설정"
    static let description = IntentDescription(
        "띵동을 보낼 방을 고르세요. 비워 두면 앱에서 사용 중인 방으로 보내요."
    )

    @Parameter(title: "띵동 보낼 방")
    var room: WidgetRoomEntity?
}

// MARK: - 띵동 즉시 전송 인텐트

/// CallEvent와 같은 JSON 형태의 최소 페이로드. 위젯 익스텐션에서 바로 서버로 보낸다.
private struct WidgetDingDongEvent: Encodable {
    var version = 1
    let id: UUID
    var kind = "dingDong"
    let spaceID: UUID
    let senderName: String
    let senderID: UUID?
    let senderRole: String?
    let sentAt: Date
}

enum WidgetSendError: Error {
    case roomUnavailable
    case backendUnavailable
    case httpError(Int)
    case cooldownActive
    case cooldownUnavailable
}

struct SendDingDongIntent: AppIntent {
    static let title: LocalizedStringResource = "띵동 보내기"
    static let description = IntentDescription("선택한 방의 가족에게 띵동을 바로 보내요.")

    @Parameter(title: "방 ID")
    var roomID: String?

    init() {}

    init(roomID: String?) {
        self.roomID = roomID
    }

    func perform() async throws -> some IntentResult {
        let state = WidgetSharedStore.load()
        let room: WidgetRoomInfo?
        if let roomID, let id = UUID(uuidString: roomID) {
            room = state.room(id: id)
        } else {
            room = state.activeRoom
        }
        guard let room else { throw WidgetSendError.roomUnavailable }
        guard let baseURL = state.backendURLString.flatMap(URL.init(string:)) else {
            throw WidgetSendError.backendUnavailable
        }
        // 앱과 동일하게 가족 호출 쿨다운을 둔다(자녀 방만, 앱의 role == .child 제한과 동일).
        // App Group 저장소를 못 쓰면 보호 없이 그냥 보내지 않고 명시적으로 실패한다.
        let appliesCooldown = room.role == "child"
        var cooldownClaim: UUID?
        if appliesCooldown {
            guard WidgetCooldownStore.isStorageAvailable else {
                throw WidgetSendError.cooldownUnavailable
            }
            guard let claim = WidgetCooldownStore.reserveIfAvailable(roomID: room.id) else {
                throw WidgetSendError.cooldownActive
            }
            cooldownClaim = claim
        }
        let trimmedName = room.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let event = WidgetDingDongEvent(
            id: UUID(),
            spaceID: room.id,
            senderName: trimmedName.isEmpty ? "가족" : trimmedName,
            senderID: state.deviceID,
            senderRole: room.role,
            sentAt: .now
        )
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var request = URLRequest(url: baseURL.appending(path: "v1/spaces/\(room.id.uuidString)/calls"))
            request.timeoutInterval = 12
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(room.secret, forHTTPHeaderField: "X-Space-Secret")
            request.httpBody = try encoder.encode(event)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw WidgetSendError.httpError(http.statusCode)
            }
        } catch {
            if let cooldownClaim {
                WidgetCooldownStore.cancelReservation(roomID: room.id, claim: cooldownClaim)
            }
            throw error
        }
        return .result()
    }
}

// MARK: - 타임라인

private struct OurButtonWidgetEntry: TimelineEntry {
    let date: Date
    /// 띵동을 보낼 방. nil이면 선택된 방도 사용 중인 방도 없는 상태.
    let dingRoomID: UUID?
    let dingRoomName: String?
}

private struct OurButtonWidgetProvider: AppIntentTimelineProvider {
    private func entry(for configuration: OurButtonWidgetConfigurationIntent) -> OurButtonWidgetEntry {
        let state = WidgetSharedStore.load()
        var room: WidgetRoomInfo?
        if let idString = configuration.room?.id, let id = UUID(uuidString: idString) {
            room = state.room(id: id)
        }
        if room == nil { room = state.activeRoom }
        return OurButtonWidgetEntry(date: .now, dingRoomID: room?.id, dingRoomName: room?.name)
    }

    func placeholder(in context: Context) -> OurButtonWidgetEntry {
        OurButtonWidgetEntry(date: .now, dingRoomID: nil, dingRoomName: "우리 집")
    }

    func snapshot(for configuration: OurButtonWidgetConfigurationIntent,
                  in context: Context) async -> OurButtonWidgetEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: OurButtonWidgetConfigurationIntent,
                  in context: Context) async -> Timeline<OurButtonWidgetEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }
}

// MARK: - 화면

private enum WidgetAction: String {
    case quiet
    case voice
    case open

    var url: URL { URL(string: "buttonfamily://\(rawValue)")! }
}

private struct ActionTile: View {
    let title: String
    let symbol: String
    let color: Color
    let action: WidgetAction

    var body: some View {
        Group {
            if #available(iOSApplicationExtension 18.0, *) {
                Button(intent: OpenURLIntent(action.url)) {
                    label
                }
            } else {
                Link(destination: action.url) {
                    label
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var label: some View {
        TileLabel(title: title, symbol: symbol, color: color)
    }
}

private struct TileLabel: View {
    let title: String
    let symbol: String
    let color: Color
    var subtitle: String?

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: subtitle == nil ? 22 : 19, weight: .bold))
            Text(title)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 8, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(0.75)
            }
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// 띵동 타일. 방이 정해져 있으면 위젯에서 바로 전송하고,
/// 방이 없으면 비활성 안내만 보여 준다(위젯 편집에서 방 선택).
private struct DingDongTile: View {
    let entry: OurButtonWidgetEntry

    var body: some View {
        if let roomID = entry.dingRoomID {
            Button(intent: SendDingDongIntent(roomID: roomID.uuidString)) {
                TileLabel(title: "띵동", symbol: "bell.badge.fill",
                          color: .red, subtitle: entry.dingRoomName)
            }
            .buttonStyle(.plain)
        } else {
            TileLabel(title: "방 없음", symbol: "bell.slash.fill",
                      color: .secondary, subtitle: "편집에서 선택")
        }
    }
}

private struct OurButtonWidgetView: View {
    let entry: OurButtonWidgetEntry

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
            ActionTile(title: "톡톡", symbol: "hand.tap.fill", color: .secondary, action: .quiet)
            DingDongTile(entry: entry)
            ActionTile(title: "음성", symbol: "mic.fill", color: .orange, action: .voice)
            ActionTile(title: "앱 열기", symbol: "arrow.up.forward.app.fill", color: .blue, action: .open)
        }
        .containerBackground(Color(uiColor: .systemBackground), for: .widget)
    }
}

struct ParentButtonWidget: Widget {
    let kind = "ParentButtonWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: OurButtonWidgetConfigurationIntent.self,
                               provider: OurButtonWidgetProvider()) { entry in
            OurButtonWidgetView(entry: entry)
        }
        .configurationDisplayName("부모 버튼")
        .description("띵동은 위젯에서 바로 전송돼요. 위젯을 길게 눌러 '위젯 편집'에서 방을 고르세요.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

struct ChildButtonWidget: Widget {
    let kind = "ChildButtonWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: OurButtonWidgetConfigurationIntent.self,
                               provider: OurButtonWidgetProvider()) { entry in
            OurButtonWidgetView(entry: entry)
        }
        .configurationDisplayName("자녀 버튼")
        .description("띵동은 위젯에서 바로 전송돼요. 위젯을 길게 눌러 '위젯 편집'에서 방을 고르세요.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

@main
struct OurButtonWidgetBundle: WidgetBundle {
    var body: some Widget {
        ParentButtonWidget()
        ChildButtonWidget()
    }
}

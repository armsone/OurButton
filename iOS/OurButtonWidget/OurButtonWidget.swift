import AppIntents
import SwiftUI
import WidgetKit

private struct OurButtonWidgetEntry: TimelineEntry {
    let date: Date
}

private struct OurButtonWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> OurButtonWidgetEntry {
        OurButtonWidgetEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (OurButtonWidgetEntry) -> Void) {
        completion(OurButtonWidgetEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OurButtonWidgetEntry>) -> Void) {
        completion(Timeline(entries: [OurButtonWidgetEntry(date: .now)], policy: .never))
    }
}

private enum WidgetAction: String {
    case quiet
    case ding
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
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .bold))
            Text(title)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }
}

private struct RoleTile: View {
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "figure.and.child.holdinghands")
                .font(.system(size: 21, weight: .semibold))
            Text("자녀")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ParentWidgetView: View {
    let entry: OurButtonWidgetEntry

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
            ActionTile(title: "톡톡", symbol: "hand.tap.fill", color: .secondary, action: .quiet)
            ActionTile(title: "띵동", symbol: "bell.badge.fill", color: .red, action: .ding)
            ActionTile(title: "음성", symbol: "mic.fill", color: .orange, action: .voice)
            ActionTile(title: "앱 열기", symbol: "arrow.up.forward.app.fill", color: .blue, action: .open)
        }
        .containerBackground(Color(uiColor: .systemBackground), for: .widget)
    }
}

private struct ChildWidgetView: View {
    let entry: OurButtonWidgetEntry

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
            ActionTile(title: "톡톡", symbol: "hand.tap.fill", color: .secondary, action: .quiet)
            ActionTile(title: "띵동", symbol: "bell.badge.fill", color: .red, action: .ding)
            ActionTile(title: "음성", symbol: "mic.fill", color: .orange, action: .voice)
            ActionTile(title: "앱 열기", symbol: "arrow.up.forward.app.fill", color: .blue, action: .open)
        }
        .containerBackground(Color(uiColor: .systemBackground), for: .widget)
    }
}

struct ParentButtonWidget: Widget {
    let kind = "ParentButtonWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OurButtonWidgetProvider()) { entry in
            ParentWidgetView(entry: entry)
        }
        .configurationDisplayName("부모 버튼")
        .description("같은 공간 가족에게 바로 호출해요.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

struct ChildButtonWidget: Widget {
    let kind = "ChildButtonWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OurButtonWidgetProvider()) { entry in
            ChildWidgetView(entry: entry)
        }
        .configurationDisplayName("자녀 버튼")
        .description("음성과 호출을 가족에게 바로 보내요.")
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

import SwiftUI

/// 호출 수신 화면. 보낸 사람·시각을 보여 주고 확인(응답)할 수 있다.
struct IncomingCallView: View {
    @Environment(AppModel.self) private var model
    let event: CallEvent

    var body: some View {
        ZStack {
            CalmBackground()
            VStack(spacing: 28) {
                Spacer()

                Image(systemName: iconName)
                    .font(.system(size: 88))
                    .foregroundStyle(iconColor)
                    .symbolEffect(.bounce, options: .repeat(2), value: event.id)

                VStack(spacing: 8) {
                    Text("\(event.senderName)의 \(event.kind.title)")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(event.sentAt.formatted(date: .omitted, time: .shortened))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if event.kind == .voiceMessage, let voice = event.voiceData {
                    Button {
                        model.voiceMessagePlayer.play(voice)
                    } label: {
                        Label("음성 메시지 듣기", systemImage: "play.circle.fill")
                            .font(.headline)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 16)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button {
                    model.acknowledge(event)
                } label: {
                    Text("확인했어요")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
                .buttonStyle(.borderedProminent)
                .padding(.bottom, 24)
            }
            .padding(24)
            .frame(maxWidth: 560)
        }
    }

    private var iconName: String {
        switch event.kind {
        case .voiceMessage: return "mic.circle.fill"
        case .quietAlert: return "bell.slash.circle.fill"
        case .siren: return "exclamationmark.triangle.fill"
        case .dingDong, .acknowledge, .presence: return "bell.circle.fill"
        }
    }

    private var iconColor: Color {
        switch event.kind {
        case .voiceMessage: return BKStyle.voice
        case .quietAlert: return BKStyle.quiet
        case .siren: return BKStyle.signatureRed
        case .dingDong, .acknowledge, .presence: return BKStyle.dingDong
        }
    }
}

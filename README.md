# 버튼 (Button)

멀리 있는 가족을 부드럽게 부르는 "우리 집 초인종" iOS MVP입니다.
가족 기기에서 호출할 수 있고, 자녀 역할에서는 음성 보내기만 제외됩니다. 수신 기기에는 호출 화면이 뜨고
확인(응답)할 수 있습니다.

1. **조용히 알림**: 소리 없이 알림 화면만 표시합니다.
2. **띵동 알림**: 알림 화면과 함께 기존 "띵동" 소리를 재생합니다.
3. **목소리 전달**: 버튼을 누르고 있는 동안만 녹음(최대 15초)하고, 손을 떼면
   자동으로 전송됩니다. 아이 기기는 별도 띵동 소리 없이 수신된 목소리를 재생합니다.

- 프로젝트: `iOS/iOS.xcodeproj` (프로젝트·타깃·스킴 이름 모두 `iOS`, 홈 화면 표시 이름 "버튼")
- 대상: iPhone + iPad (iOS 17+), SwiftUI, Apple 프레임워크만 사용 (서드파티 의존성 없음)
- 빌드: Xcode 16 이상에서 `iOS` 스킴 선택 후 실행. 테스트는 `Cmd+U`.

## 지금 로컬에서 동작하는 것

- **가족 공간 설정**: 첫 기기에서 공간 생성 → 초대 QR 표시(CoreImage 생성).
  다른 기기에서 QR 스캔(AVFoundation 카메라)으로 참여. 카메라를 사용할 수 없는
  환경에서는 초대 링크(`buttonapp://invite/v1?...`)를 붙여 넣을 수 있습니다.
- **역할 선택**: 부모/자녀 역할을 기기에 저장(UserDefaults).
- **근거리 호출**: MultipeerConnectivity(블루투스·피어 투 피어 Wi-Fi, iOS가 관리)로
  **양쪽 앱이 켜져 있는 동안** 같은 공간에 등록된 기기끼리 호출을 주고받습니다.
  광고/탐색은 등록된 공간 ID로만 하고, 초대 수락 시 공간 비밀값을 대조합니다.
- **띵동 소리**: AVAudioEngine으로 두 음(E5→C5)을 실시간 합성해 재생합니다. 음원 파일 없음.
  "조용히 알림"은 같은 알림 화면을 띄우되 이 소리를 재생하지 않습니다(`CallEvent.Kind.quietAlert`).
- **목소리 전달**: 버튼을 누르고 있는 동안만 녹음(AVAudioRecorder, AAC, 최대 15초)하고,
  손을 떼면 자동으로 전송 페이로드에 실어 보냅니다. 실시간 통화(VoIP)가 아니며 UI에도
  그렇게 표기합니다. 최초 마이크 권한 요청이 끝나기 전에 손을 떼도 녹음이 시작되지
  않도록 처리합니다.
- **확인(응답)**: 수신 측이 "확인했어요"를 누르면 발신 측에 확인 이벤트가 돌아옵니다.
- **한 사람 호출**: 우리 공간 목록에서 가족 한 명을 선택하면 해당 기기만 울리고,
  다른 기기는 징검다리 중계만 수행합니다. 선택하지 않으면 공간 전체에 전송합니다.
- **전송 기록**: 호출을 보낸 즉시 같은 배너 영역에 전송 기록을 표시하고,
  상대가 확인하면 확인 기록으로 바뀝니다.
- **데모 모드**: 상대 기기가 없어도 보낸 호출이 1초 뒤 같은 기기로 되돌아와
  수신 화면까지 확인할 수 있습니다(설정에서 토글).
- **권한**: 카메라·마이크·로컬 네트워크·알림 권한은 해당 기능을 실제로 사용할 때만 요청합니다.

## 원거리 서버와 APNs

- `server/`에 Synology Container Manager용 Node.js/APNs 서버와 Compose 구성이 있습니다.
- 앱은 APNs 토큰을 가족 공간·설치 기기와 함께 서버에 등록하고, 근거리 전송과 동시에
  원거리 서버에도 호출을 보냅니다.
- 가족 공간의 32자리 비밀값을 서버 요청에 사용하고, 발신 기기에는 같은 푸시를 되돌리지 않습니다.
- APNs `.p8` 비밀키는 저장소에 포함하지 않으며 NAS의 `server/secrets`에만 직접 저장합니다.
- 앱 서버 주소는 `Info.plist`의 `ButtonBackendURL`로 구성합니다.

## iOS 백그라운드 제약 (정직한 한계)

- MultipeerConnectivity는 백그라운드에서 상시 실행을 보장하지 않습니다. 근거리는
  Wi-Fi·Bluetooth를 함께 사용하고, 정지되거나 멀어지면 APNs 원거리 알림으로 보완합니다.
- `UIBackgroundModes: remote-notification`은 향후 서버가 보내는 사일런트 푸시 처리를
  위한 표준 선언일 뿐, 앱을 계속 살아 있게 만들지 않습니다.
- 화면이 꺼진 기기를 깨우는 정상 경로는 APNs 푸시입니다. 잠금 상태의 조용한 알림과
  띵동 알림은 시스템이 표시·재생하지만, 녹음 음성의 즉시 자동 재생은 iOS가 백그라운드
  실행 시간을 허용한 경우에만 가능합니다.

## 구조

```
iOS/iOS
├── App/          진입점, AppDelegate(APNs 토큰·포그라운드 알림)
├── Models/       FamilySpace, FamilyRole, CallEvent(quietAlert/dingDong/voiceMessage/
│                 acknowledge +코덱), QRInvite(+검증)
├── Services/     CallTransport 프로토콜, MultipeerTransport, LocalDemoTransport,
│                 DingDongPlayer, VoiceRecorder, QRCodeGenerator,
│                 PushRegistrationService, BackendClient
├── ViewModels/   AppModel(@MainActor @Observable, 전역 상태·영속화·전송 배선)
└── Views/        설정 흐름, 부모/자녀 홈, 음성 메시지, 초대 QR, 수신 화면, 설정
iOS/iOSTests      QR 초대 파싱·검증, CallEvent 인코딩·디코딩 단위 테스트
```

전송 페이로드(`CallEvent`)는 근거리·원격 공용 JSON이며 버전 필드로 하위 호환을 검증합니다.

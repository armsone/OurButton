# OurButton NAS 서버

Synology Container Manager에서 실행하는 가족 전용 푸시 중계 서버입니다. iOS 기기에는
APNs, Android 기기에는 FCM(HTTP v1)으로 전달하며, 외부 패키지 없이 Node.js 기본
기능만 사용합니다. 기기 토큰과 호출 데이터는 Container Manager의 전용 `button-data`
볼륨에 저장합니다.

## NAS 배치 폴더

`button-server` 폴더 안에 이 디렉터리의 파일을 복사하고 아래 두 폴더를 만듭니다.

```text
button-server/
├── compose.yaml
├── Dockerfile
├── package.json
├── src/
└── secrets/
    ├── AuthKey.p8
    └── fcm-service-account.json
```

`.env.example`을 `.env`로 복사한 뒤 Apple Developer의 `APNS_KEY_ID`와 `APNS_TEAM_ID`만
기록합니다. `.p8` 파일 내용과 가족 공간 비밀값은 채팅이나 Git에 올리지 않습니다.

Container Manager에서 `compose.yaml`을 프로젝트로 빌드하면 NAS 내부의 8787 포트에
서비스가 열립니다. 외부에는 이 포트를 직접 노출하지 말고 DSM 역방향 프록시의 HTTPS
주소를 연결합니다.

## Android(FCM) 설정

1. [Firebase 콘솔](https://console.firebase.google.com)에서 프로젝트를 만들고 Android
   앱을 등록합니다.
2. Google Cloud 콘솔에서 해당 프로젝트의 **Firebase Cloud Messaging API (v1)** 를
   사용 설정합니다.
3. 프로젝트 설정 → 서비스 계정에서 **새 비공개 키 생성**으로 서비스 계정 JSON 파일을
   내려받아 `secrets/fcm-service-account.json`으로 저장합니다.
4. Container Manager에서 프로젝트를 재시작(중지 후 빌드/실행)하면 컨테이너가
   `FCM_SERVICE_ACCOUNT_PATH` 경로로 파일을 읽기 전용으로 마운트합니다.

서비스 계정 JSON 파일은 절대 Git에 커밋하거나 채팅·이슈에 붙여넣지 않습니다.
`secrets/` 폴더는 `.gitignore`로 제외되어 있으며, NAS에만 보관합니다.

## 상태 확인

`GET /health`가 `{ "ok": true, "apnsConfigured": true, "fcmConfigured": true }`를
반환하면 서비스 계정 필수 필드와 개인 키 파싱까지 확인되어 두 푸시 경로가 준비된
상태입니다. 이 `compose.yaml`은 FCM 서비스 계정 파일을 필수로 마운트합니다. APNs만
운영하려면 `FCM_SERVICE_ACCOUNT_PATH` 환경 변수와 해당 볼륨 마운트를 함께 제거해야
하며, 그 경우 `fcmConfigured: false`여도 APNs 동작에는 영향이 없습니다.

기기 등록(`POST /v1/devices`)은 `platform` 필드로 `ios`/`android`를 구분하며,
생략하면 기존과 같이 `ios`로 처리합니다.

`role`은 `parent`, `child`, `general` 중 하나입니다. 생략한 기존 요청은 `child`로
처리합니다. `general`은 화면에서 `일반`으로 표시하며 서버의 구성원 조회·호출 저장·
푸시·inbox 권한과 동작은 `parent`와 같습니다. 지원하지 않는 role은 HTTP 400입니다.

가족 구성원 등록도 같은 엔드포인트를 사용합니다. 푸시 권한이 없거나 토큰을 아직
받지 못했으면 `token`을 생략하거나 빈 문자열로 보내도 구성원은 등록됩니다. 이후
토큰을 포함해 다시 보내면 같은 `spaceID + deviceID` 구성원을 멱등 갱신합니다. 토큰을
생략한 재등록은 이미 저장된 APNs/FCM 토큰을 지우지 않습니다.

## 구성원별 수동 알림 끄기

이미 등록된 구성원이 자기 알림을 끄거나 켤 때도 `POST /v1/devices`를 사용합니다.
공간·기기 식별자와 공간 비밀값을 보내고 `notificationsMuted`만 추가하면 됩니다.

```json
{
  "spaceID": "58f75b02-0e62-43db-bcd5-6e6f78396f8f",
  "secret": "공간의 32자리 비밀값",
  "deviceID": "086b7a17-9347-4b3d-b338-22031e236081",
  "notificationsMuted": true
}
```

`token`은 생략하거나 빈 문자열로 보낼 수 있고 기존 토큰·구성원 이름·역할은
보존됩니다. 같은 값을 여러 번 보내도 결과는 같으며 성공은 HTTP 204입니다. 잘못된
공간 비밀값이나 등록되지 않은 기기 조합은 HTTP 401, boolean이 아닌 값은 HTTP 400을
반환합니다. 최초 구성원 등록에서는 이 필드를 생략하며 기본값은 `false`입니다.

`GET /v1/spaces/{spaceID}/members`의 각 구성원에는
`notificationsMuted: true|false`가 항상 포함됩니다. 기존 데이터는 `false`입니다.
알림이 꺼진 구성원은 목록에서 사라지지 않지만 서버가 APNs/FCM을 호출하지 않습니다.
모든 대상이 알림을 끈 호출은 이벤트를 복구용으로 저장하고 HTTP 202와
`{ "delivered": 0, "attempted": 0, "muted": N, "queued": true,
"deliveryState": "queued", "queuedRecipients": N }`를 반환합니다. 일부만 꺼졌으면
HTTP 202 응답에 실제 푸시 시도 결과와 `muted`, `queuedRecipients`를 함께 반환합니다.

호출(`POST /v1/spaces/{spaceID}/calls`)은 등록된 공간 비밀값을 요구하고, `event.id`를
멱등 키로 사용합니다. 같은 ID와 같은 JSON 의미의 재시도는 같은 이벤트로 처리하며,
같은 ID에 다른 payload를 보내면 HTTP 409를 반환합니다. 호출 payload는 최대 10분 동안,
최대 1,000개까지 보관됩니다. 주소가 지정된 구성원이 있으면 푸시 토큰·연결·mute와
무관하게 HTTP 202로 저장을 확정합니다. 응답의 `deliveryState`는 ACK 전까지 `queued`,
`queuedRecipients`는 아직 기기 ACK를 기다리는 구성원 수입니다. `delivered`는 기존
호환용 푸시 공급자 접수 수이지 사용자가 실제 처리했다는 뜻이 아닙니다. 푸시 실패는
`pushFailed`, 토큰 없는 대상은 `unreachable`, mute 대상은 `muted`로 구분합니다. 지정한
구성원 자체가 없을 때만 HTTP 404 `recipient_not_found`입니다.

## 기기별 미수신함과 ACK

기기는 foreground 진입, 재실행, 연결 복구와 화면이 보이는 동안의 제한된 주기에서
다음 API로 자기 미수신 이벤트를 가져옵니다.

```text
GET /v1/spaces/{spaceID}/events?deviceID={deviceID}&cursor={optionalCursor}
X-Space-Secret: {spaceSecret}
```

성공 응답은 아래 형태이며 한 번에 최대 100개입니다.

```json
{
  "events": [],
  "cursor": "1750000000000:2f3262c5-b9c7-4ca2-9569-d02978a78345",
  "hasMore": false
}
```

cursor는 불투명 문자열로 저장하고 그대로 다시 보냅니다. 미ACK 이벤트는 cursor보다
오래돼도 다시 반환하므로 클라이언트는 eventID로 중복을 제거하고, 실제 처리 성공 후
ACK한 다음 cursor를 저장합니다. 잘못된 요청은 HTTP 400, 공간 비밀값과 등록 기기가
맞지 않으면 HTTP 401입니다.

```text
POST /v1/spaces/{spaceID}/events/{eventID}/ack
X-Space-Secret: {spaceSecret}
Content-Type: application/json

{ "deviceID": "086b7a17-9347-4b3d-b338-22031e236081" }
```

최초 ACK는 HTTP 200 `{ "acknowledged": true, "duplicate": false }`, 반복 ACK는
HTTP 200 `{ "acknowledged": true, "duplicate": true }`입니다. 해당 기기 대상이 아닌
이벤트는 HTTP 404입니다. ACK는 그 기기의 pending 상태만 제거하고 방송의 다른
수신자 상태는 유지합니다. 모든 대상이 이미 ACK한 eventID를 다시 POST하면 새 푸시를
만들지 않고 HTTP 200 `deliveryState: acknowledged`를 반환합니다.

# 버튼 NAS 서버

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

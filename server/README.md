# 버튼 NAS 서버

Synology Container Manager에서 실행하는 가족 전용 APNs 중계 서버입니다. 외부 패키지 없이
Node.js 기본 기능만 사용하며, 기기 토큰과 호출 데이터는 Container Manager의 전용
`button-data` 볼륨에 저장합니다.

## NAS 배치 폴더

`button-server` 폴더 안에 이 디렉터리의 파일을 복사하고 아래 두 폴더를 만듭니다.

```text
button-server/
├── compose.yaml
├── Dockerfile
├── package.json
├── src/
└── secrets/
    └── AuthKey.p8
```

`.env.example`을 `.env`로 복사한 뒤 Apple Developer의 `APNS_KEY_ID`와 `APNS_TEAM_ID`만
기록합니다. `.p8` 파일 내용과 가족 공간 비밀값은 채팅이나 Git에 올리지 않습니다.

Container Manager에서 `compose.yaml`을 프로젝트로 빌드하면 NAS 내부의 8787 포트에
서비스가 열립니다. 외부에는 이 포트를 직접 노출하지 말고 DSM 역방향 프록시의 HTTPS
주소를 연결합니다.

`GET /health`가 `{ "ok": true, "apnsConfigured": true }`를 반환하면 APNs 준비가 끝난
상태입니다.

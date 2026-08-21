import { createPrivateKey, sign } from "node:crypto";
import { readFile } from "node:fs/promises";

const OAUTH_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const DEFAULT_TOKEN_URI = "https://oauth2.googleapis.com/token";
const TOKEN_EARLY_REFRESH_MS = 5 * 60 * 1000;
const FCM_REQUEST_TIMEOUT_MS = 10_000;

function base64url(value) {
  return Buffer.from(value).toString("base64url");
}

// FCM HTTP v1 클라이언트. Google 서비스 계정 파일을 지연 로드하고 OAuth 액세스
// 토큰을 만료 5분 전까지 캐시합니다. 토큰과 개인 키는 절대 로그에 남기지 않습니다.
export class FCMClient {
  constructor({ serviceAccountPath } = {}) {
    this.serviceAccountPath = serviceAccountPath;
    this.serviceAccount = null;
    this.cachedToken = null;
    this.refreshing = null;
  }

  get isConfigured() {
    return Boolean(this.serviceAccountPath);
  }

  async configurationStatus() {
    if (!this.isConfigured) return false;
    try {
      await this.account();
      return true;
    } catch {
      return false;
    }
  }

  async account() {
    if (!this.serviceAccount) {
      const parsed = JSON.parse(await readFile(this.serviceAccountPath, "utf8"));
      if (!parsed.client_email || !parsed.private_key || !parsed.project_id) {
        throw new Error("FCM service account file is missing required fields");
      }
      // 상태 확인 단계에서도 손상되거나 잘못된 개인 키 파일을 준비 완료로
      // 보고하지 않도록 실제 키 파싱까지 검증합니다.
      createPrivateKey(parsed.private_key);
      this.serviceAccount = parsed;
    }
    return this.serviceAccount;
  }

  async accessToken(forceRefresh = false) {
    if (!forceRefresh && this.cachedToken && Date.now() < this.cachedToken.expiresAt - TOKEN_EARLY_REFRESH_MS) {
      return this.cachedToken.value;
    }
    // 동시 요청이 몰려도 갱신은 한 번만 수행합니다.
    if (!this.refreshing) {
      this.refreshing = this.fetchToken().finally(() => { this.refreshing = null; });
    }
    return this.refreshing;
  }

  async fetchToken() {
    const account = await this.account();
    const tokenURI = account.token_uri ?? DEFAULT_TOKEN_URI;
    const now = Math.floor(Date.now() / 1000);
    const header = base64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
    const claims = base64url(JSON.stringify({
      iss: account.client_email,
      scope: OAUTH_SCOPE,
      aud: tokenURI,
      iat: now,
      exp: now + 3600,
    }));
    const unsigned = `${header}.${claims}`;
    const signature = sign("RSA-SHA256", Buffer.from(unsigned), createPrivateKey(account.private_key))
      .toString("base64url");
    const response = await fetch(tokenURI, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion: `${unsigned}.${signature}`,
      }),
      signal: AbortSignal.timeout(FCM_REQUEST_TIMEOUT_MS),
    });
    if (!response.ok) throw new Error(`FCM OAuth token request failed with status ${response.status}`);
    const body = await response.json();
    if (!body.access_token) throw new Error("FCM OAuth response did not include an access token");
    const lifetimeMS = Math.max(Number(body.expires_in ?? 3600), 60) * 1000;
    this.cachedToken = { value: body.access_token, expiresAt: Date.now() + lifetimeMS };
    return this.cachedToken.value;
  }

  // data는 문자열 값만 담은 라우팅 메타데이터 객체입니다. 알림 본문은 싣지 않습니다.
  async send(device, data) {
    if (!this.isConfigured) throw new Error("FCM environment is not configured");
    const account = await this.account();
    const message = {
      token: device.token,
      data,
      android: { priority: "HIGH", ttl: "600s" },
    };
    let result = await this.post(account.project_id, message, await this.accessToken());
    if (result.status === 401) {
      result = await this.post(account.project_id, message, await this.accessToken(true));
    }
    return result;
  }

  async post(projectID, message, accessToken) {
    const response = await fetch(`https://fcm.googleapis.com/v1/projects/${projectID}/messages:send`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${accessToken}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ message }),
      signal: AbortSignal.timeout(FCM_REQUEST_TIMEOUT_MS),
    });
    return { status: response.status, body: await response.text() };
  }
}

// 영구적으로 무효한 토큰만 삭제 대상으로 판정합니다. UNREGISTERED(404)와,
// 오류 본문이 토큰 자체를 지목하는 INVALID_ARGUMENT(400)만 해당합니다.
// 일반적인 400 오류로는 토큰을 지우지 않습니다.
export function isPermanentFCMTokenFailure(result) {
  const body = String(result?.body ?? "");
  if (result?.status === 404 && body.includes("UNREGISTERED")) return true;
  if (result?.status === 400 && body.includes("INVALID_ARGUMENT") &&
      (body.includes("message.token") || /registration token/i.test(body))) {
    return true;
  }
  return false;
}

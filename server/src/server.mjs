import { createServer } from "node:http";
import { connect } from "node:http2";
import { createHash, createPrivateKey, sign, timingSafeEqual } from "node:crypto";
import { mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { FCMClient, isPermanentFCMTokenFailure } from "./fcm.mjs";

// Swift Data의 JSON base64 오버헤드까지 포함해 2 MiB 음성 원본을 수용한다.
const MAX_BODY_BYTES = 3_000_000;
const APNS_REQUEST_TIMEOUT_MS = 10_000;
const EVENT_TTL_MS = 10 * 60 * 1000;
const TOKEN_PATTERN = /^[0-9a-f]{64,256}$/i;
// FCM 등록 토큰은 형식이 문서화되어 있지 않으므로 보수적이되 관대하게 검사합니다.
// 대소문자는 의미가 있으므로 저장 시 원형을 유지합니다.
const FCM_TOKEN_PATTERN = /^[^\s\u0000-\u001f\u007f]{20,4096}$/u;
const SECRET_PATTERN = /^[0-9a-f]{32}$/i;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function secretDigest(secret) {
  return createHash("sha256").update(secret, "utf8").digest("hex");
}

export function secretsMatch(secret, digest) {
  if (!SECRET_PATTERN.test(secret ?? "") || !/^[0-9a-f]{64}$/i.test(digest ?? "")) return false;
  return timingSafeEqual(Buffer.from(secretDigest(secret), "hex"), Buffer.from(digest, "hex"));
}

export function notificationPayload(event) {
  const sender = String(event.senderName || "가족").slice(0, 20);
  const body = event.kind === "quietAlert"
    ? "조용히 호출했어요."
    : event.kind === "siren"
      ? "긴급 사이렌 호출이 왔어요."
      : event.kind === "dingDong"
        ? "띵동 띵동 띵동, 호출이 왔어요."
        : event.kind === "voiceMessage"
          ? "음성 메시지가 도착했어요."
          : "확인했어요.";
  const aps = {
    alert: { title: sender, body },
    "content-available": 1,
    "thread-id": `family-call-${event.spaceID}`,
  };
  if (event.kind === "siren") aps.sound = "siren.wav";
  if (event.kind === "dingDong") aps.sound = "dingdong3.wav";
  if (event.kind === "voiceMessage") aps.sound = "default";
  return {
    aps,
    button: {
      version: 1,
      eventID: event.id,
      spaceID: event.spaceID,
      kind: event.kind,
      senderName: event.senderName,
      senderID: event.senderID,
      targetID: event.targetID,
      targetIDs: event.targetIDs,
    },
  };
}

// FCM data-only 메시지: 라우팅 메타데이터만 문자열로 전달하고 알림 본문은 싣지 않습니다.
export function fcmDataPayload(event) {
  return {
    version: String(event.version ?? 1),
    eventID: String(event.id),
    spaceID: String(event.spaceID),
    kind: String(event.kind),
  };
}

function base64url(value) {
  return Buffer.from(value).toString("base64url");
}

class APNsClient {
  constructor({ keyPath, keyID, teamID, topic }) {
    this.keyPath = keyPath;
    this.keyID = keyID;
    this.teamID = teamID;
    this.topic = topic;
    this.cachedJWT = null;
  }

  get isConfigured() {
    return Boolean(this.keyPath && this.keyID && this.teamID && this.topic);
  }

  async jwt() {
    const now = Math.floor(Date.now() / 1000);
    if (this.cachedJWT && now - this.cachedJWT.createdAt < 50 * 60) return this.cachedJWT.value;
    const keyPEM = await readFile(this.keyPath, "utf8");
    const header = base64url(JSON.stringify({ alg: "ES256", kid: this.keyID }));
    const claims = base64url(JSON.stringify({ iss: this.teamID, iat: now }));
    const unsigned = `${header}.${claims}`;
    const signature = sign(null, Buffer.from(unsigned), {
      key: createPrivateKey(keyPEM),
      dsaEncoding: "ieee-p1363",
    }).toString("base64url");
    const value = `${unsigned}.${signature}`;
    this.cachedJWT = { value, createdAt: now };
    return value;
  }

  async send(device, payload) {
    if (!this.isConfigured) throw new Error("APNs environment is not configured");
    const authority = device.environment === "production"
      ? "https://api.push.apple.com"
      : "https://api.sandbox.push.apple.com";
    const client = connect(authority);
    return new Promise(async (resolve, reject) => {
      let settled = false;
      const finish = (callback, value, shouldDestroy = false) => {
        if (settled) return;
        settled = true;
        client.setTimeout(0);
        client.removeListener("error", fail);
        if (shouldDestroy) client.destroy();
        else client.close();
        callback(value);
      };
      const fail = (error) => finish(reject, error, true);

      client.once("error", fail);
      client.setTimeout(APNS_REQUEST_TIMEOUT_MS, () => {
        fail(new Error("APNs request timed out"));
      });
      try {
        const request = client.request({
          ":method": "POST",
          ":path": `/3/device/${device.token}`,
          authorization: `bearer ${await this.jwt()}`,
          "apns-topic": this.topic,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        });
        let responseBody = "";
        let status = 0;
        request.setEncoding("utf8");
        request.on("response", (headers) => { status = Number(headers[":status"] ?? 0); });
        request.on("data", (chunk) => { responseBody += chunk; });
        request.on("end", () => {
          finish(resolve, { status, body: responseBody });
        });
        request.setTimeout(APNS_REQUEST_TIMEOUT_MS, () => {
          request.destroy(new Error("APNs request timed out"));
        });
        request.on("error", fail);
        request.end(JSON.stringify(payload));
      } catch (error) {
        fail(error);
      }
    });
  }
}

class Store {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.deviceFile = path.join(dataDir, "devices.json");
    this.eventDir = path.join(dataDir, "events");
    this.devices = [];
  }

  async initialize() {
    await mkdir(this.eventDir, { recursive: true });
    try {
      this.devices = JSON.parse(await readFile(this.deviceFile, "utf8"));
      if (!Array.isArray(this.devices)) this.devices = [];
    } catch {
      this.devices = [];
    }
  }

  async persistDevices() {
    const temp = `${this.deviceFile}.tmp`;
    await writeFile(temp, JSON.stringify(this.devices, null, 2), { mode: 0o600 });
    await rename(temp, this.deviceFile);
  }

  async register(device) {
    const record = { ...device, updatedAt: new Date().toISOString() };
    // 같은 기기·공간·플랫폼의 이전 토큰은 정리하고, 다른 플랫폼/기기의 기록은 유지합니다.
    // platform이 없는 기존 기록은 iOS로 간주합니다.
    this.devices = this.devices.filter((item) => !(
      (item.platform ?? "ios") === (record.platform ?? "ios") &&
      item.deviceID === record.deviceID &&
      item.spaceID === record.spaceID &&
      item.token !== record.token
    ));
    const index = this.devices.findIndex((item) =>
      item.token === device.token && item.spaceID === device.spaceID
    );
    if (index >= 0) this.devices[index] = record;
    else this.devices.push(record);
    await this.persistDevices();
  }

  forSpace(spaceID, secretHash, excludingDeviceID) {
    return this.devices.filter((item) =>
      item.spaceID === spaceID &&
      item.secretHash === secretHash &&
      item.deviceID !== excludingDeviceID
    );
  }

  membersForSpace(spaceID, secretHash) {
    const members = new Map();
    for (const device of this.forSpace(spaceID, secretHash, null)) {
      const existing = members.get(device.deviceID);
      if (!existing || String(existing.updatedAt ?? "") <= String(device.updatedAt ?? "")) {
        members.set(device.deviceID, device);
      }
    }
    return [...members.values()].map((device) => ({
      deviceID: device.deviceID,
      name: device.name,
      role: device.role,
    }));
  }

  async removeToken(token) {
    this.devices = this.devices.filter((item) => item.token !== token);
    await this.persistDevices();
  }

  async saveEvent(event) {
    const stored = { event, expiresAt: Date.now() + EVENT_TTL_MS };
    const eventID = String(event.id).toLowerCase();
    await writeFile(path.join(this.eventDir, `${eventID}.json`), JSON.stringify(stored), { mode: 0o600 });
  }

  async readEvent(eventID) {
    const file = path.join(this.eventDir, `${eventID}.json`);
    try {
      const stored = JSON.parse(await readFile(file, "utf8"));
      if (stored.expiresAt < Date.now()) {
        await unlink(file).catch(() => {});
        return null;
      }
      return stored.event;
    } catch {
      return null;
    }
  }
}

function json(response, status, body) {
  const encoded = Buffer.from(JSON.stringify(body));
  response.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": encoded.length,
    "cache-control": "no-store",
  });
  response.end(encoded);
}

function noContent(response) {
  response.writeHead(204, {
    "cache-control": "no-store",
    "content-length": "0",
  });
  response.end();
}

async function readJSON(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) throw Object.assign(new Error("request too large"), { status: 413 });
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    throw Object.assign(new Error("invalid JSON"), { status: 400 });
  }
}

function validEvent(event, pathSpaceID) {
  const kinds = new Set(["quietAlert", "siren", "dingDong", "voiceMessage", "acknowledge"]);
  const validTargetIDs = event?.targetIDs === undefined ||
    (Array.isArray(event.targetIDs) && event.targetIDs.length > 0 &&
      event.targetIDs.length <= 100 && event.targetIDs.every((id) => UUID_PATTERN.test(id)) &&
      new Set(event.targetIDs.map((id) => String(id).toLowerCase())).size === event.targetIDs.length);
  return event && event.version === 1 && UUID_PATTERN.test(event.id ?? "") &&
    String(event.spaceID).toLowerCase() === pathSpaceID && kinds.has(event.kind) &&
    typeof event.senderName === "string" && event.senderName.trim().length > 0 &&
    (!event.senderID || UUID_PATTERN.test(event.senderID)) &&
    (!event.targetID || UUID_PATTERN.test(event.targetID)) && validTargetIDs;
}

export async function createButtonServer(options = {}) {
  const dataDir = options.dataDir ?? process.env.DATA_DIR ?? "/data";
  const store = options.store ?? new Store(dataDir);
  await store.initialize();
  const apns = options.apns ?? new APNsClient({
    keyPath: process.env.APNS_KEY_PATH,
    keyID: process.env.APNS_KEY_ID,
    teamID: process.env.APNS_TEAM_ID,
    topic: process.env.APNS_TOPIC,
  });
  const fcm = options.fcm ?? new FCMClient({
    serviceAccountPath: process.env.FCM_SERVICE_ACCOUNT_PATH ?? process.env.GOOGLE_APPLICATION_CREDENTIALS,
  });

  return createServer(async (request, response) => {
    try {
      const url = new URL(request.url, "http://localhost");
      if (request.method === "GET" && url.pathname === "/health") {
        const fcmConfigured = typeof fcm.configurationStatus === "function"
          ? await fcm.configurationStatus()
          : fcm.isConfigured;
        return json(response, 200, { ok: true, apnsConfigured: apns.isConfigured, fcmConfigured });
      }

      if (request.method === "POST" && url.pathname === "/v1/devices") {
        const body = await readJSON(request);
        const spaceID = String(body.spaceID ?? "").toLowerCase();
        const platform = body.platform === undefined ? "ios" : String(body.platform);
        const isIOS = platform === "ios";
        // Android는 environment가 의미 없으므로 생략을 허용합니다.
        const environment = isIOS ? body.environment : (body.environment ?? "production");
        const tokenValid = isIOS
          ? TOKEN_PATTERN.test(body.token ?? "")
          : FCM_TOKEN_PATTERN.test(body.token ?? "");
        if (!["ios", "android"].includes(platform) || !tokenValid || !UUID_PATTERN.test(spaceID) ||
            !SECRET_PATTERN.test(body.secret ?? "") || !UUID_PATTERN.test(body.deviceID ?? "") ||
            !["sandbox", "production"].includes(environment)) {
          return json(response, 400, { error: "invalid device registration" });
        }
        await store.register({
          token: isIOS ? String(body.token).toLowerCase() : String(body.token),
          platform,
          spaceID,
          secretHash: secretDigest(body.secret),
          deviceID: String(body.deviceID).toLowerCase(),
          name: String(body.name ?? "가족").slice(0, 20),
          role: body.role === "parent" ? "parent" : "child",
          environment,
        });
        return noContent(response);
      }

      const membersMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/members$/i);
      if (request.method === "GET" && membersMatch) {
        const spaceID = membersMatch[1].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        if (!UUID_PATTERN.test(spaceID) || !SECRET_PATTERN.test(secret)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const members = store.membersForSpace(spaceID, secretDigest(secret));
        if (members.length === 0) return json(response, 401, { error: "invalid space credentials" });
        return json(response, 200, { members });
      }

      const callMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/calls$/i);
      if (request.method === "POST" && callMatch) {
        const spaceID = callMatch[1].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        const digest = secretDigest(secret);
        if (!UUID_PATTERN.test(spaceID) || !SECRET_PATTERN.test(secret)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const event = await readJSON(request);
        if (!validEvent(event, spaceID)) {
          return json(response, 400, { error: "invalid call event" });
        }
        let recipients = store.forSpace(spaceID, digest, String(event.senderID ?? "").toLowerCase());
        if (Array.isArray(event.targetIDs) && event.targetIDs.length > 0) {
          const targetIDs = new Set(event.targetIDs.map((id) => String(id).toLowerCase()));
          recipients = recipients.filter((device) => targetIDs.has(device.deviceID));
        } else if (event.targetID) {
          const targetID = String(event.targetID).toLowerCase();
          recipients = recipients.filter((device) => device.deviceID === targetID);
        }
        if (recipients.length === 0) return json(response, 202, { delivered: 0 });
        await store.saveEvent(event);
        const payload = notificationPayload(event);
        const fcmData = fcmDataPayload(event);
        const results = await Promise.allSettled(recipients.map(async (device) => {
          // platform이 없는 기존 기록은 iOS로 간주합니다.
          if ((device.platform ?? "ios") === "android") {
            const result = await fcm.send(device, fcmData);
            if (isPermanentFCMTokenFailure(result)) await store.removeToken(device.token);
            // FCM 오류 본문에는 공급자 진단 정보가 포함될 수 있으므로 서버 로그에
            // 그대로 남기지 않습니다. 상태 코드만 운영 진단에 사용합니다.
            if (result.status !== 200) throw new Error(`FCM request failed with status ${result.status}`);
            return;
          }
          const result = await apns.send(device, payload);
          if (result.status === 410 || (result.status === 400 && /BadDeviceToken|Unregistered/.test(result.body))) {
            await store.removeToken(device.token);
          }
          if (result.status !== 200) throw new Error(`APNs ${result.status}: ${result.body}`);
        }));
        const delivered = results.filter((result) => result.status === "fulfilled").length;
        return json(response, delivered > 0 ? 202 : 502, { delivered, attempted: recipients.length });
      }

      const eventMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/calls\/([0-9a-f-]+)$/i);
      if (request.method === "GET" && eventMatch) {
        const spaceID = eventMatch[1].toLowerCase();
        const eventID = eventMatch[2].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        if (!UUID_PATTERN.test(spaceID) || !UUID_PATTERN.test(eventID) || !SECRET_PATTERN.test(secret)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const event = await store.readEvent(eventID);
        if (!event || String(event.spaceID).toLowerCase() !== spaceID) return json(response, 404, { error: "not found" });
        const authorized = store.forSpace(spaceID, secretDigest(secret), null).length > 0;
        if (!authorized) return json(response, 401, { error: "invalid space credentials" });
        return json(response, 200, event);
      }

      json(response, 404, { error: "not found" });
    } catch (error) {
      console.error(error);
      json(response, error.status ?? 500, { error: error.status ? error.message : "internal server error" });
    }
  });
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const server = await createButtonServer();
  const port = Number(process.env.PORT ?? 8787);
  server.listen(port, "0.0.0.0", () => console.log(`Button server listening on ${port}`));
}

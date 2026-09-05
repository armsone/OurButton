import { createServer } from "node:http";
import { connect } from "node:http2";
import { createHash, createPrivateKey, sign, timingSafeEqual } from "node:crypto";
import { mkdir, readFile, readdir, rename, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { FCMClient, isPermanentFCMTokenFailure } from "./fcm.mjs";
import { createAdminService } from "./admin.mjs";

// Swift Data의 JSON base64 오버헤드까지 포함해 2 MiB 음성 원본을 수용한다.
const MAX_BODY_BYTES = 3_000_000;
const APNS_REQUEST_TIMEOUT_MS = 10_000;
const EVENT_TTL_MS = 10 * 60 * 1000;
const EVENT_MAX_FILES = 1_000;
const MAX_VOICE_BYTES = 2 * 1024 * 1024;
const TOKEN_PATTERN = /^[0-9a-f]{64,256}$/i;
// FCM 등록 토큰은 형식이 문서화되어 있지 않으므로 보수적이되 관대하게 검사합니다.
// 대소문자는 의미가 있으므로 저장 시 원형을 유지합니다.
const FCM_TOKEN_PATTERN = /^[^\s\u0000-\u001f\u007f]{20,4096}$/u;
const SECRET_PATTERN = /^[0-9a-f]{32}$/i;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const FAMILY_ROLES = new Set(["parent", "child", "general"]);

export function secretDigest(secret) {
  return createHash("sha256").update(secret, "utf8").digest("hex");
}

export function secretsMatch(secret, digest) {
  if (!SECRET_PATTERN.test(secret ?? "") || !/^[0-9a-f]{64}$/i.test(digest ?? "")) return false;
  return timingSafeEqual(Buffer.from(secretDigest(secret), "hex"), Buffer.from(digest, "hex"));
}

function canonicalJSONString(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJSONString).join(",")}]`;
  if (value && typeof value === "object") {
    return `{${Object.keys(value).sort().map((key) =>
      `${JSON.stringify(key)}:${canonicalJSONString(value[key])}`
    ).join(",")}}`;
  }
  return JSON.stringify(value);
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
      senderRole: event.senderRole,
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
    ...(event.senderRole ? { senderRole: String(event.senderRole) } : {}),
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
    this.membershipFile = path.join(dataDir, "memberships.json");
    this.eventDir = path.join(dataDir, "events");
    this.devices = [];
    this.memberships = [];
    this.membershipMutation = Promise.resolve();
    this.eventMutations = new Map();
    this.eventsSinceCleanup = 0;
    this.eventCount = 0;
  }

  async initialize() {
    await mkdir(this.eventDir, { recursive: true });
    this.devices = await this.readList(this.deviceFile);
    const storedMemberships = await this.readList(this.membershipFile);
    const normalizedMemberships = new Map();
    let migrated = false;
    for (const item of storedMemberships) {
      if (!item || !UUID_PATTERN.test(item.spaceID ?? "") ||
          !/^[0-9a-f]{64}$/i.test(item.secretHash ?? "") ||
          !UUID_PATTERN.test(item.deviceID ?? "")) {
        throw new Error("memberships.json contains an invalid membership");
      }
      const normalized = {
        ...item,
        spaceID: String(item.spaceID).toLowerCase(),
        deviceID: String(item.deviceID).toLowerCase(),
        role: FAMILY_ROLES.has(item.role) ? item.role : "child",
        notificationsMuted: Boolean(item.notificationsMuted),
      };
      const key = `${normalized.spaceID}:${normalized.secretHash}:${normalized.deviceID}`;
      const existing = normalizedMemberships.get(key);
      if (!existing || String(existing.updatedAt ?? "") <= String(normalized.updatedAt ?? "")) {
        normalizedMemberships.set(key, normalized);
      }
      if (normalized.role !== item.role || normalized.notificationsMuted !== item.notificationsMuted ||
          normalized.spaceID !== item.spaceID || normalized.deviceID !== item.deviceID || existing) {
        migrated = true;
      }
    }
    this.memberships = [...normalizedMemberships.values()];
    // 기존 설치는 푸시 행이 곧 구성원 행이었습니다. 최초 실행 때 독립 구성원으로
    // 승격합니다. 이미 독립 구성원이 있으면 오래된 푸시 행으로 최신 이름·역할·mute를
    // 덮어쓰지 않고, 누락된 기기만 가져옵니다.
    for (const device of this.devices) {
      const spaceID = String(device.spaceID ?? "").toLowerCase();
      const deviceID = String(device.deviceID ?? "").toLowerCase();
      if (!this.hasMembership(spaceID, device.secretHash, deviceID)) {
        migrated = this.upsertMembership({ ...device, spaceID, deviceID }) || migrated;
      }
    }
    if (migrated) await this.persistMemberships();
    await this.cleanupEvents();
  }

  async readList(file) {
    try {
      const value = JSON.parse(await readFile(file, "utf8"));
      if (!Array.isArray(value)) throw new Error(`${path.basename(file)} must contain an array`);
      return value;
    } catch (error) {
      if (error?.code === "ENOENT") return [];
      throw error;
    }
  }

  async persistDevices() {
    const temp = `${this.deviceFile}.tmp`;
    await writeFile(temp, JSON.stringify(this.devices, null, 2), { mode: 0o600 });
    await rename(temp, this.deviceFile);
  }

  async persistMemberships() {
    const temp = `${this.membershipFile}.tmp`;
    await writeFile(temp, JSON.stringify(this.memberships, null, 2), { mode: 0o600 });
    await rename(temp, this.membershipFile);
  }

  upsertMembership(record) {
    const index = this.memberships.findIndex((item) =>
      item.spaceID === record.spaceID &&
      item.secretHash === record.secretHash &&
      item.deviceID === record.deviceID
    );
    const existing = index >= 0 ? this.memberships[index] : null;
    const membership = {
      spaceID: record.spaceID,
      secretHash: record.secretHash,
      deviceID: record.deviceID,
      name: record.name ?? existing?.name ?? "가족",
      role: FAMILY_ROLES.has(record.role)
        ? record.role
        : (FAMILY_ROLES.has(existing?.role) ? existing.role : "child"),
      notificationsMuted: typeof record.notificationsMuted === "boolean"
        ? record.notificationsMuted
        : Boolean(existing?.notificationsMuted),
      updatedAt: record.updatedAt ?? new Date().toISOString(),
    };
    if (index >= 0) {
      if (existing.name === membership.name && existing.role === membership.role &&
          Boolean(existing.notificationsMuted) === membership.notificationsMuted) return false;
      this.memberships[index] = membership;
    } else {
      this.memberships.push(membership);
    }
    return true;
  }

  async register(device) {
    const run = async () => {
      const record = { ...device, updatedAt: new Date().toISOString() };
      const membershipChanged = this.upsertMembership(record);
      if (membershipChanged) await this.persistMemberships();
      const membership = this.memberships.find((item) =>
        item.spaceID === record.spaceID && item.secretHash === record.secretHash &&
        item.deviceID === record.deviceID
      );
      record.name = membership?.name ?? record.name;
      record.role = membership?.role ?? record.role;

      // 토큰을 생략하거나 빈 문자열로 보낸 구성원 동기화는 기존 푸시 토큰을
      // 지우지 않습니다. 토큰이 있을 때만 해당 플랫폼의 푸시 행을 갱신합니다.
      if (record.token) {
        this.devices = this.devices.filter((item) => !(
          (item.platform ?? "ios") === (record.platform ?? "ios") &&
          item.deviceID === record.deviceID &&
          item.spaceID === record.spaceID &&
          item.token !== record.token
        ));
        const index = this.devices.findIndex((item) =>
          item.token === record.token && item.spaceID === record.spaceID
        );
        if (index >= 0) this.devices[index] = record;
        else this.devices.push(record);
        await this.persistDevices();
      }
    };
    const pending = this.membershipMutation.then(run, run);
    this.membershipMutation = pending.catch(() => {});
    return pending;
  }

  forSpace(spaceID, secretHash, excludingDeviceID) {
    return this.devices.filter((item) =>
      item.spaceID === spaceID &&
      item.secretHash === secretHash &&
      item.deviceID !== excludingDeviceID
    );
  }

  membersForSpace(spaceID, secretHash) {
    return this.memberships.filter((item) =>
      item.spaceID === spaceID && item.secretHash === secretHash
    ).sort((left, right) => left.deviceID < right.deviceID ? -1 : left.deviceID > right.deviceID ? 1 : 0)
      .map((member) => ({
        deviceID: member.deviceID,
        name: member.name,
        role: member.role,
        notificationsMuted: Boolean(member.notificationsMuted),
      }));
  }

  hasSpace(spaceID, secretHash) {
    return this.memberships.some((item) =>
      item.spaceID === spaceID && item.secretHash === secretHash
    );
  }

  hasMembership(spaceID, secretHash, deviceID) {
    return this.memberships.some((item) =>
      item.spaceID === spaceID && item.secretHash === secretHash && item.deviceID === deviceID
    );
  }

  callMembers(spaceID, secretHash, event) {
    let members = this.memberships.filter((item) =>
      item.spaceID === spaceID && item.secretHash === secretHash &&
      item.deviceID !== String(event.senderID ?? "").toLowerCase()
    );
    if (Array.isArray(event.targetIDs) && event.targetIDs.length > 0) {
      const targetIDs = new Set(event.targetIDs.map((id) => String(id).toLowerCase()));
      members = members.filter((member) => targetIDs.has(member.deviceID));
    } else if (event.targetID) {
      const targetID = String(event.targetID).toLowerCase();
      members = members.filter((member) => member.deviceID === targetID);
    }
    return members;
  }

  async removeToken(token) {
    const run = async () => {
      this.devices = this.devices.filter((item) => item.token !== token);
      await this.persistDevices();
    };
    const pending = this.membershipMutation.then(run, run);
    this.membershipMutation = pending.catch(() => {});
    return pending;
  }

  eventHash(event) {
    return createHash("sha256").update(canonicalJSONString(event)).digest("hex");
  }

  async mutateEvent(eventID, operation) {
    const previous = this.eventMutations.get(eventID) ?? Promise.resolve();
    const mutation = previous.then(operation);
    const guarded = mutation.catch(() => {});
    this.eventMutations.set(eventID, guarded);
    try {
      return await mutation;
    } finally {
      if (this.eventMutations.get(eventID) === guarded) this.eventMutations.delete(eventID);
    }
  }

  async writeStoredEvent(eventID, stored) {
    const file = path.join(this.eventDir, `${eventID}.json`);
    const temp = `${file}.${process.pid}.tmp`;
    await writeFile(temp, JSON.stringify(stored), { mode: 0o600 });
    await rename(temp, file);
  }

  async saveEvent(event, recipientIDs) {
    const eventID = String(event.id).toLowerCase();
    const normalizedRecipients = [...new Set(recipientIDs.map((id) => String(id).toLowerCase()))].sort();
    return this.mutateEvent(eventID, async () => {
      const existing = await this.readStoredEvent(eventID);
      const eventHash = this.eventHash(event);
      if (existing) {
        const existingHash = existing.eventHash ?? this.eventHash(existing.event);
        if (existingHash !== eventHash) {
          throw Object.assign(new Error("event ID already has a different payload"), { status: 409 });
        }
        if (!Array.isArray(existing.recipientIDs)) {
          existing.recipientIDs = normalizedRecipients;
          existing.ackedDeviceIDs = [];
          existing.storedAt = existing.storedAt ?? (existing.expiresAt - EVENT_TTL_MS);
          await this.writeStoredEvent(eventID, existing);
        }
        return {
          created: false,
          event: existing.event,
          recipientIDs: existing.recipientIDs,
          ackedDeviceIDs: existing.ackedDeviceIDs ?? [],
        };
      }
      const storedAt = Date.now();
      const stored = {
        event,
        eventHash,
        recipientIDs: normalizedRecipients,
        ackedDeviceIDs: [],
        storedAt,
        expiresAt: storedAt + EVENT_TTL_MS,
      };
      await this.writeStoredEvent(eventID, stored);
      this.eventsSinceCleanup += 1;
      this.eventCount += 1;
      if (this.eventsSinceCleanup >= 32 || this.eventCount > EVENT_MAX_FILES) {
        this.eventsSinceCleanup = 0;
        await this.cleanupEvents();
      }
      return { created: true, event, recipientIDs: normalizedRecipients, ackedDeviceIDs: [] };
    });
  }

  async readStoredEvent(eventID) {
    const file = path.join(this.eventDir, `${eventID}.json`);
    try {
      const stored = JSON.parse(await readFile(file, "utf8"));
      if (!stored?.event || !Number.isFinite(stored.expiresAt)) throw new Error("invalid stored event");
      if (stored.expiresAt < Date.now()) {
        await unlink(file).catch(() => {});
        return null;
      }
      return stored;
    } catch (error) {
      if (error?.code === "ENOENT") return null;
      throw error;
    }
  }

  async readEvent(eventID) {
    return (await this.readStoredEvent(eventID))?.event ?? null;
  }

  async pendingEvents(spaceID, deviceID, cursor) {
    const files = (await readdir(this.eventDir, { withFileTypes: true }))
      .filter((entry) => entry.isFile() && /^[0-9a-f-]+\.json$/i.test(entry.name));
    const pending = [];
    for (const entry of files) {
      const eventID = entry.name.slice(0, -5).toLowerCase();
      const stored = await this.readStoredEvent(eventID);
      if (!stored || String(stored.event.spaceID).toLowerCase() !== spaceID ||
          !Array.isArray(stored.recipientIDs) || !stored.recipientIDs.includes(deviceID) ||
          (stored.ackedDeviceIDs ?? []).includes(deviceID)) continue;
      pending.push({
        event: stored.event,
        storedAt: stored.storedAt ?? (stored.expiresAt - EVENT_TTL_MS),
        eventID,
      });
    }
    pending.sort((left, right) => left.storedAt - right.storedAt || left.eventID.localeCompare(right.eventID));
    const page = pending.slice(0, 100);
    const nextCursor = page.length > 0
      ? `${page.at(-1).storedAt}:${page.at(-1).eventID}`
      : cursor;
    return { events: page.map((item) => item.event), cursor: nextCursor, hasMore: pending.length > page.length };
  }

  async acknowledgeEvent(spaceID, eventID, deviceID) {
    return this.mutateEvent(eventID, async () => {
      const stored = await this.readStoredEvent(eventID);
      if (!stored || String(stored.event.spaceID).toLowerCase() !== spaceID ||
          !Array.isArray(stored.recipientIDs) || !stored.recipientIDs.includes(deviceID)) {
        throw Object.assign(new Error("event not found for device"), { status: 404 });
      }
      const acknowledged = new Set(stored.ackedDeviceIDs ?? []);
      if (acknowledged.has(deviceID)) return false;
      acknowledged.add(deviceID);
      stored.ackedDeviceIDs = [...acknowledged].sort();
      await this.writeStoredEvent(eventID, stored);
      return true;
    });
  }

  async cleanupEvents() {
    const files = (await readdir(this.eventDir, { withFileTypes: true }))
      .filter((entry) => entry.isFile() && /^[0-9a-f-]+\.json$/i.test(entry.name));
    const retained = [];
    for (const entry of files) {
      const file = path.join(this.eventDir, entry.name);
      try {
        const stored = JSON.parse(await readFile(file, "utf8"));
        if (!Number.isFinite(stored.expiresAt) || stored.expiresAt < Date.now()) {
          await unlink(file).catch(() => {});
        } else {
          retained.push({ file, expiresAt: stored.expiresAt });
        }
      } catch {
        // 손상된 이벤트를 정상 404로 숨기지 않고 initialize/save 호출을 실패시킵니다.
        throw new Error(`invalid stored event: ${entry.name}`);
      }
    }
    retained.sort((left, right) => left.expiresAt - right.expiresAt);
    const overflow = Math.max(0, retained.length - EVENT_MAX_FILES);
    for (const item of retained.slice(0, overflow)) {
      await unlink(item.file).catch(() => {});
    }
    this.eventCount = retained.length - overflow;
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
  const validVoice = event?.kind !== "voiceMessage" || (() => {
    if (typeof event.voiceData !== "string" || event.voiceData.length === 0 || event.voiceData.length % 4 !== 0 ||
        !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(event.voiceData)) return false;
    const decoded = Buffer.from(event.voiceData, "base64");
    return decoded.length > 0 && decoded.length <= MAX_VOICE_BYTES && decoded.toString("base64") === event.voiceData;
  })();
  return event && event.version === 1 && UUID_PATTERN.test(event.id ?? "") &&
    String(event.spaceID).toLowerCase() === pathSpaceID && kinds.has(event.kind) &&
    typeof event.senderName === "string" && event.senderName.trim().length > 0 &&
    (!event.senderID || UUID_PATTERN.test(event.senderID)) &&
    (event.senderRole === undefined || event.senderRole === null || FAMILY_ROLES.has(event.senderRole)) &&
    (!event.targetID || UUID_PATTERN.test(event.targetID)) && validTargetIDs && validVoice;
}

export async function createButtonServer(options = {}) {
  const dataDir = options.dataDir ?? process.env.DATA_DIR ?? "/data";
  const store = options.store ?? new Store(dataDir);
  await store.initialize();
  const admin = await createAdminService({ dataDir, store });
  const apns = options.apns ?? new APNsClient({
    keyPath: process.env.APNS_KEY_PATH,
    keyID: process.env.APNS_KEY_ID,
    teamID: process.env.APNS_TEAM_ID,
    topic: process.env.APNS_TOPIC,
  });
  // 개발 키를 보존하면서 TestFlight/App Store용 제공자 키를 별도로 사용합니다.
  let productionAPNs = apns;
  if (!options.apns) {
    let productionConfiguration;
    try {
      productionConfiguration = JSON.parse(await readFile(path.join(dataDir, "apns-production.json"), "utf8"));
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
    if (productionConfiguration) {
      if (!/^[A-Z0-9]{10}$/.test(productionConfiguration.keyID ?? "")) {
        throw new Error("Invalid production APNs key identifier");
      }
      productionAPNs = new APNsClient({
        keyPath: path.join(dataDir, "apns-production.p8"),
        keyID: productionConfiguration.keyID,
        teamID: process.env.APNS_TEAM_ID,
        topic: process.env.APNS_TOPIC,
      });
    }
  }
  const fcm = options.fcm ?? new FCMClient({
    serviceAccountPath: process.env.FCM_SERVICE_ACCOUNT_PATH ?? process.env.GOOGLE_APPLICATION_CREDENTIALS,
  });

  return createServer(async (request, response) => {
    try {
      const url = new URL(request.url, "http://localhost");
      if (await admin.handle(request, response, url, readJSON, json, noContent)) return;
      const managedSpace = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\//i);
      if (managedSpace) {
        admin.assertSpaceAccess(managedSpace[1].toLowerCase(), String(request.headers["x-space-secret"] ?? ""));
      }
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
        const tokenAbsent = body.token === undefined || body.token === null ||
          (typeof body.token === "string" && body.token.trim().length === 0);
        const suppliedToken = tokenAbsent ? null : body.token;
        const hasMuteUpdate = body.notificationsMuted !== undefined;
        const roleValid = body.role === undefined || FAMILY_ROLES.has(body.role);
        // Android는 environment가 의미 없으므로 생략을 허용합니다.
        const environment = body.environment ?? "production";
        const tokenValid = tokenAbsent || (typeof suppliedToken === "string" && (isIOS
          ? TOKEN_PATTERN.test(suppliedToken)
          : FCM_TOKEN_PATTERN.test(suppliedToken)));
        if (!["ios", "android"].includes(platform) || !tokenValid || !UUID_PATTERN.test(spaceID) ||
            !SECRET_PATTERN.test(body.secret ?? "") || !UUID_PATTERN.test(body.deviceID ?? "") ||
            !["sandbox", "production"].includes(environment) ||
            (hasMuteUpdate && typeof body.notificationsMuted !== "boolean") || !roleValid) {
          return json(response, 400, { error: "invalid device registration" });
        }
        const secretHash = secretDigest(body.secret);
        const deviceID = String(body.deviceID).toLowerCase();
        // 알림 상태 변경은 이미 해당 공간에 등록된 자기 구성원 행에만 허용합니다.
        // 최초 구성원 upsert는 notificationsMuted를 생략하며 기본값은 false입니다.
        if (hasMuteUpdate && !store.hasMembership(spaceID, secretHash, deviceID)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        await admin.register(body, () => store.register({
          token: suppliedToken === null ? null : (isIOS ? suppliedToken.toLowerCase() : suppliedToken),
          platform,
          spaceID,
          secretHash,
          deviceID,
          name: hasMuteUpdate && body.name === undefined
            ? undefined
            : String(body.name ?? "가족").slice(0, 20),
          role: hasMuteUpdate && body.role === undefined
            ? undefined
            : (body.role ?? "child"),
          ...(hasMuteUpdate ? { notificationsMuted: body.notificationsMuted } : {}),
          environment,
        }));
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
        return json(response, 200, admin.memberResponse(spaceID, members));
      }

      const callMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/calls$/i);
      if (request.method === "POST" && callMatch) {
        const spaceID = callMatch[1].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        const digest = secretDigest(secret);
        if (!UUID_PATTERN.test(spaceID) || !SECRET_PATTERN.test(secret)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        if (!store.hasSpace(spaceID, digest)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const event = await readJSON(request);
        if (!validEvent(event, spaceID)) {
          return json(response, 400, { error: "invalid call event" });
        }
        const addressedMembers = store.callMembers(spaceID, digest, event);
        if (addressedMembers.length === 0) {
          return json(response, 404, { error: "no addressed family members", code: "recipient_not_found" });
        }
        const saved = await store.saveEvent(event, addressedMembers.map((member) => member.deviceID));
        const savedRecipientIDs = new Set(saved.recipientIDs);
        const acknowledgedIDs = new Set(saved.ackedDeviceIDs);
        const callMembers = addressedMembers.filter((member) =>
          savedRecipientIDs.has(member.deviceID) && !acknowledgedIDs.has(member.deviceID)
        );
        if (callMembers.length === 0 && acknowledgedIDs.size > 0) {
          return json(response, 200, {
            delivered: 0,
            attempted: 0,
            queued: false,
            deliveryState: "acknowledged",
            acknowledgedRecipients: acknowledgedIDs.size,
            duplicate: true,
          });
        }
        const mutedMembers = callMembers.filter((member) => Boolean(member.notificationsMuted));
        const activeMemberIDs = new Set(callMembers
          .filter((member) => !member.notificationsMuted)
          .map((member) => member.deviceID));
        const recipients = store.forSpace(
          spaceID,
          digest,
          String(event.senderID ?? "").toLowerCase()
        ).filter((device) => activeMemberIDs.has(device.deviceID));
        if (recipients.length === 0) {
          return json(response, 202, {
            delivered: 0,
            attempted: 0,
            queued: true,
            deliveryState: "queued",
            queuedRecipients: callMembers.length,
            ...(saved.created ? {} : { duplicate: true }),
            ...(mutedMembers.length > 0 ? { muted: mutedMembers.length } : {}),
          });
        }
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
          const provider = device.environment === "production" ? productionAPNs : apns;
          const result = await provider.send(device, payload);
          if (result.status === 410 || (result.status === 400 && /BadDeviceToken|Unregistered/.test(result.body))) {
            await store.removeToken(device.token);
          }
          if (result.status !== 200) throw new Error(`APNs ${result.status}: ${result.body}`);
        }));
        const delivered = results.filter((result) => result.status === "fulfilled").length;
        const failed = recipients.length - delivered;
        const reachableMemberIDs = new Set(recipients.map((device) => device.deviceID));
        const unreachable = [...activeMemberIDs]
          .filter((deviceID) => !reachableMemberIDs.has(deviceID)).length;
        return json(response, 202, {
          delivered,
          attempted: recipients.length,
          queued: true,
          deliveryState: "queued",
          queuedRecipients: callMembers.length,
          ...(failed > 0 ? { pushFailed: failed } : {}),
          ...(unreachable > 0 ? { unreachable } : {}),
          ...(saved.created ? {} : { duplicate: true }),
          ...(mutedMembers.length > 0 ? { muted: mutedMembers.length } : {}),
        });
      }

      const eventsMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/events$/i);
      if (request.method === "GET" && eventsMatch) {
        const spaceID = eventsMatch[1].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        const deviceID = String(url.searchParams.get("deviceID") ?? "").toLowerCase();
        const cursor = url.searchParams.get("cursor");
        if (!UUID_PATTERN.test(spaceID) || !SECRET_PATTERN.test(secret) ||
            !UUID_PATTERN.test(deviceID) ||
            (cursor !== null && !/^\d{1,16}:[0-9a-f-]{36}$/i.test(cursor))) {
          return json(response, 400, { error: "invalid event inbox request" });
        }
        const digest = secretDigest(secret);
        if (!store.hasMembership(spaceID, digest, deviceID)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        return json(response, 200, await store.pendingEvents(spaceID, deviceID, cursor));
      }

      const ackMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/events\/([0-9a-f-]+)\/ack$/i);
      if (request.method === "POST" && ackMatch) {
        const spaceID = ackMatch[1].toLowerCase();
        const eventID = ackMatch[2].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        const body = await readJSON(request);
        const deviceID = String(body.deviceID ?? "").toLowerCase();
        if (!UUID_PATTERN.test(spaceID) || !UUID_PATTERN.test(eventID) ||
            !SECRET_PATTERN.test(secret) || !UUID_PATTERN.test(deviceID)) {
          return json(response, 400, { error: "invalid event acknowledgement" });
        }
        const digest = secretDigest(secret);
        if (!store.hasMembership(spaceID, digest, deviceID)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const acknowledged = await store.acknowledgeEvent(spaceID, eventID, deviceID);
        return json(response, 200, { acknowledged: true, duplicate: !acknowledged });
      }

      const eventMatch = url.pathname.match(/^\/v1\/spaces\/([0-9a-f-]+)\/calls\/([0-9a-f-]+)$/i);
      if (request.method === "GET" && eventMatch) {
        const spaceID = eventMatch[1].toLowerCase();
        const eventID = eventMatch[2].toLowerCase();
        const secret = String(request.headers["x-space-secret"] ?? "");
        if (!UUID_PATTERN.test(spaceID) || !UUID_PATTERN.test(eventID) || !SECRET_PATTERN.test(secret)) {
          return json(response, 401, { error: "invalid space credentials" });
        }
        const authorized = store.hasSpace(spaceID, secretDigest(secret));
        if (!authorized) return json(response, 401, { error: "invalid space credentials" });
        const event = await store.readEvent(eventID);
        if (!event || String(event.spaceID).toLowerCase() !== spaceID) return json(response, 404, { error: "not found" });
        return json(response, 200, event);
      }

      json(response, 404, { error: "not found" });
    } catch (error) {
      if (!error.status || error.status >= 500) console.error(error);
      json(response, error.status ?? 500, { error: error.status ? error.message : "internal server error" });
    }
  });
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const server = await createButtonServer();
  const port = Number(process.env.PORT ?? 8787);
  server.listen(port, "0.0.0.0", () => console.log(`Button server listening on ${port}`));
}

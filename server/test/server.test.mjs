import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, writeFile } from "node:fs/promises";
import { generateKeyPairSync } from "node:crypto";
import { tmpdir } from "node:os";
import path from "node:path";
import { createButtonServer, fcmDataPayload, notificationPayload, secretDigest, secretsMatch } from "../src/server.mjs";
import { FCMClient, isPermanentFCMTokenFailure } from "../src/fcm.mjs";

const SPACE_ID = "58f75b02-0e62-43db-bcd5-6e6f78396f8f";
const SECRET = "0123456789abcdef0123456789abcdef";
const ANDROID_TOKEN = "cXyZ:APA91b-MiXeD_CaSe.Token-1234567890AbCdEf";

function fakePush(pushes, response = { status: 200, body: "" }) {
  return {
    isConfigured: true,
    async send(device, payload) {
      pushes.push({ device, payload });
      return typeof response === "function" ? response(device) : response;
    },
  };
}

async function startServer(context, options) {
  const dataDir = options.dataDir ?? await mkdtemp(path.join(tmpdir(), "button-mixed-test-"));
  const server = await createButtonServer({ ...options, dataDir });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  context.after(() => server.close());
  return { origin: `http://127.0.0.1:${server.address().port}`, dataDir };
}

async function registerDevice(origin, fields) {
  return fetch(`${origin}/v1/devices`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      spaceID: SPACE_ID, secret: SECRET, name: "가족", role: "child",
      ...fields,
    }),
  });
}

async function sendCall(origin, overrides = {}) {
  const event = {
    version: 1,
    id: "2f3262c5-b9c7-4ca2-9569-d02978a78345",
    kind: "dingDong",
    spaceID: SPACE_ID,
    senderName: "아빠",
    senderID: "d12ff8b9-1f83-4998-8566-fc9e73f6e531",
    senderRole: "parent",
    sentAt: new Date().toISOString(),
    ...overrides,
  };
  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": SECRET },
    body: JSON.stringify(event),
  });
  return { event, response };
}

test("space secret digest comparison", () => {
  const secret = "0123456789abcdef0123456789abcdef";
  const digest = secretDigest(secret);
  assert.equal(digest.length, 64);
  assert.equal(secretsMatch(secret, digest), true);
  assert.equal(secretsMatch("ffffffffffffffffffffffffffffffff", digest), false);
});

test("quiet notification has no sound", () => {
  const payload = notificationPayload({
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "quietAlert",
    spaceID: "58f75b02-0e62-43db-bcd5-6e6f78396f8f",
    senderName: "가족",
  });
  assert.equal(payload.aps.sound, undefined);
  assert.equal(payload.button.kind, "quietAlert");
});

test("ding notification uses bundled three-ding sound", () => {
  const payload = notificationPayload({
    id: "2f3262c5-b9c7-4ca2-9569-d02978a78345",
    kind: "dingDong",
    spaceID: "58f75b02-0e62-43db-bcd5-6e6f78396f8f",
    senderName: "가족",
  });
  assert.equal(payload.aps.sound, "dingdong3.wav");
});

test("siren notification uses bundled siren sound", () => {
  const payload = notificationPayload({
    id: "2f3262c5-b9c7-4ca2-9569-d02978a78345",
    kind: "siren",
    spaceID: "58f75b02-0e62-43db-bcd5-6e6f78396f8f",
    senderName: "가족",
  });
  assert.equal(payload.aps.sound, "siren.wav");
  assert.equal(payload.aps.alert.body, "긴급 사이렌 호출이 왔어요.");
  assert.equal(payload.button.kind, "siren");
});

test("siren call is accepted and pushed to another device", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  const registration = await registerDevice(origin, {
    token: "a".repeat(64),
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    environment: "sandbox",
  });
  assert.equal(registration.status, 204);

  const { response } = await sendCall(origin, { kind: "siren", senderRole: "child" });
  assert.equal(response.status, 202);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].payload.button.kind, "siren");
  assert.equal(pushes[0].payload.aps.sound, "siren.wav");
});

test("child voice call is accepted and pushed", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64),
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    environment: "sandbox",
  })).status, 204);

  const { response } = await sendCall(origin, {
    kind: "voiceMessage",
    senderRole: "child",
    voiceData: Buffer.from("voice").toString("base64"),
  });
  assert.equal(response.status, 202);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].payload.button.kind, "voiceMessage");
});

test("one push token can stay registered in separate rooms", async (context) => {
  const { origin, dataDir } = await startServer(context, { apns: fakePush([]) });
  const token = "a".repeat(64);
  const deviceID = "086b7a17-9347-4b3d-b338-22031e236081";
  assert.equal((await registerDevice(origin, { token, deviceID, environment: "sandbox" })).status, 204);
  assert.equal((await registerDevice(origin, {
    token, deviceID, environment: "sandbox",
    spaceID: "f072c0e1-3633-4b2d-bec6-747e4111713d",
    secret: "abcdef0123456789abcdef0123456789",
  })).status, 204);

  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  assert.equal(devices.length, 2);
  assert.deepEqual(new Set(devices.map((device) => device.spaceID)), new Set([
    SPACE_ID, "f072c0e1-3633-4b2d-bec6-747e4111713d",
  ]));
});

test("targeted call pushes only the selected device", async (context) => {
  const dataDir = await mkdtemp(path.join(tmpdir(), "button-target-test-"));
  const pushes = [];
  const apns = {
    isConfigured: true,
    async send(device, payload) {
      pushes.push({ device, payload });
      return { status: 200, body: "" };
    },
  };
  const server = await createButtonServer({ dataDir, apns });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  context.after(() => server.close());
  const origin = `http://127.0.0.1:${server.address().port}`;
  const spaceID = "58f75b02-0e62-43db-bcd5-6e6f78396f8f";
  const secret = "0123456789abcdef0123456789abcdef";
  const selectedID = "086b7a17-9347-4b3d-b338-22031e236081";

  for (const [token, deviceID] of [
    ["a".repeat(64), selectedID],
    ["b".repeat(64), "9c8ddbc8-ca99-4d94-9d34-b059833f66b1"],
  ]) {
    const registration = await fetch(`${origin}/v1/devices`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        token, spaceID, secret, deviceID,
        name: "가족", role: "child", environment: "sandbox",
      }),
    });
    assert.equal(registration.status, 204);
  }

  const event = {
    version: 1,
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "dingDong",
    spaceID,
    senderName: "아빠",
    senderID: "d12ff8b9-1f83-4998-8566-fc9e73f6e531",
    senderRole: "parent",
    targetID: selectedID.toUpperCase(),
    sentAt: new Date().toISOString(),
  };
  const sent = await fetch(`${origin}/v1/spaces/${spaceID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": secret },
    body: JSON.stringify(event),
  });

  assert.equal(sent.status, 202);
  assert.deepEqual(await sent.json(), { delivered: 1, attempted: 1 });
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].device.deviceID, selectedID);
  assert.equal(pushes[0].payload.button.targetID, event.targetID);
});

test("multi-targeted call pushes only the selected devices", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  const selectedIDs = [
    "086b7a17-9347-4b3d-b338-22031e236081",
    "9c8ddbc8-ca99-4d94-9d34-b059833f66b1",
  ];
  const unselectedID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  for (const [index, deviceID] of [...selectedIDs, unselectedID].entries()) {
    assert.equal((await registerDevice(origin, {
      token: String(index + 1).repeat(64), deviceID, environment: "sandbox",
    })).status, 204);
  }

  const event = {
    version: 1,
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "dingDong",
    spaceID: SPACE_ID,
    senderName: "아빠",
    senderID: "aaaaaaaa-1f83-4998-8566-fc9e73f6e531",
    targetID: "00000000-0000-4000-8000-000000000000",
    targetIDs: selectedIDs.map((id) => id.toUpperCase()),
    sentAt: new Date().toISOString(),
  };
  const { response: sent } = await sendCall(origin, event);

  assert.equal(sent.status, 202);
  assert.deepEqual(new Set(pushes.map(({ device }) => device.deviceID)), new Set(selectedIDs));
  assert.equal(pushes.length, 2);
});

test("member directory returns every registered recipient without push credentials", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]) });
  const members = [
    ["a".repeat(64), "086b7a17-9347-4b3d-b338-22031e236081", "엄마", "parent"],
    ["b".repeat(64), "9c8ddbc8-ca99-4d94-9d34-b059833f66b1", "첫째", "child"],
  ];
  for (const [token, deviceID, name, role] of members) {
    const registration = await registerDevice(origin, {
      token, deviceID, name, role, environment: "sandbox",
    });
    assert.equal(registration.status, 204);
  }

  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.deepEqual(body.members, [
    { deviceID: members[0][1], name: "엄마", role: "parent" },
    { deviceID: members[1][1], name: "첫째", role: "child" },
  ]);
  assert.equal(JSON.stringify(body).includes(members[0][0]), false);
  assert.equal(JSON.stringify(body).includes(secretDigest(SECRET)), false);
});

test("member directory rejects a wrong space secret and deduplicates device records", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]) });
  const deviceID = "086b7a17-9347-4b3d-b338-22031e236081";
  let registration = await registerDevice(origin, {
    token: "a".repeat(64), deviceID, name: "이전 이름", environment: "sandbox",
  });
  assert.equal(registration.status, 204);
  registration = await registerDevice(origin, {
    token: ANDROID_TOKEN, deviceID, name: "새 이름", platform: "android",
  });
  assert.equal(registration.status, 204);

  const unauthorized = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": "f".repeat(32) },
  });
  assert.equal(unauthorized.status, 401);

  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.deepEqual(await response.json(), {
    members: [{ deviceID, name: "새 이름", role: "child" }],
  });
});

test("register, send, and fetch a family call", async (context) => {
  const dataDir = await mkdtemp(path.join(tmpdir(), "button-server-test-"));
  const pushes = [];
  const apns = {
    isConfigured: true,
    async send(device, payload) {
      pushes.push({ device, payload });
      return { status: 200, body: "" };
    },
  };
  const server = await createButtonServer({ dataDir, apns });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  context.after(() => server.close());
  const address = server.address();
  const origin = `http://127.0.0.1:${address.port}`;
  const spaceID = "58f75b02-0e62-43db-bcd5-6e6f78396f8f";
  const secret = "0123456789abcdef0123456789abcdef";
  const receiverID = "086b7a17-9347-4b3d-b338-22031e236081";

  const registration = await fetch(`${origin}/v1/devices`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      token: "a".repeat(64), spaceID, secret, deviceID: receiverID,
      name: "받는 가족", role: "child", environment: "sandbox",
    }),
  });
  assert.equal(registration.status, 204);

  const event = {
    version: 1,
    // Swift UUID Codable uses uppercase hexadecimal. Linux filenames are
    // case-sensitive, so this guards the save/fetch normalization path.
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "dingDong",
    spaceID,
    senderName: "부르는 가족",
    senderID: "d12ff8b9-1f83-4998-8566-fc9e73f6e531",
    senderRole: "parent",
    sentAt: new Date().toISOString(),
  };
  const sent = await fetch(`${origin}/v1/spaces/${spaceID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": secret },
    body: JSON.stringify(event),
  });
  assert.equal(sent.status, 202);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].payload.button.eventID, event.id);

  const fetched = await fetch(`${origin}/v1/spaces/${spaceID}/calls/${event.id}`, {
    headers: { "x-space-secret": secret },
  });
  assert.equal(fetched.status, 200);
  assert.deepEqual(await fetched.json(), event);
});

test("fcm data payload carries routing metadata only", () => {
  const data = fcmDataPayload({
    version: 1,
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "voiceMessage",
    spaceID: SPACE_ID,
    senderName: "아빠",
    senderID: "d12ff8b9-1f83-4998-8566-fc9e73f6e531",
  });
  assert.deepEqual(data, {
    version: "1",
    eventID: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    spaceID: SPACE_ID,
    kind: "voiceMessage",
  });
});

test("permanent fcm token failures are narrowly detected", () => {
  assert.equal(isPermanentFCMTokenFailure({ status: 404, body: '{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}' }), true);
  assert.equal(isPermanentFCMTokenFailure({ status: 400, body: '{"error":{"status":"INVALID_ARGUMENT","message":"The registration token is not a valid FCM registration token"}}' }), true);
  assert.equal(isPermanentFCMTokenFailure({ status: 400, body: '{"error":{"status":"INVALID_ARGUMENT","message":"Invalid value at message.token"}}' }), true);
  assert.equal(isPermanentFCMTokenFailure({ status: 400, body: '{"error":{"status":"INVALID_ARGUMENT","message":"Invalid JSON payload"}}' }), false);
  assert.equal(isPermanentFCMTokenFailure({ status: 400, body: "Bad Request" }), false);
  assert.equal(isPermanentFCMTokenFailure({ status: 500, body: "UNREGISTERED" }), false);
});

test("fcm client signs oauth assertions and reuses a valid access token", async () => {
  const directory = await mkdtemp(path.join(tmpdir(), "button-fcm-client-test-"));
  const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const accountPath = path.join(directory, "service-account.json");
  await writeFile(accountPath, JSON.stringify({
    client_email: "button-test@example.test",
    private_key: privateKey.export({ type: "pkcs8", format: "pem" }),
    project_id: "button-test-project",
    token_uri: "https://oauth.example.test/token",
  }));
  const requests = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    requests.push({ url: String(url), options });
    if (String(url).includes("oauth.example.test")) {
      return new Response(JSON.stringify({ access_token: "access-one", expires_in: 3600 }), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    }
    return new Response("{}", { status: 200 });
  };
  try {
    const client = new FCMClient({ serviceAccountPath: accountPath });
    const device = { token: ANDROID_TOKEN };
    await client.send(device, { eventID: "one" });
    await client.send(device, { eventID: "two" });
    assert.equal(requests.filter((item) => item.url.includes("oauth.example.test")).length, 1);
    const oauthBody = requests[0].options.body;
    const assertion = oauthBody.get("assertion");
    const claims = JSON.parse(Buffer.from(assertion.split(".")[1], "base64url").toString("utf8"));
    assert.equal(claims.iss, "button-test@example.test");
    assert.equal(claims.scope, "https://www.googleapis.com/auth/firebase.messaging");
    const sends = requests.filter((item) => item.url.includes("fcm.googleapis.com"));
    assert.equal(sends.length, 2);
    assert.equal(sends[0].options.headers.authorization, "Bearer access-one");
    assert.equal(JSON.parse(sends[0].options.body).message.token, ANDROID_TOKEN);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("fcm client refreshes once after an unauthorized send", async () => {
  const directory = await mkdtemp(path.join(tmpdir(), "button-fcm-retry-test-"));
  const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const accountPath = path.join(directory, "service-account.json");
  await writeFile(accountPath, JSON.stringify({
    client_email: "button-test@example.test",
    private_key: privateKey.export({ type: "pkcs8", format: "pem" }),
    project_id: "button-test-project",
  }));
  let oauthCount = 0;
  let sendCount = 0;
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url) => {
    if (String(url).includes("oauth2.googleapis.com")) {
      oauthCount += 1;
      return new Response(JSON.stringify({ access_token: `access-${oauthCount}`, expires_in: 3600 }), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    }
    sendCount += 1;
    return new Response("{}", { status: sendCount === 1 ? 401 : 200 });
  };
  try {
    const result = await new FCMClient({ serviceAccountPath: accountPath })
      .send({ token: ANDROID_TOKEN }, { eventID: "retry" });
    assert.equal(result.status, 200);
    assert.equal(oauthCount, 2);
    assert.equal(sendCount, 2);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("health reports both push configurations", async (context) => {
  const { origin } = await startServer(context, {
    apns: fakePush([]),
    fcm: { isConfigured: false, async send() { throw new Error("unreachable"); } },
  });
  const health = await fetch(`${origin}/health`);
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { ok: true, apnsConfigured: true, fcmConfigured: false });
});

test("mixed ios and android recipients receive one call", async (context) => {
  const apnsPushes = [];
  const fcmPushes = [];
  const { origin } = await startServer(context, {
    apns: fakePush(apnsPushes),
    fcm: fakePush(fcmPushes),
  });

  const iosRegistration = await registerDevice(origin, {
    token: "a".repeat(64), deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    environment: "sandbox",
  });
  assert.equal(iosRegistration.status, 204);
  const androidRegistration = await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android",
    deviceID: "9c8ddbc8-ca99-4d94-9d34-b059833f66b1",
  });
  assert.equal(androidRegistration.status, 204);

  const { event, response } = await sendCall(origin);
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), { delivered: 2, attempted: 2 });

  assert.equal(apnsPushes.length, 1);
  assert.equal(apnsPushes[0].payload.button.eventID, event.id);
  assert.equal(fcmPushes.length, 1);
  // FCM 토큰은 대소문자를 보존한 원형 그대로 저장·발송됩니다.
  assert.equal(fcmPushes[0].device.token, ANDROID_TOKEN);
  // data-only 라우팅 메타데이터만 전달하고 알림 본문(aps 등)은 싣지 않습니다.
  assert.deepEqual(fcmPushes[0].payload, {
    version: "1", eventID: event.id, spaceID: SPACE_ID, kind: "dingDong",
  });
});

test("legacy device records without platform dispatch via apns", async (context) => {
  const dataDir = await mkdtemp(path.join(tmpdir(), "button-legacy-test-"));
  await writeFile(path.join(dataDir, "devices.json"), JSON.stringify([{
    token: "c".repeat(64),
    spaceID: SPACE_ID,
    secretHash: secretDigest(SECRET),
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    name: "가족",
    role: "child",
    environment: "sandbox",
    updatedAt: new Date().toISOString(),
  }]));
  const apnsPushes = [];
  const fcmPushes = [];
  const { origin } = await startServer(context, {
    dataDir,
    apns: fakePush(apnsPushes),
    fcm: fakePush(fcmPushes),
  });

  const { response } = await sendCall(origin);
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), { delivered: 1, attempted: 1 });
  assert.equal(apnsPushes.length, 1);
  assert.equal(fcmPushes.length, 0);
});

test("re-registration cleans stale tokens for the same platform only", async (context) => {
  const fcmPushes = [];
  const { origin, dataDir } = await startServer(context, {
    apns: fakePush([]),
    fcm: fakePush(fcmPushes),
  });
  const deviceID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";

  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64), deviceID, environment: "sandbox",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: `${ANDROID_TOKEN}-old`, platform: "android", deviceID,
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android", deviceID,
  })).status, 204);

  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  const tokens = devices.map((device) => device.token).sort();
  // 같은 기기의 이전 Android 토큰만 정리되고 iOS 기록은 유지됩니다.
  assert.deepEqual(tokens, [ANDROID_TOKEN, "a".repeat(64)].sort());
});

test("targeted call reaches only the selected android device", async (context) => {
  const fcmPushes = [];
  const { origin } = await startServer(context, {
    apns: fakePush([]),
    fcm: fakePush(fcmPushes),
  });
  const selectedID = "086b7a17-9347-4b3d-b338-22031e236081";

  assert.equal((await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android", deviceID: selectedID,
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: `${ANDROID_TOKEN}-other`, platform: "android",
    deviceID: "9c8ddbc8-ca99-4d94-9d34-b059833f66b1",
  })).status, 204);

  const { response } = await sendCall(origin, { targetID: selectedID.toUpperCase() });
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), { delivered: 1, attempted: 1 });
  assert.equal(fcmPushes.length, 1);
  assert.equal(fcmPushes[0].device.deviceID, selectedID);
});

test("unregistered fcm tokens are removed, generic 400 keeps them", async (context) => {
  const unregisteredToken = `${ANDROID_TOKEN}-gone`;
  const { origin, dataDir } = await startServer(context, {
    apns: fakePush([]),
    fcm: fakePush([], (device) => device.token === unregisteredToken
      ? { status: 404, body: '{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}' }
      : { status: 400, body: '{"error":{"status":"INVALID_ARGUMENT","message":"Invalid JSON payload"}}' }),
  });

  assert.equal((await registerDevice(origin, {
    token: unregisteredToken, platform: "android",
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android",
    deviceID: "9c8ddbc8-ca99-4d94-9d34-b059833f66b1",
  })).status, 204);

  const { response } = await sendCall(origin);
  assert.equal(response.status, 502);
  assert.deepEqual(await response.json(), { delivered: 0, attempted: 2 });

  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  // UNREGISTERED 토큰만 삭제되고, 일반 400을 받은 토큰은 유지됩니다.
  assert.deepEqual(devices.map((device) => device.token), [ANDROID_TOKEN]);
});

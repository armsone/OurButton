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
  assert.deepEqual(await sent.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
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
    { deviceID: members[0][1], name: "엄마", role: "parent", notificationsMuted: false },
    { deviceID: members[1][1], name: "첫째", role: "child", notificationsMuted: false },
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
    members: [{ deviceID, name: "새 이름", role: "child", notificationsMuted: false }],
  });
});

test("token-optional registration keeps membership and preserves an existing push token", async (context) => {
  const { origin, dataDir } = await startServer(context, { apns: fakePush([]) });
  const deviceID = "086b7a17-9347-4b3d-b338-22031e236081";
  assert.equal((await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android", deviceID, name: "처음 이름",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID, name: "바뀐 이름",
  })).status, 204);

  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  assert.equal(devices.length, 1);
  assert.equal(devices[0].token, ANDROID_TOKEN);

  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    members: [{ deviceID, name: "바뀐 이름", role: "child", notificationsMuted: false }],
  });
  assert.equal((await registerDevice(origin, {
    token: 1234, platform: "android", deviceID,
  })).status, 400);
});

test("tokenless members see the same complete member directory", async (context) => {
  const { origin, dataDir } = await startServer(context, { apns: fakePush([]) });
  const firstID = "086b7a17-9347-4b3d-b338-22031e236081";
  const secondID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";
  for (const [deviceID, name, role] of [
    [firstID, "엄마", "parent"],
    [secondID, "첫째", "child"],
  ]) {
    assert.equal((await registerDevice(origin, {
      token: "", platform: "android", deviceID, name, role,
    })).status, 204);
  }
  await assert.rejects(readFile(path.join(dataDir, "devices.json"), "utf8"), { code: "ENOENT" });

  const expected = {
    members: [
      { deviceID: firstID, name: "엄마", role: "parent", notificationsMuted: false },
      { deviceID: secondID, name: "첫째", role: "child", notificationsMuted: false },
    ],
  };
  for (const ignoredCaller of [firstID, secondID]) {
    const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
      headers: { "x-space-secret": SECRET, "x-device-id": ignoredCaller },
    });
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), expected);
  }
});

test("three sequential registrations return one deterministic directory including general, tokenless, and muted", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]), fcm: fakePush([]) });
  const members = [
    ["086b7a17-9347-4b3d-b338-22031e236081", "엄마", "parent", "a".repeat(64), "ios"],
    ["9c8ddbc8-ca99-4d94-9d34-b059833f66b1", "삼촌", "general", "", "android"],
    ["d12ff8b9-1f83-4998-8566-fc9e73f6e531", "첫째", "child", ANDROID_TOKEN, "android"],
  ];
  for (const [deviceID, name, role, token, platform] of members) {
    assert.equal((await registerDevice(origin, {
      deviceID, name, role, token, platform, environment: "sandbox",
    })).status, 204);
  }
  assert.equal((await fetch(`${origin}/v1/devices`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      spaceID: SPACE_ID, secret: SECRET, deviceID: members[1][0], notificationsMuted: true,
    }),
  })).status, 204);

  const expected = { members: [
    { deviceID: members[0][0], name: "엄마", role: "parent", notificationsMuted: false },
    { deviceID: members[1][0], name: "삼촌", role: "general", notificationsMuted: true },
    { deviceID: members[2][0], name: "첫째", role: "child", notificationsMuted: false },
  ] };
  for (const [deviceID] of members) {
    const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
      headers: { "x-space-secret": SECRET, "x-device-id": deviceID },
    });
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), expected);
  }

  assert.equal((await registerDevice(origin, {
    deviceID: members[1][0], name: "일반 가족", role: "general", token: "", platform: "android",
  })).status, 204);
  const updated = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  expected.members[1].name = "일반 가족";
  assert.deepEqual(await updated.json(), expected);
  assert.equal((await registerDevice(origin, {
    deviceID: members[1][0], role: "unknown", token: "", platform: "android",
  })).status, 400);
});

test("concurrent three-device upserts never drop memberships", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]), fcm: fakePush([]) });
  const registrations = [
    { deviceID: "086b7a17-9347-4b3d-b338-22031e236081", name: "A", role: "parent", token: "a".repeat(64), environment: "sandbox" },
    { deviceID: "9c8ddbc8-ca99-4d94-9d34-b059833f66b1", name: "B", role: "general", token: "", platform: "android" },
    { deviceID: "d12ff8b9-1f83-4998-8566-fc9e73f6e531", name: "C", role: "child", token: ANDROID_TOKEN, platform: "android" },
  ];
  const responses = await Promise.all(registrations.flatMap((fields) =>
    Array.from({ length: 6 }, () => registerDevice(origin, fields))
  ));
  assert.deepEqual(responses.map((response) => response.status), Array(18).fill(204));

  assert.equal((await registerDevice(origin, {
    ...registrations[1], name: "B 수정",
  })).status, 204);
  const expected = { members: [
    { deviceID: registrations[0].deviceID, name: "A", role: "parent", notificationsMuted: false },
    { deviceID: registrations[1].deviceID, name: "B 수정", role: "general", notificationsMuted: false },
    { deviceID: registrations[2].deviceID, name: "C", role: "child", notificationsMuted: false },
  ] };
  for (const registration of registrations) {
    const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
      headers: { "x-space-secret": SECRET, "x-device-id": registration.deviceID },
    });
    assert.deepEqual(await response.json(), expected);
  }
});

test("restart migration imports missing devices without overwriting durable membership fields", async (context) => {
  const dataDir = await mkdtemp(path.join(tmpdir(), "button-membership-migration-test-"));
  const firstID = "086b7a17-9347-4b3d-b338-22031e236081";
  const secondID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";
  const thirdID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  await writeFile(path.join(dataDir, "memberships.json"), JSON.stringify([
    {
      spaceID: SPACE_ID, secretHash: secretDigest(SECRET), deviceID: secondID,
      name: "최신 이름", role: "general", notificationsMuted: true,
      updatedAt: "2026-08-26T01:00:00.000Z",
    },
    {
      spaceID: SPACE_ID, secretHash: secretDigest(SECRET), deviceID: thirdID,
      name: "역할 없는 기존 가족", updatedAt: "2026-08-26T01:00:00.000Z",
    },
  ]));
  await writeFile(path.join(dataDir, "devices.json"), JSON.stringify([
    {
      token: "a".repeat(64), platform: "ios", spaceID: SPACE_ID,
      secretHash: secretDigest(SECRET), deviceID: firstID, name: "엄마", role: "parent",
      environment: "sandbox", updatedAt: "2026-08-25T01:00:00.000Z",
    },
    {
      token: "b".repeat(64), platform: "ios", spaceID: SPACE_ID,
      secretHash: secretDigest(SECRET), deviceID: secondID, name: "오래된 이름", role: "child",
      environment: "sandbox", updatedAt: "2026-08-25T01:00:00.000Z",
    },
  ]));
  const { origin } = await startServer(context, { dataDir, apns: fakePush([]) });
  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.deepEqual(await response.json(), { members: [
    { deviceID: firstID, name: "엄마", role: "parent", notificationsMuted: false },
    { deviceID: secondID, name: "최신 이름", role: "general", notificationsMuted: true },
    { deviceID: thirdID, name: "역할 없는 기존 가족", role: "child", notificationsMuted: false },
  ] });
});

test("general sender role is preserved in event and push routing metadata", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  const receiverID = "086b7a17-9347-4b3d-b338-22031e236081";
  const senderID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64), deviceID: receiverID, role: "parent", environment: "sandbox",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID: senderID, role: "general", name: "일반 가족",
  })).status, 204);
  const { event, response } = await sendCall(origin, {
    senderID, senderRole: "general", targetID: receiverID,
  });
  assert.equal(response.status, 202);
  assert.equal(pushes[0].payload.button.senderRole, "general");
  assert.equal(fcmDataPayload(event).senderRole, "general");
  const fetched = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls/${event.id}`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal((await fetched.json()).senderRole, "general");
  const invalid = await sendCall(origin, {
    id: "a4f497b4-c83c-4ba9-8f2d-2fd625294dc0", senderID, senderRole: "unknown", targetID: receiverID,
  });
  assert.equal(invalid.response.status, 400);
});

test("targeted tokenless inbox polling and per-device ACK are durable and idempotent", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  const senderID = "086b7a17-9347-4b3d-b338-22031e236081";
  const offlineID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";
  const otherID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64), deviceID: senderID, role: "parent", environment: "sandbox",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID: offlineID, role: "general", name: "오프라인 가족",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "c".repeat(64), deviceID: otherID, role: "child", environment: "sandbox",
  })).status, 204);

  const targeted = await sendCall(origin, { senderID, targetID: offlineID });
  assert.equal(targeted.response.status, 202);
  assert.deepEqual(await targeted.response.json(), {
    delivered: 0, attempted: 0, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
  assert.equal(pushes.length, 0);

  const inbox = async (deviceID, cursor) => fetch(
    `${origin}/v1/spaces/${SPACE_ID}/events?deviceID=${deviceID}${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`,
    { headers: { "x-space-secret": SECRET } },
  );
  const firstInbox = await inbox(offlineID);
  assert.equal(firstInbox.status, 200);
  const firstPage = await firstInbox.json();
  assert.deepEqual(firstPage.events, [targeted.event]);
  assert.match(firstPage.cursor, /^\d+:[0-9a-f-]{36}$/);
  assert.equal(firstPage.hasMore, false);
  assert.deepEqual((await (await inbox(offlineID, firstPage.cursor)).json()).events, [targeted.event]);
  assert.deepEqual((await (await inbox(otherID)).json()).events, []);

  const ack = (deviceID, eventID = targeted.event.id) => fetch(
    `${origin}/v1/spaces/${SPACE_ID}/events/${eventID}/ack`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-space-secret": SECRET },
      body: JSON.stringify({ deviceID }),
    },
  );
  assert.equal((await ack(otherID)).status, 404);
  assert.deepEqual(await (await ack(offlineID)).json(), { acknowledged: true, duplicate: false });
  assert.deepEqual(await (await ack(offlineID)).json(), { acknowledged: true, duplicate: true });
  assert.deepEqual((await (await inbox(offlineID, firstPage.cursor)).json()).events, []);

  assert.equal((await registerDevice(origin, {
    token: "b".repeat(64), deviceID: offlineID, role: "general", environment: "sandbox",
  })).status, 204);
  const retried = await sendCall(origin, targeted.event);
  assert.equal(retried.response.status, 200);
  assert.deepEqual(await retried.response.json(), {
    delivered: 0, attempted: 0, queued: false, deliveryState: "acknowledged",
    acknowledgedRecipients: 1, duplicate: true,
  });
  assert.equal(pushes.length, 0);

  const broadcast = await sendCall(origin, {
    id: "a4f497b4-c83c-4ba9-8f2d-2fd625294dc0", senderID,
  });
  assert.equal(broadcast.response.status, 202);
  assert.deepEqual((await (await inbox(offlineID, firstPage.cursor)).json()).events, [broadcast.event]);
  assert.deepEqual((await (await inbox(otherID)).json()).events, [broadcast.event]);
  assert.equal((await ack(offlineID, broadcast.event.id)).status, 200);
  assert.deepEqual((await (await inbox(otherID)).json()).events, [broadcast.event]);
});

test("manual mute is authenticated, idempotent, visible, and preserves membership and token", async (context) => {
  const pushes = [];
  const { origin, dataDir } = await startServer(context, { apns: fakePush(pushes) });
  const receiverID = "086b7a17-9347-4b3d-b338-22031e236081";
  const senderID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64), deviceID: receiverID, name: "받는 가족", role: "child",
    environment: "sandbox",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID: senderID, name: "보내는 가족", role: "parent",
  })).status, 204);

  const mute = (secret, notificationsMuted, deviceID = receiverID) => fetch(`${origin}/v1/devices`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ spaceID: SPACE_ID, secret, deviceID, notificationsMuted }),
  });
  assert.equal((await mute("f".repeat(32), true)).status, 401);
  assert.equal((await mute(SECRET, true, "9c8ddbc8-ca99-4d94-9d34-b059833f66b1")).status, 401);
  assert.equal((await mute(SECRET, "true")).status, 400);
  const concurrent = await Promise.all(Array.from({ length: 8 }, () => mute(SECRET, true)));
  assert.deepEqual(concurrent.map((response) => response.status), Array(8).fill(204));

  const membersResponse = await fetch(`${origin}/v1/spaces/${SPACE_ID}/members`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.deepEqual(await membersResponse.json(), { members: [
    { deviceID: receiverID, name: "받는 가족", role: "child", notificationsMuted: true },
    { deviceID: senderID, name: "보내는 가족", role: "parent", notificationsMuted: false },
  ] });
  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  assert.equal(devices.length, 1);
  assert.equal(devices[0].token, "a".repeat(64));

  const mutedCall = await sendCall(origin, { senderID });
  assert.equal(mutedCall.response.status, 202);
  assert.deepEqual(await mutedCall.response.json(), {
    delivered: 0, attempted: 0, muted: 1, queued: true,
    deliveryState: "queued", queuedRecipients: 1,
  });
  assert.equal(pushes.length, 0);
  const fetched = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls/${mutedCall.event.id}`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(fetched.status, 200);
  assert.deepEqual(await fetched.json(), mutedCall.event);

  assert.equal((await mute(SECRET, false)).status, 204);
  const unmutedCall = await sendCall(origin, {
    id: "a4f497b4-c83c-4ba9-8f2d-2fd625294dc0", senderID,
  });
  assert.equal(unmutedCall.response.status, 202);
  assert.deepEqual(await unmutedCall.response.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
  assert.equal(pushes.length, 1);
});

test("mixed muted and active recipients report mute count and never push muted device", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  const mutedID = "086b7a17-9347-4b3d-b338-22031e236081";
  const activeID = "9c8ddbc8-ca99-4d94-9d34-b059833f66b1";
  const senderID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  for (const [index, deviceID] of [mutedID, activeID].entries()) {
    assert.equal((await registerDevice(origin, {
      token: String(index + 1).repeat(64), deviceID, environment: "sandbox",
    })).status, 204);
  }
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID: senderID, role: "parent",
  })).status, 204);
  assert.equal((await fetch(`${origin}/v1/devices`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      spaceID: SPACE_ID, secret: SECRET, deviceID: mutedID, notificationsMuted: true,
    }),
  })).status, 204);

  const { response } = await sendCall(origin, { senderID });
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), {
    delivered: 1, attempted: 1, muted: 1, queued: true,
    deliveryState: "queued", queuedRecipients: 2,
  });
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].device.deviceID, activeID);
});

test("calls require a registered space secret and tokenless delivery is not false success", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]) });
  const senderID = "d12ff8b9-1f83-4998-8566-fc9e73f6e531";
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android", deviceID: senderID, name: "아빠", role: "parent",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: "", platform: "android",
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081", name: "첫째", role: "child",
  })).status, 204);

  const wrong = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": "f".repeat(32) },
    body: JSON.stringify({
      version: 1,
      id: "2f3262c5-b9c7-4ca2-9569-d02978a78345",
      kind: "dingDong",
      spaceID: SPACE_ID,
      senderName: "아빠",
      senderID,
      senderRole: "parent",
      sentAt: new Date().toISOString(),
    }),
  });
  assert.equal(wrong.status, 401);

  const { event, response } = await sendCall(origin, { senderID });
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), {
    delivered: 0,
    attempted: 0,
    queued: true,
    deliveryState: "queued",
    queuedRecipients: 1,
  });
  const fetched = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls/${event.id}`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(fetched.status, 200);
  assert.deepEqual(await fetched.json(), event);
});

test("event retries are idempotent and conflicting payloads are rejected", async (context) => {
  const pushes = [];
  const { origin } = await startServer(context, { apns: fakePush(pushes) });
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64),
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    environment: "sandbox",
  })).status, 204);

  const first = await sendCall(origin);
  assert.equal(first.response.status, 202);
  assert.deepEqual(await first.response.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
  const reordered = Object.fromEntries(Object.entries(first.event).reverse());
  const retry = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": SECRET },
    body: JSON.stringify(reordered),
  });
  assert.equal(retry.status, 202);
  assert.deepEqual(await retry.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued",
    queuedRecipients: 1, duplicate: true,
  });
  assert.equal(pushes.length, 2);
  assert.equal(pushes[0].payload.button.eventID, pushes[1].payload.button.eventID);

  const conflict = await sendCall(origin, { id: first.event.id, kind: "siren" });
  assert.equal(conflict.response.status, 409);
  assert.deepEqual(await conflict.response.json(), {
    error: "event ID already has a different payload",
  });
});

test("voice events reject missing or non-canonical payload data", async (context) => {
  const { origin } = await startServer(context, { apns: fakePush([]) });
  assert.equal((await registerDevice(origin, {
    token: "a".repeat(64),
    deviceID: "086b7a17-9347-4b3d-b338-22031e236081",
    environment: "sandbox",
  })).status, 204);
  for (const voiceData of [undefined, "not base64", "YQ==="]) {
    const { response } = await sendCall(origin, { kind: "voiceMessage", voiceData });
    assert.equal(response.status, 400);
  }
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
  assert.deepEqual(await response.json(), {
    delivered: 2, attempted: 2, queued: true, deliveryState: "queued", queuedRecipients: 2,
  });

  assert.equal(apnsPushes.length, 1);
  assert.equal(apnsPushes[0].payload.button.eventID, event.id);
  assert.equal(fcmPushes.length, 1);
  // FCM 토큰은 대소문자를 보존한 원형 그대로 저장·발송됩니다.
  assert.equal(fcmPushes[0].device.token, ANDROID_TOKEN);
  // data-only 라우팅 메타데이터만 전달하고 알림 본문(aps 등)은 싣지 않습니다.
  assert.deepEqual(fcmPushes[0].payload, {
    version: "1", eventID: event.id, spaceID: SPACE_ID, kind: "dingDong", senderRole: "parent",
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
  assert.deepEqual(await response.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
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
  assert.deepEqual(await response.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
  assert.equal(fcmPushes.length, 1);
  assert.equal(fcmPushes[0].device.deviceID, selectedID);
});

test("apple voice payload reaches android inbox without base64 corruption at the size limit", async (context) => {
  const fcmPushes = [];
  const { origin } = await startServer(context, {
    apns: fakePush([]),
    fcm: fakePush(fcmPushes),
  });
  const senderID = "D12FF8B9-1F83-4998-8566-FC9E73F6E531";
  const androidID = "086b7a17-9347-4b3d-b338-22031e236081";
  assert.equal((await registerDevice(origin, {
    token: "", platform: "ios", deviceID: senderID, role: "parent", name: "김부장",
  })).status, 204);
  assert.equal((await registerDevice(origin, {
    token: ANDROID_TOKEN, platform: "android", deviceID: androidID,
  })).status, 204);

  // Apple JSONEncoder가 Data를 인코딩하는 표준 padded Base64와 동일한 wire 형식입니다.
  const voiceBytes = Buffer.alloc(2 * 1024 * 1024);
  for (let index = 0; index < voiceBytes.length; index += 1) voiceBytes[index] = index % 251;
  const voiceData = voiceBytes.toString("base64");
  const event = {
    version: 1,
    id: "2F3262C5-B9C7-4CA2-9569-D02978A78345",
    kind: "voiceMessage",
    spaceID: SPACE_ID.toUpperCase(),
    senderName: "김부장",
    senderID,
    senderRole: "parent",
    sentAt: "2026-08-26T04:20:00Z",
    targetID: androidID.toUpperCase(),
    voiceData,
  };
  const response = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": SECRET },
    body: JSON.stringify(event),
  });
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), {
    delivered: 1, attempted: 1, queued: true, deliveryState: "queued", queuedRecipients: 1,
  });
  assert.equal(fcmPushes.length, 1);
  assert.equal(fcmPushes[0].device.deviceID, androidID);
  assert.deepEqual(fcmPushes[0].payload, {
    version: "1", eventID: event.id, spaceID: event.spaceID,
    kind: "voiceMessage", senderRole: "parent",
  });

  const direct = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls/${event.id}`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(direct.status, 200);
  const directEvent = await direct.json();
  assert.equal(directEvent.voiceData, voiceData);
  assert.deepEqual(Buffer.from(directEvent.voiceData, "base64"), voiceBytes);

  const inbox = await fetch(`${origin}/v1/spaces/${SPACE_ID}/events?deviceID=${androidID}`, {
    headers: { "x-space-secret": SECRET },
  });
  assert.equal(inbox.status, 200);
  const inboxEvent = (await inbox.json()).events[0];
  assert.equal(inboxEvent.voiceData, voiceData);
  assert.deepEqual(Buffer.from(inboxEvent.voiceData, "base64"), voiceBytes);

  const oversized = { ...event, id: "A4F497B4-C83C-4BA9-8F2D-2FD625294DC0",
    voiceData: Buffer.alloc(2 * 1024 * 1024 + 1, 7).toString("base64") };
  const rejected = await fetch(`${origin}/v1/spaces/${SPACE_ID}/calls`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-space-secret": SECRET },
    body: JSON.stringify(oversized),
  });
  assert.equal(rejected.status, 400);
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
  assert.equal(response.status, 202);
  assert.deepEqual(await response.json(), {
    delivered: 0,
    attempted: 2,
    queued: true,
    deliveryState: "queued",
    queuedRecipients: 2,
    pushFailed: 2,
  });

  const devices = JSON.parse(await readFile(path.join(dataDir, "devices.json"), "utf8"));
  // UNREGISTERED 토큰만 삭제되고, 일반 400을 받은 토큰은 유지됩니다.
  assert.deepEqual(devices.map((device) => device.token), [ANDROID_TOKEN]);
});

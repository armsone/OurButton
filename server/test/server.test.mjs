import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { createButtonServer, notificationPayload, secretDigest, secretsMatch } from "../src/server.mjs";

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

import { readFile, writeFile, rename } from "node:fs/promises";
import { createHash, randomBytes, scrypt, timingSafeEqual } from "node:crypto";
import { promisify } from "node:util";
import path from "node:path";

const deriveKey = promisify(scrypt);
const SESSION_MS = 30 * 60 * 1000;
const ROLES = new Set(["parent", "child", "general"]);
const digest = (value) => createHash("sha256").update(String(value)).digest("hex");
const failure = (status, message) => Object.assign(new Error(message), { status });
const validName = (value) => typeof value === "string" && value.trim().length > 0 &&
  value.trim().length <= 80 && !/[\u0000-\u001f\u007f]/u.test(value);

export async function createAdminService({ dataDir, store }) {
  const stateFile = path.join(dataDir, "admin-spaces.json");
  let state;
  try {
    state = JSON.parse(await readFile(stateFile, "utf8"));
    if (!state || typeof state.spaces !== "object" || Array.isArray(state.spaces)) {
      throw new Error("Invalid administrator space metadata");
    }
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
    state = { spaces: {} };
  }
  for (const member of store.memberships) {
    const id = String(member.spaceID).toLowerCase();
    if (!state.spaces[id]) {
      state.spaces[id] = { name: null, secretHash: member.secretHash, roles: {}, deletedAt: null };
    }
  }
  let mutation = Promise.resolve();
  const persist = async () => {
    await writeFile(stateFile + ".tmp", JSON.stringify(state, null, 2), { mode: 0o600 });
    await rename(stateFile + ".tmp", stateFile);
  };
  const mutate = (operation) => {
    const result = mutation.then(operation);
    mutation = result.catch(() => {});
    return result;
  };
  await persist();
  let credential = null;
  try {
    credential = JSON.parse(await readFile(path.join(dataDir, "admin-auth.json"), "utf8"));
    if (typeof credential.username !== "string" || !/^[0-9a-f]{32}$/i.test(credential.salt) ||
        !/^[0-9a-f]{128}$/i.test(credential.hash)) throw new Error("Invalid administrator verifier");
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  const sessions = new Map();
  const attempts = new Map();
  const sessionKey = (request) => {
    const match = /^Bearer ([A-Za-z0-9_-]{40,100})$/.exec(String(request.headers.authorization ?? ""));
    return match ? digest(match[1]) : null;
  };
  const authorize = (request) => {
    const key = sessionKey(request);
    const expiresAt = key && sessions.get(key);
    if (!expiresAt || expiresAt <= Date.now()) {
      if (key) sessions.delete(key);
      throw failure(401, "admin_session_required");
    }
    return key;
  };
  const membersFor = (id) => {
    const space = state.spaces[id];
    if (!space || space.deletedAt) return [];
    return store.membersForSpace(id, space.secretHash).map((member) => ({
      deviceID: member.deviceID, name: member.name,
      role: space.roles?.[member.deviceID] ?? member.role,
    }));
  };
  const describe = (id) => ({
    spaceID: id, name: state.spaces[id].name || "이름 없는 공간", members: membersFor(id),
  });
  const getLive = (id) => {
    const space = state.spaces[id];
    if (!space || space.deletedAt) throw failure(404, "space_not_found");
    return space;
  };

  return {
    async register(body, operation) {
      const id = String(body.spaceID).toLowerCase();
      const secretHash = digest(body.secret);
      await mutate(async () => {
        let space = state.spaces[id];
        if (space && space.secretHash !== secretHash) throw failure(401, "invalid space credentials");
        if (space?.deletedAt) throw failure(410, "space_deleted");
        let changed = false;
        if (!space) {
          space = state.spaces[id] = { name: null, secretHash, roles: {}, deletedAt: null };
          changed = true;
        }
        if (!space.name && validName(body.spaceName)) {
          space.name = body.spaceName.trim();
          changed = true;
        }
        const override = space.roles?.[String(body.deviceID).toLowerCase()];
        if (override) body.role = override;
        if (changed) await persist();
        return operation();
      });
    },
    assertSpaceAccess(id, secret) {
      const space = state.spaces[id.toLowerCase()];
      if (!space) return;
      if (space.secretHash !== digest(secret)) throw failure(401, "invalid space credentials");
      if (space.deletedAt) throw failure(410, "space_deleted");
    },
    memberResponse(id, members) {
      const space = state.spaces[id];
      return {
        spaceID: id, ...(space?.name ? { spaceName: space.name } : {}),
        members: members.map((member) => ({ ...member,
          role: space?.roles?.[member.deviceID] ?? member.role,
          notificationsMuted: Boolean(member.notificationsMuted),
        })),
      };
    },
    async handle(request, response, url, readJSON, json, noContent) {
      if (!url.pathname.startsWith("/v1/admin/")) return false;
      if (request.method === "POST" && url.pathname === "/v1/admin/sessions") {
        if (!credential) throw failure(503, "admin_not_configured");
        const remote = request.socket.remoteAddress || "unknown";
        const now = Date.now();
        const recent = (attempts.get(remote) || []).filter((at) => now - at < 5 * 60 * 1000);
        if (recent.length >= 5) throw failure(429, "too_many_attempts");
        recent.push(now);
        attempts.set(remote, recent);
        const body = await readJSON(request);
        if (typeof body.username !== "string" || typeof body.password !== "string" ||
            body.password.length > 512 || body.username.length > 80) {
          throw failure(401, "invalid_admin_credentials");
        }
        const actual = await deriveKey(body.password, Buffer.from(credential.salt, "hex"), 64);
        if (!timingSafeEqual(actual, Buffer.from(credential.hash, "hex")) || body.username !== credential.username) {
          throw failure(401, "invalid_admin_credentials");
        }
        attempts.delete(remote);
        for (const [key, expiry] of sessions) if (expiry <= now) sessions.delete(key);
        const token = randomBytes(32).toString("base64url");
        const expiresAt = now + SESSION_MS;
        sessions.set(digest(token), expiresAt);
        json(response, 200, { token, expiresAt: new Date(expiresAt).toISOString() });
        return true;
      }
      const key = authorize(request);
      if (request.method === "DELETE" && url.pathname === "/v1/admin/sessions/current") {
        sessions.delete(key);
        noContent(response);
        return true;
      }
      if (request.method === "GET" && url.pathname === "/v1/admin/spaces") {
        json(response, 200, { spaces: Object.keys(state.spaces)
          .filter((id) => !state.spaces[id].deletedAt).map(describe) });
        return true;
      }
      const roleMatch = url.pathname.match(/^\/v1\/admin\/spaces\/([0-9a-f-]+)\/members\/([0-9a-f-]+)$/i);
      if (request.method === "PATCH" && roleMatch) {
        const id = roleMatch[1].toLowerCase();
        const deviceID = roleMatch[2].toLowerCase();
        const body = await readJSON(request);
        if (!ROLES.has(body.role)) throw failure(400, "invalid_member_role");
        await mutate(async () => {
          const space = getLive(id);
          if (!membersFor(id).some((member) => member.deviceID === deviceID)) {
            throw failure(404, "member_not_found");
          }
          space.roles ??= {};
          space.roles[deviceID] = body.role;
          await persist();

        });
        json(response, 200, membersFor(id).find((member) => member.deviceID === deviceID));
        return true;
      }
      const spaceMatch = url.pathname.match(/^\/v1\/admin\/spaces\/([0-9a-f-]+)$/i);
      if (request.method === "PATCH" && spaceMatch) {
        const id = spaceMatch[1].toLowerCase();
        const body = await readJSON(request);
        if (!validName(body.name)) throw failure(400, "invalid_space_name");
        await mutate(async () => {
          getLive(id).name = body.name.trim();
          await persist();
        });
        json(response, 200, describe(id));
        return true;
      }
      if (request.method === "DELETE" && spaceMatch) {
        const id = spaceMatch[1].toLowerCase();
        await mutate(async () => {
          const space = state.spaces[id];
          if (!space) throw failure(404, "space_not_found");
          if (!space.deletedAt) {
            space.deletedAt = new Date().toISOString();
            await persist();
          }
        });
        noContent(response);
        return true;
      }
      throw failure(404, "not found");
    },
  };
}

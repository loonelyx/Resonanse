const http = require("http");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const express = require("express");
const cors = require("cors");
const multer = require("multer");
const WebSocket = require("ws");

const db = require("./database");
const security = require("./security");
const syncManager = require("./sync");
const validation = require("./validation");
const auth = require("./auth");

const app = express();

const HTTP_PORT = Number.parseInt(process.env.HTTP_PORT || "4444", 10);
// По умолчанию WS слушает отдельный порт (8080) для обратной совместимости.
// Но для прод/упрощения деплоя полезно держать HTTP+WS на одном порту.
// Мы поднимаем WS на том же httpServer (HTTP_PORT) и, при необходимости,
// дополнительно оставляем legacy-порт (WS_PORT), чтобы ничего не сломать.
const WS_PORT = Number.parseInt(process.env.WS_PORT || String(HTTP_PORT), 10);
const HOST = process.env.HOST || "0.0.0.0";
const EDGE_SECRET = String(process.env.RESONANSE_EDGE_SECRET || "").trim();
const ALLOWED_ORIGINS = String(process.env.RESONANSE_ALLOWED_ORIGINS || "")
  .split(",")
  .map((origin) => origin.trim())
  .filter(Boolean);
const TRUST_PROXY_HOPS = Number.parseInt(
  process.env.TRUST_PROXY_HOPS || "0",
  10,
);

const MAX_PARTICIPANTS_PER_ROOM = 4;
const MAX_TOTAL_ROOMS = 100;
const SYNC_BROADCAST_INTERVAL_MS = Number.parseInt(
  process.env.SYNC_BROADCAST_INTERVAL_MS || "2000",
  10,
);
const MAX_SYNC_POSITION_MS = 24 * 60 * 60 * 1000;
const UPLOAD_TOKEN_TTL_MS = 6 * 60 * 60 * 1000;
const MEDIA_TOKEN_TTL_MS = 12 * 60 * 60 * 1000;
const WS_TICKET_TTL_MS = 60 * 1000;
const PROTOCOL_VERSION = 1;
const MIN_SUPPORTED_PROTOCOL_VERSION = Number.parseInt(
  process.env.MIN_SUPPORTED_PROTOCOL_VERSION || "1",
  10,
);
const LATEST_APP_BUILD = process.env.LATEST_APP_BUILD || "1.0.0+1";
const UPDATE_URL =
  process.env.RESONANSE_UPDATE_URL || "https://t.me/resonanse_app";
const PUBLIC_BASE_URL = String(process.env.RESONANSE_PUBLIC_BASE_URL || "")
  .trim()
  .replace(/\/$/, "");
const MINIMUM_APP_BUILD = process.env.MINIMUM_APP_BUILD || "1.0.0+1";
const UPDATE_MESSAGE = process.env.RESONANSE_UPDATE_MESSAGE || null;
const MAX_WS_PAYLOAD_BYTES = 32 * 1024;
const MAX_WS_CLIENTS = Number.parseInt(process.env.MAX_WS_CLIENTS || "1000", 10);
const MAX_UPLOADS_PER_ROOM = Number.parseInt(
  process.env.MAX_UPLOADS_PER_ROOM || "20",
  10,
);

const uploadsDir = path.join(__dirname, "uploads");
if (!fs.existsSync(uploadsDir)) {
  fs.mkdirSync(uploadsDir, { recursive: true });
}

const allowedAudioExtensions = new Set([
  ".mp3",
  ".wav",
  ".ogg",
  ".m4a",
  ".flac",
]);

function hasAudioSignature(buffer, extension) {
  if (!Buffer.isBuffer(buffer) || buffer.length < 4) return false;
  switch (extension) {
    case ".mp3":
      return buffer.subarray(0, 3).toString("ascii") === "ID3" ||
        (buffer[0] === 0xff && (buffer[1] & 0xe0) === 0xe0);
    case ".wav":
      return buffer.length >= 12 &&
        buffer.subarray(0, 4).toString("ascii") === "RIFF" &&
        buffer.subarray(8, 12).toString("ascii") === "WAVE";
    case ".ogg":
      return buffer.subarray(0, 4).toString("ascii") === "OggS";
    case ".flac":
      return buffer.subarray(0, 4).toString("ascii") === "fLaC";
    case ".m4a":
      return buffer.length >= 12 && buffer.subarray(4, 8).toString("ascii") === "ftyp";
    default:
      return false;
  }
}

async function validateUploadedAudio(req, res, next) {
  if (!req.file) return res.status(400).json({ error: "Файл не передан" });
  try {
    const handle = await fs.promises.open(req.file.path, "r");
    try {
      const header = Buffer.alloc(16);
      const { bytesRead } = await handle.read(header, 0, header.length, 0);
      const extension = path.extname(req.file.filename).toLowerCase();
      if (!hasAudioSignature(header.subarray(0, bytesRead), extension)) {
        deleteUploadedFile(req.file.filename);
        req.file = null;
        return res.status(400).json({ error: "Содержимое файла не является поддерживаемым аудио" });
      }
    } finally {
      await handle.close();
    }
    next();
  } catch (err) {
    deleteUploadedFile(req.file?.filename);
    req.file = null;
    next(err);
  }
}

const rooms = {};
const roomSockets = {};
const socketState = new Map();
const userCurrentRoom = new Map();
const userSockets = new Map();
const uploadTokens = new Map();
const mediaTokens = new Map();
const wsTickets = new Map();

function nowIso() {
  return new Date().toISOString();
}

function log(event, details = "") {
  const suffix = details ? ` | ${details}` : "";
  console.log(`[${nowIso()}] ${event}${suffix}`);
}

function redactedTrackLabel(trackUrl) {
  if (!trackUrl) return "none";
  try {
    const parsed = new URL(trackUrl);
    return parsed.pathname.split("/").filter(Boolean).pop() || "track";
  } catch (_err) {
    return "track";
  }
}

function safeSend(ws, data) {
  if (ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(data));
  }
}

function totalWsClients(servers) {
  return servers.reduce((sum, srv) => sum + (srv?.clients?.size ?? 0), 0);
}

function createRoomState(roomId, dbRoom) {
  if (!rooms[roomId]) {
    rooms[roomId] = {
      roomId,
      name: dbRoom?.name || `Комната ${roomId}`,
      users: [],
      userNicknames: {},
      userUsernames: {},
      leaderId: null,
      currentTrack: null,
      isPlaying: false,
      position: 0,
      lastStartedAt: null,
      stateVersion: 0,
      trackVersion: 0,
      playbackVersion: 0,
      createdAt: nowIso(),
    };
    roomSockets[roomId] = new Set();
    log("ROOM created in memory", `room=${roomId}`);
  }
  return rooms[roomId];
}

function activeRoomIds() {
  return Object.keys(rooms).filter((roomId) => rooms[roomId].users.length > 0);
}

async function activeRooms() {
  // rooms{} — единственный источник истины.
  // БД используется только для персистентности между рестартами.
  const activeIds = activeRoomIds();
  const result = [];
  for (const roomId of activeIds) {
    const room = rooms[roomId];
    if (!room) continue;
    result.push({
      id: room.roomId,
      name: room.name,
      participantsCount: room.users.length,
      maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
      isPrivate: room.isPrivate,
      hasCurrentTrack: Boolean(room.currentTrack),
      currentTrack: room.currentTrack,
      artist: room.currentTrackArtist,
      trackTitle: room.currentTrackTitle,
      nowPlaying: room.currentTrack ? `${room.currentTrackArtist || ''} - ${room.currentTrackTitle || ''}`.trim() : '',
      currentTrackTitle: room.currentTrackTitle,
    });
  }
  return result;
}

function currentRoomPosition(room, at = Date.now()) {
  if (!room) return 0;
  if (room.isPlaying && room.lastStartedAt) {
    return Math.max(0, room.position + (at - room.lastStartedAt));
  }
  return Math.max(0, room.position);
}

function normalizePosition(position) {
  const numeric = Number(position);
  if (!Number.isFinite(numeric)) return 0;
  return Math.max(0, Math.min(MAX_SYNC_POSITION_MS, Math.round(numeric)));
}

function bumpRoomState(
  room,
  { trackChanged = false, playbackChanged = false } = {},
) {
  room.stateVersion += 1;
  if (trackChanged) room.trackVersion += 1;
  if (playbackChanged) room.playbackVersion += 1;
}

function syncToSocket(ws, room, userId, reason = "periodic") {
  safeSend(ws, syncManager.createSyncPayload(room, userId, reason));
}

function broadcastToRoom(roomId, data) {
  const sockets = roomSockets[roomId];
  if (!sockets) return;
  for (const socket of sockets) {
    safeSend(socket, data);
  }
}

function broadcastSyncToRoom(roomId, reason = "periodic") {
  const room = rooms[roomId];
  const sockets = roomSockets[roomId];
  if (!room || !sockets) return;
  for (const socket of sockets) {
    const state = socketState.get(socket);
    syncToSocket(socket, room, state?.userId, reason);
  }
}

async function broadcastRoomUsers(roomId) {
  const room = rooms[roomId];
  if (!room) return;

  const usersWithProfiles = room.users.map((userId) => ({
    userId,
    username: room.userUsernames[userId] || null,
    nickname: room.userNicknames[userId] || null,
  }));

  broadcastToRoom(roomId, {
    type: "roomState",
    users: room.users,
    usersWithProfiles,
    leaderId: room.leaderId,
  });

  log("ROOM state broadcast", `room=${roomId} users=${room.users.length}`);
}

async function activeRoomForUser(userId) {
  try {
    const room = await db.getUserActiveRoom(userId);
    return room ? room.room_id : null;
  } catch (err) {
    log("ERROR checking user active room", err.message);
    return null;
  }
}

function createUploadToken(roomId, userId) {
  const token = crypto.randomBytes(24).toString("hex");
  uploadTokens.set(token, { roomId, userId, createdAt: Date.now() });
  return token;
}

function revokeUploadToken(token) {
  if (token) uploadTokens.delete(token);
}

function createMediaUrl(req, filename) {
  const token = crypto.randomBytes(24).toString("hex");
  const roomId = req.roomId || null;
  const origin = PUBLIC_BASE_URL || `${req.protocol}://${req.get("host")}`;
  mediaTokens.set(token, { filename, roomId, origin, createdAt: Date.now() });
  return `${origin}/media/${token}/${encodeURIComponent(filename)}`;
}

function isMediaStateActive(tokenState) {
  const room = tokenState?.roomId ? rooms[tokenState.roomId] : null;
  if (!room?.currentTrack) return false;
  try {
    const parsed = new URL(room.currentTrack);
    const parts = parsed.pathname.split("/").filter(Boolean);
    if (parts.length !== 3 || parts[0] !== "media") return false;
    return mediaTokens.get(parts[1]) === tokenState;
  } catch (_err) {
    return false;
  }
}

function pruneRoomMedia(roomId, targetCount) {
  const candidates = [...mediaTokens.entries()]
    .filter(([, state]) => state.roomId === roomId && !isMediaStateActive(state))
    .sort((a, b) => a[1].createdAt - b[1].createdAt);
  let count = [...mediaTokens.values()].filter((state) => state.roomId === roomId).length;
  for (const [token, state] of candidates) {
    if (count < targetCount) break;
    deleteUploadedFile(state.filename);
    mediaTokens.delete(token);
    count -= 1;
  }
  return count;
}

function isManagedMediaUrl(trackUrl) {
  try {
    const parsed = new URL(trackUrl);
    const parts = parsed.pathname.split("/").filter(Boolean);
    if (parts.length !== 3 || parts[0] !== "media") return false;
    const [token, filename] = [parts[1], path.basename(decodeURIComponent(parts[2]))];
    const mediaState = mediaTokens.get(token);
    return Boolean(
      mediaState &&
      mediaState.filename === filename &&
      mediaState.origin === parsed.origin,
    );
  } catch (_err) {
    return false;
  }
}

function revokeRoomMediaTokens(roomId) {
  if (!roomId) return;
  for (const [token, tokenState] of mediaTokens.entries()) {
    if (tokenState.roomId === roomId) {
      deleteUploadedFile(tokenState.filename);
      mediaTokens.delete(token);
    }
  }
}

function deleteUploadedFile(filename) {
  if (!filename) return;
  const safeFilename = path.basename(filename);
  fs.unlink(path.join(uploadsDir, safeFilename), (err) => {
    if (err && err.code !== "ENOENT") {
      log("ERROR deleting upload", `file=${safeFilename} error=${err.message}`);
    }
  });
}

function cleanupEphemeralTokens() {
  const now = Date.now();
  for (const [token, tokenState] of uploadTokens.entries()) {
    if (now - tokenState.createdAt > UPLOAD_TOKEN_TTL_MS)
      uploadTokens.delete(token);
  }
  for (const [token, tokenState] of mediaTokens.entries()) {
    if (now - tokenState.createdAt > MEDIA_TOKEN_TTL_MS && !isMediaStateActive(tokenState)) {
      deleteUploadedFile(tokenState.filename);
      mediaTokens.delete(token);
    }
  }
  for (const [ticket, ticketState] of wsTickets.entries()) {
    if (now - ticketState.createdAt > WS_TICKET_TTL_MS) wsTickets.delete(ticket);
  }
}

function validateUploadToken(req, res, next) {
  const token = String(req.headers["x-upload-token"] || "").trim();
  const tokenState = uploadTokens.get(token);
  if (!tokenState)
    return res.status(403).json({ error: "Недействительный токен загрузки" });

  if (Date.now() - tokenState.createdAt > UPLOAD_TOKEN_TTL_MS) {
    revokeUploadToken(token);
    return res
      .status(403)
      .json({ error: "Срок действия токена загрузки истёк" });
  }

  const room = rooms[tokenState.roomId];
  if (!room || room.leaderId !== tokenState.userId) {
    return res
      .status(403)
      .json({ error: "Только лидер комнаты может загружать треки" });
  }

  req.roomId = tokenState.roomId;
  req.userId = tokenState.userId;
  next();
}

function requireRoomLeader(ws, room, state, action) {
  if (room.leaderId === state.userId) return true;
  log(
    "WS forbidden",
    `room=${state.roomId} user=${state.userId} action=${action} leader=${room.leaderId || "none"}`,
  );
  safeSend(ws, {
    type: "error",
    message: "Только лидер комнаты может управлять воспроизведением",
    code: "leader_required",
  });
  return false;
}

async function clearRoom(roomId, reason) {
  const room = rooms[roomId];
  if (!room) return;

  const sockets = roomSockets[roomId] || new Set();
  for (const socket of sockets) {
    const state = socketState.get(socket);
    if (state?.userId) {
      userCurrentRoom.delete(state.userId);
      syncManager.removeUser(state.userId);
      revokeUploadToken(state.uploadToken);
      const ownedSockets = userSockets.get(state.userId);
      ownedSockets?.delete(socket);
      if (ownedSockets && ownedSockets.size === 0)
        userSockets.delete(state.userId);
    }
    if (state) state.roomId = null;
    safeSend(socket, { type: "roomClosed", reason });
  }

  // Очищаем все media-токены, связанные с этой комнатой
  revokeRoomMediaTokens(roomId);

  try {
    await db.deactivateRoom(roomId);
  } catch (err) {
    log("ERROR deactivating room", `room=${roomId} error=${err.message}`);
  }

  delete roomSockets[roomId];
  delete rooms[roomId];
  log("ROOM removed", `room=${roomId} reason=${reason}`);
}

async function removeUserFromRoom(ws, reason) {
  const state = socketState.get(ws);
  if (!state || !state.roomId || !state.userId) return;

  const { roomId, userId } = state;
  const room = rooms[roomId];
  state.roomId = null;
  revokeUploadToken(state.uploadToken);

  if (!room) {
    userCurrentRoom.delete(userId);
    userSockets.get(userId)?.delete(ws);
    syncManager.removeUser(userId);
    return;
  }

  roomSockets[roomId]?.delete(ws);
  room.users = room.users.filter((user) => user !== userId);
  userCurrentRoom.delete(userId);
  syncManager.removeUser(userId);

  const ownedSockets = userSockets.get(userId);
  ownedSockets?.delete(ws);
  if (ownedSockets && ownedSockets.size === 0) userSockets.delete(userId);

  try {
    await db.removeParticipant(roomId, userId);
  } catch (err) {
    log("ERROR removing participant from DB", err.message);
  }

  log(
    "WS disconnected",
    `room=${roomId} user=${userId} users=${room.users.length}`,
  );

  if (room.leaderId === userId) {
    if (room.users.length === 0) {
      await clearRoom(roomId, "leader_left_empty");
      return;
    }

    try {
      const participants = await db.getRoomParticipantsSortedByJoinTime(roomId);
      if (participants.length > 0) {
        const newLeader = participants[0];
        room.leaderId = newLeader.user_id;
        bumpRoomState(room);
        await db.updateRoomState(roomId, {
          currentTrack: room.currentTrack,
          isPlaying: room.isPlaying,
          position: room.position,
          lastStartedAt: room.lastStartedAt,
          leaderId: room.leaderId,
        });
        log(
          "ROOM leader transferred",
          `room=${roomId} oldLeader=${userId} newLeader=${room.leaderId}`,
        );
        broadcastToRoom(roomId, {
          type: "leaderChanged",
          oldLeaderId: userId,
          newLeaderId: room.leaderId,
        });
        broadcastSyncToRoom(roomId, "leader_changed");
      } else {
        await clearRoom(roomId, "leader_left_no_participants");
        return;
      }
    } catch (err) {
      log(
        "ERROR transferring leadership",
        `room=${roomId} error=${err.message}`,
      );
      await clearRoom(roomId, "leader_left_error");
      return;
    }
  }

  if (room.users.length === 0) {
    await clearRoom(roomId, reason || "empty");
    return;
  }

  await broadcastRoomUsers(roomId);
}

const upload = multer({
  storage: multer.diskStorage({
    destination: (_req, _file, cb) => cb(null, uploadsDir),
    filename: (_req, file, cb) => {
      const ext = path.extname(file.originalname || ".mp3").toLowerCase();
      const safeExt = allowedAudioExtensions.has(ext) ? ext : ".mp3";
      cb(
        null,
        `${Date.now()}-${Math.random().toString(36).slice(2, 8)}${safeExt}`,
      );
    },
  }),
  limits: { fileSize: 50 * 1024 * 1024 },
  fileFilter: (_req, file, cb) => {
    const ext = path.extname(file.originalname || "").toLowerCase();
    const mime = String(file.mimetype || "").toLowerCase();
    const isAudioMime = mime.startsWith("audio/") || mime === "application/ogg";
    if (!allowedAudioExtensions.has(ext) || !isAudioMime) {
      cb(new Error("Разрешены только аудиофайлы"));
      return;
    }
    cb(null, true);
  },
});

app.set(
  "trust proxy",
  Number.isFinite(TRUST_PROXY_HOPS) ? TRUST_PROXY_HOPS : 0,
);
app.disable("x-powered-by");
app.use(
  cors({
    origin: (origin, cb) => {
      if (
        !origin ||
        ALLOWED_ORIGINS.length === 0 ||
        ALLOWED_ORIGINS.includes(origin)
      )
        return cb(null, true);
      return cb(new Error("CORS origin rejected"));
    },
  }),
);
app.use(express.json({ limit: "32kb" }));
app.use((req, res, next) => {
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("X-Frame-Options", "DENY");
  res.setHeader("Referrer-Policy", "no-referrer");
  res.setHeader(
    "Permissions-Policy",
    "camera=(), microphone=(), geolocation=()",
  );
  res.setHeader("Cache-Control", "no-store");
  next();
});
app.use((req, res, next) => {
  if (EDGE_SECRET && req.headers["x-resonanse-edge-secret"] !== EDGE_SECRET)
    return res.status(404).end();
  next();
});

// Media route intentionally does not require mobile client headers: just_audio requests
// media streams itself. If RESONANSE_EDGE_SECRET is enabled, your edge/proxy must inject it.
app.get("/media/:token/:filename", (req, res) => {
  const token = String(req.params.token || "");
  const filename = path.basename(String(req.params.filename || ""));
  const mediaState = mediaTokens.get(token);
  if (!mediaState || mediaState.filename !== filename)
    return res.status(404).end();
  if (Date.now() - mediaState.createdAt > MEDIA_TOKEN_TTL_MS && !isMediaStateActive(mediaState)) {
    deleteUploadedFile(mediaState.filename);
    mediaTokens.delete(token);
    return res.status(404).end();
  }
  mediaState.createdAt = Date.now();
  return res.sendFile(path.join(uploadsDir, filename));
});

app.use((req, res, next) => {
  const client = String(req.headers["x-resonanse-client"] || "");
  const protocol = String(req.headers["x-resonanse-protocol"] || "");
  if (client !== "Resonanse" || protocol !== "1") return res.status(404).end();
  next();
});

app.get("/status", (_req, res) => {
  res.json({
    ok: true,
    protocolVersion: PROTOCOL_VERSION,
    minSupportedProtocolVersion: MIN_SUPPORTED_PROTOCOL_VERSION,
    latestAppBuild: LATEST_APP_BUILD,
    minimumAppBuild: MINIMUM_APP_BUILD,
    updateUrl: UPDATE_URL,
    updateMessage: UPDATE_MESSAGE,
    serverTime: Date.now(),
  });
});

// --- Auth endpoints ---

// POST /auth/register — регистрирует userId и возвращает токен
app.post("/auth/register", security.authLimiter, async (req, res) => {
  const userId = String(req.body?.userId || "").trim();
  const ownershipKey = String(req.body?.ownershipKey || "");
  const userIdValidation = validation.validateUserId(userId);
  if (!userIdValidation.valid) {
    return res.status(400).json({ error: userIdValidation.error });
  }
  if (ownershipKey.length < 32 || ownershipKey.length > 256) {
    return res.status(400).json({ error: "Некорректный ключ владения" });
  }

  try {
    const existingUser = await db.getUserAuth(userId);
    let tokenSecret;

    if (existingUser) {
      if (!existingUser.ownership_hash) {
        const bearer = auth.extractBearerToken(req);
        const tokenResult = await auth.verifyToken(bearer, (uid) => db.getUserSecret(uid));
        if (!tokenResult.valid || tokenResult.userId !== userId) {
          return res.status(409).json({ error: "Пользователь уже существует" });
        }
        await db.setUserOwnershipHash(userId, await security.hashPassword(ownershipKey));
      } else if (!(await security.verifyPassword(ownershipKey, existingUser.ownership_hash))) {
        return res.status(401).json({ error: "Неверный ключ владения" });
      }
      tokenSecret = existingUser.token_secret;
      await db.updateUserLastLogin(userId);
    } else {
      tokenSecret = auth.generateUserSecret();
      const ownershipHash = await security.hashPassword(ownershipKey);
      const registration = await db.registerUser(userId, tokenSecret, ownershipHash);
      if (!registration.created) {
        const winner = await db.getUserAuth(userId);
        if (!winner?.ownership_hash || !(await security.verifyPassword(ownershipKey, winner.ownership_hash))) {
          return res.status(409).json({ error: "Пользователь уже существует" });
        }
        tokenSecret = winner.token_secret;
      }
    }

    const token = auth.createToken(userId, tokenSecret);
    log("AUTH register", `user=${userId} new=${!existingUser}`);

    return res.json({ token, userId });
  } catch (err) {
    log("ERROR auth register", err.message);
    return res.status(500).json({ error: "Ошибка регистрации" });
  }
});

// POST /auth/refresh — обновить токен, если старый близок к истечению
app.post("/auth/refresh", security.authLimiter, async (req, res) => {
  const token = auth.extractBearerToken(req);
  if (!token) {
    return res.status(401).json({ error: "Токен не передан" });
  }

  const result = await auth.verifyToken(token, (uid) => db.getUserSecret(uid));
  if (!result.valid) {
    return res.status(401).json({ error: result.expired ? "Токен истёк" : "Недействительный токен" });
  }

  const canRefresh = auth.canRefreshToken(token);
  if (!canRefresh) {
    // Если токен нельзя обновить — возвращаем тот же токен (он ещё годен)
    return res.json({ token });
  }

  // Полная верификация для обновления
  try {
    const userSecret = await db.getUserSecret(result.userId);
    if (!userSecret) {
      return res.status(401).json({ error: "Пользователь не найден" });
    }

    const newToken = auth.createToken(result.userId, userSecret);
    await db.updateUserLastLogin(result.userId);
    log("AUTH refresh", `user=${result.userId}`);

    return res.json({ token: newToken, userId: result.userId });
  } catch (err) {
    log("ERROR auth refresh", err.message);
    return res.status(500).json({ error: "Ошибка обновления токена" });
  }
});

// Middleware: проверка авторизации для HTTP-запросов, которые этого требуют
async function requireAuth(req, res, next) {
  const token = auth.extractBearerToken(req);
  if (!token) {
    return res.status(401).json({ error: "Требуется авторизация" });
  }

  const result = await auth.verifyToken(token, (uid) => db.getUserSecret(uid));
  if (!result.valid) {
    return res.status(401).json({ error: result.expired ? "Токен истёк" : "Недействительный токен" });
  }

  req.authenticatedUserId = result.userId;
  next();
}

app.post("/auth/ws-ticket", requireAuth, security.authLimiter, (req, res) => {
  const ticket = crypto.randomBytes(32).toString("base64url");
  wsTickets.set(ticket, { userId: req.authenticatedUserId, createdAt: Date.now() });
  return res.json({ ticket, expiresInMs: WS_TICKET_TTL_MS });
});

app.get("/profile", requireAuth, async (req, res) => {
  const profile = await db.getUserProfile(req.authenticatedUserId);
  return profile ? res.json({ userId: profile.user_id, username: profile.username,
    nickname: profile.nickname, createdAt: profile.created_at }) : res.status(404).end();
});

app.put("/profile", requireAuth, security.authLimiter, async (req, res) => {
  const username = String(req.body?.username || "").trim().toLowerCase();
  const nickname = String(req.body?.nickname || "").trim();
  const userCheck = validation.validateUsername(username);
  const nickCheck = nickname ? validation.validateNickname(nickname) : { valid: true };
  if (!userCheck.valid) return res.status(400).json({ error: userCheck.error });
  if (!nickCheck.valid) return res.status(400).json({ error: nickCheck.error });
  try {
    await db.updateUserProfile(req.authenticatedUserId, username, nickname);
    return res.json({ userId: req.authenticatedUserId, username, nickname });
  } catch (err) {
    if (String(err.code) === "SQLITE_CONSTRAINT")
      return res.status(409).json({ error: "Имя пользователя уже занято" });
    return res.status(500).json({ error: "Ошибка обновления профиля" });
  }
});

app.get("/rooms", requireAuth, security.roomsListLimiter, async (_req, res) => {
  log("HTTP /rooms", `user=${_req.authenticatedUserId}`);
  res.json({ rooms: await activeRooms() });
});

app.post("/rooms", requireAuth, security.createRoomLimiter, async (req, res) => {
  const activeRoomCount = Object.keys(rooms).length;
  if (activeRoomCount >= MAX_TOTAL_ROOMS) {
    log(
      "HTTP /rooms rejected",
      `limit reached: ${activeRoomCount}/${MAX_TOTAL_ROOMS}`,
    );
    return res
      .status(503)
      .json({ error: "Сервер перегружен. Попробуйте позже." });
  }

  // Используем аутентифицированного пользователя как владельца.
  // ownerId из тела игнорируется — сервер сам знает, кто создаёт комнату.
  const ownerId = req.authenticatedUserId;
  const isPrivate = req.body?.isPrivate === true;
  const password = String(req.body?.password || "").trim();

  const ownerValidation = validation.validateUserId(ownerId);
  if (!ownerValidation.valid)
    return res.status(400).json({ error: ownerValidation.error });

  const requestedName = String(req.body?.name || "").trim();
  const roomNameValidation = validation.validateRoomName(
    requestedName || "Новая комната",
  );
  if (!roomNameValidation.valid)
    return res.status(400).json({ error: roomNameValidation.error });

  const existingRoomId = await activeRoomForUser(ownerId);
  if (existingRoomId) {
    log(
      "HTTP /rooms rejected",
      `owner=${ownerId} activeRoom=${existingRoomId}`,
    );
    return res
      .status(409)
      .json({ error: "owner_has_active_room", roomId: existingRoomId });
  }

  let passwordHash = null;
  if (isPrivate) {
    const passwordValidation = security.validatePassword(password);
    if (!passwordValidation.valid)
      return res.status(400).json({ error: passwordValidation.error });
    try {
      passwordHash = await security.hashPassword(password);
    } catch (err) {
      log("ERROR hashing password", err.message);
      return res.status(500).json({ error: "Ошибка создания комнаты" });
    }
  }

  const roomId = `room_${crypto.randomUUID()}`;
  const roomName = requestedName
    ? requestedName.slice(0, 80)
    : `Комната ${roomId}`;

  try {
    await db.createRoom({
      roomId,
      name: roomName,
      ownerId,
      isPrivate,
      passwordHash,
    });
    log("HTTP /rooms created", `room=${roomId} private=${isPrivate}`);
    return res.status(201).json({ roomId, name: roomName });
  } catch (err) {
    log("ERROR creating room", err.message);
    return res.status(500).json({ error: "Ошибка создания комнаты" });
  }
});

app.post(
  "/upload",
  security.uploadLimiter,
  validateUploadToken,
  (req, res, next) => {
    if (pruneRoomMedia(req.roomId, MAX_UPLOADS_PER_ROOM) >= MAX_UPLOADS_PER_ROOM) {
      return res.status(409).json({
        error: "Достигнут лимит загруженных треков комнаты",
      });
    }
    next();
  },
  upload.single("file"),
  validateUploadedAudio,
  (req, res) => {
    if (!req.file) return res.status(400).json({ error: "Файл не передан" });
    const fileUrl = createMediaUrl(req, req.file.filename);
    log(
      "HTTP /upload",
      `room=${req.roomId} user=${req.userId} file=${req.file.filename} size=${req.file.size}`,
    );
    return res
      .status(201)
      .json({ url: fileUrl, filename: req.file.filename, size: req.file.size });
  },
);

app.use((err, req, res, _next) => {
  if (req.file?.filename) deleteUploadedFile(req.file.filename);
  log("HTTP error", err.message || String(err));
  return res.status(400).json({ error: err.message || "Некорректный запрос" });
});

async function handleWsMessage(ws, raw) {
  let payload;
  try {
    payload = JSON.parse(raw.toString());
  } catch (_error) {
    return;
  }

  const state = socketState.get(ws);
  if (!state) return;
  state.lastSeen = Date.now();

  if (payload.type === "pong") {
    if (state.lastPingSentAt && state.userId)
      syncManager.recordRTT(state.userId, Date.now() - state.lastPingSentAt);
    return;
  }

  if (payload.type === "ping" && payload.clientTimestamp) {
    const result = syncManager.measureRTT(
      state.userId,
      payload.clientTimestamp,
    );
    safeSend(ws, {
      type: "pong",
      serverTimestamp: result.serverTimestamp,
      rtt: result.rtt,
    });
    return;
  }

  if (state.userId && payload.type !== "join" && payload.type !== "sync") {
    const rateLimitCheck = security.wsRateLimiter.checkLimit(state.userId);
    if (!rateLimitCheck.allowed) {
      safeSend(ws, { type: "error", message: rateLimitCheck.error });
      return;
    }
  }

  if (payload.type === "join") {
    const roomId = String(payload.roomId || "");
    const userId = String(payload.userId || "");
    let nickname = "";
    let username = "";
    const password = String(payload.password || "").trim();

    // Дожидаемся завершения асинхронной верификации токена,
    // чтобы не отклонить join из-за race condition.
    if (state._authPromise) {
      try {
        await state._authPromise;
      } catch (_) {
        // верификация упала — обрабатываем ниже как not_authenticated
      }
    }

    // Приоритет: используем аутентифицированный userId, если есть
    // Если нет — проверяем переданный userId на соответствие токену
    const effectiveUserId = state.authenticated ? state.userId : userId;

    if (!effectiveUserId) {
      return safeSend(ws, {
        type: "joinRejected",
        reason: "auth_required",
      });
    }

    // Если токен не прошёл верификацию, но userId передан — отклоняем
    if (!state.authenticated) {
      log(
        "WS join rejected",
        `room=${roomId} user=${userId} reason=not_authenticated`,
      );
      return safeSend(ws, {
        type: "joinRejected",
        reason: "auth_required",
      });
    }

    // Если аутентифицированный userId не совпадает с переданным — отклоняем
    if (state.authenticated && userId && userId !== state.userId) {
      log(
        "WS join rejected",
        `room=${roomId} user=${userId} reason=user_mismatch authUser=${state.userId}`,
      );
      return safeSend(ws, {
        type: "joinRejected",
        reason: "auth_required",
      });
    }

    const roomIdValidation = validation.validateRoomId(roomId);
    if (!roomIdValidation.valid)
      return safeSend(ws, { type: "error", message: roomIdValidation.error });
    const userIdValidation = validation.validateUserId(effectiveUserId);
    if (!userIdValidation.valid)
      return safeSend(ws, { type: "error", message: userIdValidation.error });
    const accountProfile = await db.getUserProfile(effectiveUserId);
    username = accountProfile?.username || "";
    nickname = accountProfile?.nickname || "";
    if (username) {
      const usernameValidation = validation.validateUsername(username);
      if (!usernameValidation.valid)
        return safeSend(ws, {
          type: "error",
          message: usernameValidation.error,
        });
    }
    if (nickname) {
      const nicknameValidation = validation.validateNickname(nickname);
      if (!nicknameValidation.valid)
        return safeSend(ws, {
          type: "error",
          message: nicknameValidation.error,
        });
    }

    const existingRoomId = await activeRoomForUser(effectiveUserId);
    if (existingRoomId && existingRoomId !== roomId) {
      log(
        "WS join rejected",
        `room=${roomId} user=${effectiveUserId} reason=already_in_room activeRoom=${existingRoomId}`,
      );
      return safeSend(ws, {
        type: "joinRejected",
        reason: "already_in_room",
        activeRoomId: existingRoomId,
      });
    }

    const dbRoom = await db.getRoom(roomId);
    if (!dbRoom) {
      log(
        "WS join rejected",
        `room=${roomId} user=${effectiveUserId} reason=room_not_found`,
      );
      return safeSend(ws, { type: "joinRejected", reason: "room_not_found" });
    }

    if (dbRoom.is_private === 1 && dbRoom.password_hash) {
      const passwordValid = await security.verifyPassword(
        password,
        dbRoom.password_hash,
      );
      if (!passwordValid) {
        log(
          "WS join rejected",
          `room=${roomId} user=${effectiveUserId} reason=invalid_password`,
        );
        return safeSend(ws, {
          type: "joinRejected",
          reason: "invalid_password",
        });
      }
    }

    const room = createRoomState(roomId, dbRoom);

    if (
      !room.users.includes(effectiveUserId) &&
      room.users.length >= MAX_PARTICIPANTS_PER_ROOM
    ) {
      log("WS join rejected", `room=${roomId} user=${effectiveUserId} reason=room_full`);
      return safeSend(ws, {
        type: "joinRejected",
        reason: "room_full",
        maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
      });
    }

    if (!room.users.includes(effectiveUserId)) room.users.push(effectiveUserId);
    if (nickname) room.userNicknames[effectiveUserId] = nickname;
    if (username) room.userUsernames[effectiveUserId] = username;
    if (!room.leaderId) room.leaderId = effectiveUserId;

    userCurrentRoom.set(effectiveUserId, roomId);
    roomSockets[roomId].add(ws);
    if (!userSockets.has(effectiveUserId)) userSockets.set(effectiveUserId, new Set());
    userSockets.get(effectiveUserId).add(ws);

    state.roomId = roomId;
    state.userId = effectiveUserId;
    revokeUploadToken(state.uploadToken);
    state.uploadToken = createUploadToken(roomId, effectiveUserId);

    try {
      await db.addParticipant(roomId, effectiveUserId, username, nickname);
    } catch (err) {
      log("ERROR adding participant to DB", err.message);
    }

    log("WS join", `room=${roomId} user=${effectiveUserId} users=${room.users.length}`);

    safeSend(ws, {
      type: "joinAccepted",
      roomId,
      userId: effectiveUserId,
      serverTime: Date.now(),
    });

    try {
      const chatHistory = await db.getChatHistory(roomId, 100);
      if (chatHistory.length > 0)
        safeSend(ws, { type: "chatHistory", messages: chatHistory });
    } catch (err) {
      log("ERROR fetching chat history", err.message);
    }

    safeSend(ws, { type: "roomCredentials", uploadToken: state.uploadToken });
    syncToSocket(ws, room, effectiveUserId, "join");
    await broadcastRoomUsers(roomId);
    return;
  }

  if (!state.roomId) return;
  const room = rooms[state.roomId];
  if (!room) return;

  if (state.userId) {
    try {
      await db.updateParticipantLastSeen(state.roomId, state.userId);
    } catch (_err) {
      // ignore last_seen errors
    }
  }

  if (payload.type === "play") {
    if (!requireRoomLeader(ws, room, state, "play")) return;
    const incomingTrack = String(payload.trackUrl || "").trim();
    let trackChanged = false;
    if (incomingTrack) {
      const trackValidation = validation.validateTrackUrl(incomingTrack);
      if (!trackValidation.valid)
        return safeSend(ws, { type: "error", message: trackValidation.error });
      if (!isManagedMediaUrl(incomingTrack))
        return safeSend(ws, { type: "error", message: "Разрешены только загруженные на сервер треки" });
      if (incomingTrack !== room.currentTrack) {
        room.position = 0;
        trackChanged = true;
      }
      room.currentTrack = incomingTrack;
    }
    if (!room.currentTrack)
      return safeSend(ws, { type: "error", message: "Сначала выберите трек" });

    const wasPlaying = room.isPlaying;
    room.position = normalizePosition(room.position);
    room.isPlaying = true;
    room.lastStartedAt = Date.now();
    bumpRoomState(room, {
      trackChanged,
      playbackChanged: !wasPlaying || trackChanged,
    });

    try {
      await db.updateRoomState(state.roomId, {
        currentTrack: room.currentTrack,
        isPlaying: true,
        position: room.position,
        lastStartedAt: room.lastStartedAt,
        leaderId: room.leaderId,
      });
    } catch (err) {
      log("ERROR updating room state", err.message);
    }

    log(
      "WS play",
      `room=${state.roomId} user=${state.userId} track=${redactedTrackLabel(room.currentTrack)}`,
    );
    broadcastToRoom(state.roomId, {
      type: "play",
      trackUrl: room.currentTrack,
      position: room.position,
      serverTime: Date.now(),
      leaderId: room.leaderId,
      stateVersion: room.stateVersion,
      trackVersion: room.trackVersion,
      playbackVersion: room.playbackVersion,
    });
    broadcastSyncToRoom(state.roomId, "play");
    return;
  }

  if (payload.type === "pause") {
    if (!requireRoomLeader(ws, room, state, "pause")) return;
    room.position = normalizePosition(currentRoomPosition(room));
    const wasPlaying = room.isPlaying;
    room.isPlaying = false;
    room.lastStartedAt = null;
    if (wasPlaying) bumpRoomState(room, { playbackChanged: true });

    try {
      await db.updateRoomState(state.roomId, {
        currentTrack: room.currentTrack,
        isPlaying: false,
        position: room.position,
        lastStartedAt: null,
        leaderId: room.leaderId,
      });
    } catch (err) {
      log("ERROR updating room state", err.message);
    }

    log("WS pause", `room=${state.roomId} user=${state.userId}`);
    broadcastToRoom(state.roomId, {
      type: "pause",
      position: room.position,
      serverTime: Date.now(),
      leaderId: room.leaderId,
      stateVersion: room.stateVersion,
      trackVersion: room.trackVersion,
      playbackVersion: room.playbackVersion,
    });
    broadcastSyncToRoom(state.roomId, "pause");
    return;
  }

  if (payload.type === "seek") {
    if (!requireRoomLeader(ws, room, state, "seek")) return;
    room.position = normalizePosition(payload.position);
    room.lastStartedAt = room.isPlaying ? Date.now() : null;
    bumpRoomState(room, { playbackChanged: true });

    try {
      await db.updateRoomState(state.roomId, {
        currentTrack: room.currentTrack,
        isPlaying: room.isPlaying,
        position: room.position,
        lastStartedAt: room.lastStartedAt,
        leaderId: room.leaderId,
      });
    } catch (err) {
      log("ERROR updating room state", err.message);
    }

    log(
      "WS seek",
      `room=${state.roomId} user=${state.userId} position=${room.position}`,
    );
    broadcastToRoom(state.roomId, {
      type: "seek",
      position: room.position,
      isPlaying: room.isPlaying,
      serverTime: Date.now(),
      leaderId: room.leaderId,
      stateVersion: room.stateVersion,
      trackVersion: room.trackVersion,
      playbackVersion: room.playbackVersion,
    });
    broadcastSyncToRoom(state.roomId, "seek");
    return;
  }

  if (payload.type === "chat") {
    const text = String(payload.text || "").trim();
    const chatValidation = validation.validateChatMessage(text);
    if (!chatValidation.valid)
      return safeSend(ws, { type: "error", message: chatValidation.error });

    const chatEvent = {
      type: "chat",
      text,
      userId: state.userId,
      username: room.userUsernames[state.userId] || null,
      nickname: room.userNicknames[state.userId] || null,
      timestamp: new Date().toISOString(),
    };

    try {
      await db.saveChatMessage(
        state.roomId,
        chatEvent.userId,
        chatEvent.username,
        chatEvent.nickname,
        chatEvent.text,
        chatEvent.timestamp,
      );
    } catch (err) {
      log("ERROR saving chat message", err.message);
    }

    log(
      "WS chat",
      `room=${state.roomId} user=${chatEvent.userId} length=${chatEvent.text.length}`,
    );
    broadcastToRoom(state.roomId, chatEvent);
    return;
  }

  if (payload.type === "track") {
    if (!requireRoomLeader(ws, room, state, "track")) return;
    const trackUrl = String(payload.trackUrl || "").trim();
    const trackValidation = validation.validateTrackUrl(trackUrl);
    if (!trackValidation.valid)
      return safeSend(ws, { type: "error", message: trackValidation.error });
    if (!isManagedMediaUrl(trackUrl))
      return safeSend(ws, { type: "error", message: "Разрешены только загруженные на сервер треки" });

    room.currentTrack = trackUrl;
    room.position = 0;
    room.lastStartedAt = room.isPlaying ? Date.now() : null;
    bumpRoomState(room, {
      trackChanged: true,
      playbackChanged: room.isPlaying,
    });

    try {
      await db.updateRoomState(state.roomId, {
        currentTrack: trackUrl,
        isPlaying: room.isPlaying,
        position: room.position,
        lastStartedAt: room.lastStartedAt,
        leaderId: room.leaderId,
      });
    } catch (err) {
      log("ERROR updating room state", err.message);
    }

    log(
      "WS track",
      `room=${state.roomId} user=${state.userId} track=${redactedTrackLabel(trackUrl)}`,
    );
    broadcastToRoom(state.roomId, {
      type: "track",
      trackUrl,
      userId: state.userId,
      position: room.position,
      serverTime: Date.now(),
      leaderId: room.leaderId,
      stateVersion: room.stateVersion,
      trackVersion: room.trackVersion,
      playbackVersion: room.playbackVersion,
    });
    broadcastSyncToRoom(state.roomId, "track");
    return;
  }

  if (payload.type === "sync") {
    log("WS sync request", `room=${state.roomId} user=${state.userId}`);
    syncToSocket(ws, room, state.userId, "requested");
    return;
  }

  if (payload.type === "playlistEnded") {
    if (room.leaderId === state.userId)
      await clearRoom(state.roomId, "playlist_ended");
    return;
  }

  if (payload.type === "profileUpdate") {
    const userId = state.userId;
    if (!userId) return;
    const profile = await db.getUserProfile(userId);
    const username = profile?.username || "";
    const nickname = profile?.nickname || "";
    if (username) room.userUsernames[userId] = username;
    room.userNicknames[userId] = nickname;
    log("WS profileUpdate", `room=${state.roomId} user=${userId}`);
    broadcastToRoom(state.roomId, {
      type: "profileUpdate",
      userId,
      username: username || null,
      nickname: nickname || null,
    });
  }
}

async function startServer({ installSignalHandlers = true } = {}) {
  try {
    if (process.env.NODE_ENV === "production") {
      if (ALLOWED_ORIGINS.length === 0) {
        throw new Error("RESONANSE_ALLOWED_ORIGINS is required in production");
      }
      if (!EDGE_SECRET) {
        throw new Error("RESONANSE_EDGE_SECRET is required in production");
      }
    }
    await db.initDatabase();
    log("Database initialized");
    await db.deactivateActiveRoomsOnStartup();
    await db.cleanupOldRooms(7);

    const httpServer = http.createServer(app);
    await new Promise((resolve, reject) => {
      httpServer.once("error", reject);
      httpServer.listen(HTTP_PORT, HOST, () => {
        httpServer.off("error", reject);
        console.log(`HTTP server listening on http://${HOST}:${httpServer.address().port}`);
        resolve();
      });
    });

    // --- WebSocket servers ---
    // 1) Основной WS на том же порту, что и HTTP (через Upgrade).
    // Это позволяет клиенту использовать один base URL и не думать о WS_PORT.
    const wsServers = [];
    const wss = new WebSocket.Server({
      server: httpServer,
      maxPayload: MAX_WS_PAYLOAD_BYTES,
    });
    wsServers.push(wss);
    console.log(`WebSocket server listening on ws://${HOST}:${httpServer.address().port}`);

    // 2) Legacy WS на отдельном порту (если WS_PORT отличается).
    // Если он не нужен — поставь WS_PORT равным HTTP_PORT или просто игнорируй.
    if (WS_PORT !== HTTP_PORT) {
      const legacyWss = new WebSocket.Server({
        port: WS_PORT,
        host: HOST,
        maxPayload: MAX_WS_PAYLOAD_BYTES,
      });
      wsServers.push(legacyWss);
      console.log(
        `Legacy WebSocket server listening on ws://${HOST}:${WS_PORT}`,
      );
    }

    const onWsConnection = (ws, req) => {
      if (totalWsClients(wsServers) > MAX_WS_CLIENTS) {
        ws.close(1013, "server_overloaded");
        return;
      }
      if (
        EDGE_SECRET &&
        req.headers["x-resonanse-edge-secret"] !== EDGE_SECRET
      ) {
        ws.close(1008, "policy_violation");
        return;
      }
      if (
        req.headers["x-resonanse-client"] !== "Resonanse" ||
        req.headers["x-resonanse-protocol"] !== "1"
      ) {
        ws.close(1008, "policy_violation");
        return;
      }

      // Извлекаем токен из query-параметра или заголовка
      const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
      const ticket = url.searchParams.get("ticket") || "";
      const ticketState = wsTickets.get(ticket);
      if (ticket) wsTickets.delete(ticket);

      log(
        "WS connected",
        `clients=${totalWsClients(wsServers)}`,
      );

      const state = {
        roomId: null,
        userId: null,
        authenticated: false,
        uploadToken: null,
        lastPingSentAt: null,
        lastSeen: Date.now(),
      };
      socketState.set(ws, state);

      // Асинхронно проверяем токен.
      // Сохраняем промис, чтобы join-сообщение могло дождаться результата верификации.
      if (ticketState && Date.now() - ticketState.createdAt <= WS_TICKET_TTL_MS) {
        state.userId = ticketState.userId;
        state.authenticated = true;
        state._authPromise = Promise.resolve();
        log("WS authenticated", `user=${ticketState.userId}`);
      } else {
        // Без токена — резолвим сразу, чтобы join не ждал.
        state._authPromise = Promise.resolve();
      }

      ws.on("message", async (raw, isBinary) => {
        if (isBinary) {
          safeSend(ws, { type: "error", message: "Бинарные сообщения не поддерживаются" });
          return;
        }
        try {
          await handleWsMessage(ws, raw);
        } catch (err) {
          log("WS handler error", err.message || String(err));
          safeSend(ws, { type: "error", message: "Ошибка обработки события" });
        }
      });

      ws.on("close", async () => {
        await removeUserFromRoom(ws, "disconnect");
        socketState.delete(ws);
      });
    };

    for (const server of wsServers) {
      server.on("connection", onWsConnection);
    }

    const timers = [];

    timers.push(
      setInterval(() => {
        const now = Date.now();
        for (const server of wsServers) {
          for (const ws of server.clients) {
            const state = socketState.get(ws);
            if (!state) continue;
            if (now - state.lastSeen > 60000) {
              log(
                "WS timeout terminate",
                `room=${state.roomId || "-"} user=${state.userId || "-"}`,
              );
              ws.terminate();
              continue;
            }
            state.lastPingSentAt = now;
            safeSend(ws, { type: "ping", serverTime: now });
          }
        }
      }, 30000),
    );

    timers.push(setInterval(cleanupEphemeralTokens, 60 * 60 * 1000));

    timers.push(
      setInterval(() => {
        for (const roomId of activeRoomIds())
          broadcastSyncToRoom(roomId, "periodic");
      }, SYNC_BROADCAST_INTERVAL_MS),
    );

    timers.push(
      setInterval(() => {
        const activeRoomList = activeRoomIds();
        if (activeRoomList.length === 0) {
          log("ROOMS status", "no active rooms");
          return;
        }
        log("ROOMS status", `active=${activeRoomList.length}`);
        for (const roomId of activeRoomList) {
          const room = rooms[roomId];
          if (!room) continue;
          log(
            "ROOM detail",
            `room=${roomId} users=${room.users.length} leader=${room.leaderId || "none"} playing=${room.isPlaying} stateVersion=${room.stateVersion}`,
          );
        }
      }, 300000),
    );

    timers.push(
      setInterval(async () => {
        try {
          await db.cleanupOldRooms(7);
        } catch (err) {
          log("ERROR cleaning up old rooms", err.message);
        }
      }, 86400000),
    );

    // Graceful shutdown
    let shutdownPromise = null;
    const gracefulShutdown = (signal = "PROGRAMMATIC") => {
      if (shutdownPromise) return shutdownPromise;
      shutdownPromise = (async () => {
      log(`Received ${signal}, shutting down gracefully...`);

      // Останавливаем таймеры
      for (const timer of timers) clearInterval(timer);

      // Закрываем все WebSocket соединения
      for (const server of wsServers) {
        for (const ws of server.clients) {
          safeSend(ws, { type: "shutdown", message: "Server is restarting" });
          ws.close(1001, "Server shutting down");
        }
      }

      // Даём время на отправку shutdown-сообщений
      await new Promise((resolve) => setTimeout(resolve, 500));

      // Закрываем WebSocket серверы
      await Promise.all(wsServers.map((server) => new Promise((resolve) => {
        server.close(() => resolve());
      })));

      // Закрываем HTTP сервер
      await new Promise((resolve) => httpServer.close(() => {
        log("HTTP server closed");
        resolve();
      }));

      // Закрываем БД
      try {
        await db.closeDatabase();
        log("Database closed");
      } catch (err) {
        log("ERROR closing database", err.message);
      }

      log("Shutdown complete");
      })();
      return shutdownPromise;
    };

    if (installSignalHandlers) {
      process.once("SIGTERM", () => gracefulShutdown("SIGTERM").finally(() => process.exit(0)));
      process.once("SIGINT", () => gracefulShutdown("SIGINT").finally(() => process.exit(0)));
    }
    return {
      httpServer,
      wsServers,
      port: httpServer.address().port,
      close: gracefulShutdown,
    };
  } catch (err) {
    console.error("Failed to start server:", err);
    if (installSignalHandlers) process.exit(1);
    throw err;
  }
}

if (require.main === module) {
  startServer();
}

module.exports = { app, startServer };

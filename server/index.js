// libuv's threadpool serves bcrypt AND every sqlite3 query. At the default size
// of 4, four concurrent logins (bcrypt cost 10 is ~60-100 ms each) occupy the
// entire pool and every database call in the process queues behind them. The
// value must be set before the pool is first used, i.e. before anything async
// runs — hence the very top of the entry point.
if (!process.env.UV_THREADPOOL_SIZE) {
  const cpuCount = require("os").cpus()?.length || 4;
  // Enough headroom for a burst of password hashes plus the database, capped so
  // a many-core host does not spawn a pointlessly large pool.
  process.env.UV_THREADPOOL_SIZE = String(Math.min(16, Math.max(8, cpuCount)));
}

const http = require("http");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const os = require("os");
const express = require("express");
const cors = require("cors");
const multer = require("multer");
const WebSocket = require("ws");

const db = require("./database");
const security = require("./security");
const syncManager = require("./sync");
const validation = require("./validation");
const auth = require("./auth");
const authAbuse = require("./auth_abuse");
const { CatalogService, validateCatalogMediaSecret } = require("./catalog/service");
const { ArtworkRelay } = require("./catalog/artwork_relay");
const { AudioRelay } = require("./catalog/audio_relay");
const { publicCatalogFailure, privateCatalogDiagnostic } = require("./catalog/errors");
const { probeAudioFile } = require("./media_probe");
const { MediaEgressLimiter } = require("./media_egress");
const { parsePublicOrigin, requestMediaOrigin } = require("./media_origin");
const {
  resolveProxyConfig,
  validateProductionProxyConfig,
  checkEdgeRequest,
} = require("./proxy_security");
const {
  log,
  requestContextMiddleware,
  withLogContext,
} = require("./structured_logger");

const app = express();

function positiveIntegerEnv(name, fallback) {
  const parsed = Number.parseInt(process.env[name] || String(fallback), 10);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback;
}

const HTTP_PORT = Number.parseInt(process.env.HTTP_PORT || "4444", 10);
// По умолчанию WS слушает отдельный порт (8080) для обратной совместимости.
// Но для прод/упрощения деплоя полезно держать HTTP+WS на одном порту.
// Мы поднимаем WS на том же httpServer (HTTP_PORT) и, при необходимости,
// дополнительно оставляем legacy-порт (WS_PORT), чтобы ничего не сломать.
const WS_PORT = Number.parseInt(process.env.WS_PORT || String(HTTP_PORT), 10);
const proxyConfig = resolveProxyConfig();
const HOST = proxyConfig.host;
const ALLOWED_ORIGINS = String(process.env.RESONANSE_ALLOWED_ORIGINS || "")
  .split(",")
  .map((origin) => origin.trim())
  .filter(Boolean);
const TRUST_PROXY_HOPS = proxyConfig.trustProxyHops;

const MAX_PARTICIPANTS_PER_ROOM = 4;
const MAX_TOTAL_ROOMS = 100;
const SYNC_BROADCAST_INTERVAL_MS = Number.parseInt(
  process.env.SYNC_BROADCAST_INTERVAL_MS || "2000",
  10,
);
const MAX_SYNC_POSITION_MS = 24 * 60 * 60 * 1000;
const UPLOAD_TOKEN_TTL_MS = 6 * 60 * 60 * 1000;
const MEDIA_TOKEN_TTL_MS = positiveIntegerEnv(
  "MEDIA_TOKEN_TTL_MS",
  12 * 60 * 60 * 1000,
);
const WS_TICKET_TTL_MS = 60 * 1000;
const PROTOCOL_VERSION = 1;
const MIN_SUPPORTED_PROTOCOL_VERSION = Number.parseInt(
  process.env.MIN_SUPPORTED_PROTOCOL_VERSION || "1",
  10,
);
const LATEST_APP_BUILD = process.env.LATEST_APP_BUILD || "1.0.0+6";
const UPDATE_URL =
  process.env.RESONANSE_UPDATE_URL || "https://t.me/resonanse_app";
const PUBLIC_BASE_URL = parsePublicOrigin(process.env.RESONANSE_PUBLIC_BASE_URL);
const MINIMUM_APP_BUILD = process.env.MINIMUM_APP_BUILD || "1.0.0+1";
const UPDATE_MESSAGE = process.env.RESONANSE_UPDATE_MESSAGE || null;
const CURRENT_POLICY_VERSION = String(
  process.env.RESONANSE_POLICY_VERSION || "2026-08-03",
).trim();
const GOVERNANCE_PUBLISHED =
  process.env.NODE_ENV !== "production" ||
  String(process.env.RESONANSE_GOVERNANCE_PUBLISHED || "").toLowerCase() ===
    "true";
const CATALOG_ENABLED =
  process.env.NODE_ENV !== "production" ||
  String(process.env.RESONANSE_CATALOG_ENABLED || "").toLowerCase() === "true";
const MODERATION_CATEGORIES = new Set([
  "spam",
  "harassment",
  "hate",
  "sexual_content",
  "violence",
  "illegal_content",
  "copyright",
  "other",
]);
const MODERATION_STATUSES = new Set([
  "open",
  "reviewed",
  "actioned",
  "dismissed",
]);
const MAX_WS_PAYLOAD_BYTES = 32 * 1024;
// Number.parseInt("abc") is NaN and every ">= NaN" comparison is false, which
// silently removed the connection limit; positiveIntegerEnv falls back instead.
const MAX_WS_CLIENTS = positiveIntegerEnv("MAX_WS_CLIENTS", 1000);
// One account opening sockets without limit is enough to exhaust the global cap
// and to multiply every room/chat fan-out.
const MAX_WS_CLIENTS_PER_USER = positiveIntegerEnv("MAX_WS_CLIENTS_PER_USER", 4);
// ws queues frames in memory when the peer stops reading (TCP zero-window), so
// a client that sends but never receives would grow the heap without bound.
const MAX_WS_BUFFERED_BYTES = positiveIntegerEnv(
  "MAX_WS_BUFFERED_BYTES",
  2 * 1024 * 1024,
);
const DUMMY_PASSWORD_HASH =
  "$2b$10$M/1iU5zZBMw7Z64.Qxaxl.Gy/Ex3pHr8IjYgtn/skUdqklI56vssG";
const DEFAULT_MAX_UPLOAD_FILE_BYTES = 50 * 1024 * 1024;
const MAX_UPLOAD_FILE_BYTES = positiveIntegerEnv(
  "MAX_UPLOAD_FILE_BYTES",
  DEFAULT_MAX_UPLOAD_FILE_BYTES,
);
const MAX_UPLOAD_BODY_BYTES = Math.max(
  MAX_UPLOAD_FILE_BYTES,
  positiveIntegerEnv(
    "MAX_UPLOAD_BODY_BYTES",
    MAX_UPLOAD_FILE_BYTES + 1024 * 1024,
  ),
);
const MAX_UPLOADS_PER_ROOM = positiveIntegerEnv(
  "MAX_UPLOADS_PER_ROOM",
  20,
);
const MAX_UPLOAD_STORAGE_BYTES = positiveIntegerEnv(
  "MAX_UPLOAD_STORAGE_BYTES",
  2 * 1024 * 1024 * 1024,
);
const ROOM_AUDIO_PROBE_TIMEOUT_MS = positiveIntegerEnv(
  "ROOM_AUDIO_PROBE_TIMEOUT_MS",
  15_000,
);
const MAX_ROOM_AUDIO_DURATION_MS = positiveIntegerEnv(
  "MAX_ROOM_AUDIO_DURATION_MS",
  6 * 60 * 60 * 1000,
);
const MAX_CONCURRENT_ROOM_AUDIO_PROBES = positiveIntegerEnv(
  "MAX_CONCURRENT_ROOM_AUDIO_PROBES",
  2,
);
const mediaEgressLimiter = new MediaEgressLimiter({
  maxConcurrent: positiveIntegerEnv("MEDIA_MAX_CONCURRENT", 64),
  maxConcurrentPerClient: positiveIntegerEnv("MEDIA_MAX_CONCURRENT_PER_CLIENT", 4),
  maxBytesPerClientWindow: positiveIntegerEnv(
    "MEDIA_MAX_BYTES_PER_CLIENT_WINDOW",
    512 * 1024 * 1024,
  ),
  maxBytesPerTokenWindow: positiveIntegerEnv(
    "MEDIA_MAX_BYTES_PER_TOKEN_WINDOW",
    1024 * 1024 * 1024,
  ),
  maxBytesGlobalWindow: positiveIntegerEnv(
    "MEDIA_MAX_BYTES_GLOBAL_WINDOW",
    8 * 1024 * 1024 * 1024,
  ),
  windowMs: positiveIntegerEnv("MEDIA_EGRESS_WINDOW_MS", 60 * 1000),
});

const configuredUploadsDir = String(process.env.RESONANSE_UPLOADS_DIR || "").trim();
const ownsTemporaryUploadsDir = process.env.NODE_ENV === "test" && !configuredUploadsDir;
const uploadsDir = configuredUploadsDir
  ? path.resolve(configuredUploadsDir)
  : (ownsTemporaryUploadsDir
    ? fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-uploads-"))
    : path.join(__dirname, "uploads"));
if (!fs.existsSync(uploadsDir)) {
  fs.mkdirSync(uploadsDir, { recursive: true });
}

const catalogService = new CatalogService({
  db,
  uploadsDir,
  publicBaseUrl: PUBLIC_BASE_URL,
  log,
});

// Server-side artwork relay cache. Kept inside the catalog media tree under a
// dedicated `artwork` subdirectory so deployments keep one storage root while
// the stored-MP3 cleaner (which only matches [a-f0-9]{64}.mp3) ignores it.
const artworkRelay = new ArtworkRelay({
  cacheDir: process.env.RESONANSE_CATALOG_ARTWORK_DIR ||
    path.join(catalogService.storage.rootDir, "artwork"),
  maxBytes: positiveIntegerEnv(
    "RESONANSE_CATALOG_ARTWORK_MAX_BYTES",
    256 * 1024 * 1024,
  ),
  log,
});
artworkRelay.initialize();

// Server-side remote-audio relay cache: a listener whose network cannot reach
// SoundCloud's stream CDNs downloads through the server instead. Short-lived
// HMAC-signed URLs (same secret and shape as managed catalog media) let
// just_audio fetch ranges without replaying the Bearer token.
const audioRelay = new AudioRelay({
  cacheDir: process.env.RESONANSE_CATALOG_AUDIO_DIR ||
    path.join(catalogService.storage.rootDir, "audio-relay"),
  maxBytes: positiveIntegerEnv(
    "RESONANSE_CATALOG_AUDIO_MAX_BYTES",
    2 * 1024 * 1024 * 1024,
  ),
  maxConcurrent: positiveIntegerEnv("RESONANSE_CATALOG_AUDIO_MAX_CONCURRENT", 4),
  log,
});
audioRelay.initialize();

// Signs a short-lived relay URL for a remote stream. Mirrors the managed
// media URL shape but binds the upstream stream URL (not a stored file).
function createAudioRelayUrl(req, streamUrl, { origin } = {}) {
  const expires = Math.floor(Date.now() / 1000) + 60 * 60;
  const resolvedOrigin = origin || catalogService.mediaOrigin(req);
  const signature = catalogService._sign(
    expires,
    "relay",
    AudioRelay.cacheKeyFor(streamUrl),
    resolvedOrigin,
  );
  return `${resolvedOrigin}/catalog/audio/${expires}/${signature}/${encodeURIComponent(AudioRelay.cacheKeyFor(streamUrl))}`;
}

async function resolveAudioRelayRequest({ expires, signature, cacheKey, origin }) {
  const expiry = Number(expires);
  const safeCacheKey = String(cacheKey || "");
  if (!/^[a-f0-9]{64}$/.test(safeCacheKey)) return null;
  if (!Number.isInteger(expiry) || expiry < Math.floor(Date.now() / 1000)) return null;
  const expected = catalogService._sign(expiry, "relay", safeCacheKey, origin);
  const supplied = Buffer.from(String(signature || ""));
  const calculated = Buffer.from(expected);
  if (supplied.length !== calculated.length ||
      !crypto.timingSafeEqual(supplied, calculated)) return null;
  const entry = await audioRelay.resolveByCacheKey(safeCacheKey);
  return entry || null;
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
    const extension = path.extname(req.file.filename).toLowerCase();
    const handle = await fs.promises.open(req.file.path, "r");
    try {
      const header = Buffer.alloc(16);
      const { bytesRead } = await handle.read(header, 0, header.length, 0);
      if (!hasAudioSignature(header.subarray(0, bytesRead), extension)) {
        deleteUploadedFile(req.file.filename);
        req.file = null;
        return res.status(400).json({ error: "Содержимое файла не является поддерживаемым аудио" });
      }
    } finally {
      await handle.close();
    }
    if (activeRoomAudioProbes >= MAX_CONCURRENT_ROOM_AUDIO_PROBES) {
      deleteUploadedFile(req.file.filename);
      req.file = null;
      return res.status(503).json({
        code: "upload_probe_busy",
        error: "Проверка аудиофайлов занята. Попробуйте позже.",
      });
    }
    activeRoomAudioProbes += 1;
    try {
      const audioProbeFile = req.app.locals.audioProbeFile || probeAudioFile;
      req.audioProbe = await audioProbeFile(req.file.path, extension, {
        timeoutMs: ROOM_AUDIO_PROBE_TIMEOUT_MS,
        maxDurationMs: MAX_ROOM_AUDIO_DURATION_MS,
      });
    } finally {
      activeRoomAudioProbes -= 1;
    }
    next();
  } catch (err) {
    deleteUploadedFile(req.file?.filename);
    req.file = null;
    if (err.code === "upload_audio_invalid") {
      return res.status(400).json({ code: err.code, error: err.message });
    }
    next(err);
  }
}

const rooms = {};
const roomSockets = {};
const roomOperationChains = new Map();
const quarantinedRooms = new Set();
const socketState = new Map();
// Every live socket, indexed by account. Kept in step with socketState through
// registerSocketState/unregisterSocketState so per-account limits, revocation
// and usage counting are O(sockets of that user) instead of O(all sockets).
const socketsByUser = new Map();
const userCurrentRoom = new Map();
const userSockets = new Map();
const uploadTokens = new Map();
const mediaTokens = new Map();
const wsTickets = new Map();
const activeUsers = new Map();
const activeRoomUploads = new Set();
const activeUploadGuards = new Set();
let reservedUploadBytes = 0;
let uploadStorageBytesCache = null;
let activeRoomAudioProbes = 0;
let serviceReady = false;
const ACTIVE_USER_TTL_MS = 30_000;

function sendBoundedMedia(req, res, {
  filePath,
  sizeBytes,
  tokenKey,
  cacheControl,
}) {
  let admission;
  try {
    admission = mediaEgressLimiter.admit({
      clientKey: req.ip,
      tokenKey,
      sizeBytes,
      rangeHeader: req.headers.range,
    });
  } catch (error) {
    for (const [header, value] of Object.entries(error.headers || {})) {
      res.setHeader(header, value);
    }
    return res.status(error.status || 429).json({
      code: error.code || "media_egress_limit",
      error: error.message,
    });
  }
  res.setHeader("Cache-Control", cacheControl);
  res.setHeader("Accept-Ranges", "bytes");
  const release = () => admission.release();
  res.once("finish", release);
  res.once("close", release);
  return res.sendFile(filePath);
}

function enqueueRoomOperation(roomId, operation) {
  const previous = roomOperationChains.get(roomId) || Promise.resolve();
  const current = previous.then(operation, operation);
  let tracked;
  tracked = current.finally(() => {
    if (roomOperationChains.get(roomId) === tracked) {
      roomOperationChains.delete(roomId);
    }
  });
  roomOperationChains.set(roomId, tracked);
  return tracked;
}

function nowIso() {
  return new Date().toISOString();
}

function httpError(status, message) {
  const error = new Error(message);
  error.status = status;
  return error;
}

function metricsToken() {
  return String(process.env.RESONANSE_METRICS_TOKEN || "").trim();
}

function hasMetricsAccess(req) {
  const expected = metricsToken();
  const provided = String(req.headers["x-resonanse-metrics-token"] || "");
  if (!expected || !provided) return false;
  const expectedBytes = Buffer.from(expected);
  const providedBytes = Buffer.from(provided);
  return expectedBytes.length === providedBytes.length &&
    crypto.timingSafeEqual(expectedBytes, providedBytes);
}

function moderationToken() {
  return String(process.env.RESONANSE_MODERATION_TOKEN || "").trim();
}

function hasModerationAccess(req) {
  const expected = moderationToken();
  const provided = String(req.headers["x-resonanse-moderation-token"] || "");
  if (!expected || !provided) return false;
  const expectedBytes = Buffer.from(expected);
  const providedBytes = Buffer.from(provided);
  return expectedBytes.length === providedBytes.length &&
    crypto.timingSafeEqual(expectedBytes, providedBytes);
}

function validUserId(value) {
  const userId = String(value || "").trim();
  return userId.length >= 3 && userId.length <= 128 ? userId : null;
}

function requireCatalogEnabled(_req, res, next) {
  if (CATALOG_ENABLED) return next();
  return res.status(503).json({
    code: "catalog_disabled",
    error: "Каталог отключён владельцем сервера",
  });
}

function prometheusMetrics() {
  const usage = usageStats();
  const memory = process.memoryUsage();
  const catalog = catalogService.status;
  const values = {
    resonanse_ready: serviceReady ? 1 : 0,
    resonanse_active_users: usage.activeUsers,
    resonanse_active_rooms: usage.activeRooms,
    resonanse_room_participants: usage.roomParticipants,
    resonanse_room_listeners: usage.roomListeners,
    resonanse_websocket_connections: socketState.size,
    resonanse_media_egress_active: mediaEgressLimiter.concurrent,
    resonanse_catalog_search_ready: catalog.searchReady ? 1 : 0,
    resonanse_catalog_downloader_ready: catalog.downloaderReady ? 1 : 0,
    resonanse_process_uptime_seconds: process.uptime(),
    resonanse_process_rss_bytes: memory.rss,
    resonanse_process_heap_used_bytes: memory.heapUsed,
  };
  return `${Object.entries(values)
    .map(([name, value]) => `${name} ${Number(value)}`)
    .join("\n")}\n`;
}

function asyncHandler(handler) {
  return (req, res, next) => Promise.resolve(handler(req, res, next)).catch(next);
}

async function enforcePersistentAuthRateLimit(
  req,
  res,
  operation,
  username,
) {
  try {
    await db.consumeAuthRateLimits(
      authAbuse.requestRateLimitBuckets(operation, username, req.ip),
    );
    return true;
  } catch (error) {
    if (error.code !== "AUTH_RATE_LIMIT") throw error;
    const retryAfterSeconds = Math.max(
      1,
      Math.ceil(Number(error.retryAfterMs || 1000) / 1000),
    );
    res.setHeader("Retry-After", String(retryAfterSeconds));
    res.status(429).json({
      code: "auth_rate_limited",
      error: "Слишком много попыток. Попробуйте позже.",
      retryAfterSeconds,
    });
    return false;
  }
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
  return safeSendSerialized(ws, JSON.stringify(data));
}

// Broadcasts hand the same bytes to every socket in a room, so the payload is
// serialized once by the caller instead of once per recipient.
function safeSendSerialized(ws, serialized) {
  if (ws.readyState !== WebSocket.OPEN) return false;
  // readyState alone says nothing about whether the peer is reading. A socket
  // that stalls its TCP window keeps accepting send() calls while ws buffers
  // every frame in memory, so a client that only writes could grow the heap
  // until the process dies. Terminate instead of queueing without bound.
  if (ws.bufferedAmount > MAX_WS_BUFFERED_BYTES) {
    const state = socketState.get(ws);
    log(
      "WS backpressure terminate",
      `user=${state?.userId || "-"} room=${state?.roomId || "-"} buffered=${ws.bufferedAmount}`,
    );
    ws.terminate();
    return false;
  }
  ws.send(serialized);
  return true;
}

function revokeUserWebSockets(userId, reason) {
  const sockets = socketsByUser.get(userId);
  if (!sockets) return;
  for (const socket of [...sockets]) {
    safeSend(socket, { type: "authRevoked", reason });
    socket.close(4001, reason);
  }
}

function revokeUserWsTickets(userId) {
  for (const [ticket, ticketState] of wsTickets.entries()) {
    if (ticketState.userId === userId) wsTickets.delete(ticket);
  }
}

function updateConnectedBlockCache(userId, targetUserId, blocked) {
  for (const state of socketState.values()) {
    if (state.userId !== userId) continue;
    state.blockedUserIds ??= new Set();
    if (blocked) state.blockedUserIds.add(targetUserId);
    else state.blockedUserIds.delete(targetUserId);
  }
}

function totalWsClients(servers) {
  return servers.reduce((sum, srv) => sum + (srv?.clients?.size ?? 0), 0);
}

function userWsClients(userId) {
  if (!userId) return 0;
  // socketsByUser indexes every live socket by account (registered at connect,
  // not at join), so the admission check no longer walks all sockets in the
  // process on each WebSocket handshake.
  return socketsByUser.get(userId)?.size ?? 0;
}

// Registration/teardown for the per-account socket index. It must mirror
// socketState exactly: a socket that connected but never joined a room still
// counts against MAX_WS_CLIENTS_PER_USER.
function registerSocketState(ws, state) {
  socketState.set(ws, state);
  if (!state.userId) return;
  let sockets = socketsByUser.get(state.userId);
  if (!sockets) {
    sockets = new Set();
    socketsByUser.set(state.userId, sockets);
  }
  sockets.add(ws);
}

function unregisterSocketState(ws) {
  const state = socketState.get(ws);
  socketState.delete(ws);
  if (!state?.userId) return;
  const sockets = socketsByUser.get(state.userId);
  sockets?.delete(ws);
  if (sockets && sockets.size === 0) socketsByUser.delete(state.userId);
}

function markUserActive(userId, at = Date.now()) {
  if (userId) activeUsers.set(userId, at);
}

// Cheap memo for /status and /metrics. Both are polled (clients every 15 s,
// Prometheus on its own schedule) and the answer cannot meaningfully change
// inside one second, but computing it walks activeUsers, every room's user list
// and allocates two Sets. The expiry sweep of activeUsers still runs on every
// call so the map cannot grow without bound when nobody polls.
let usageStatsCache = null;
const USAGE_STATS_CACHE_MS = 1000;

function usageStats(at = Date.now()) {
  for (const [userId, lastSeenAt] of activeUsers.entries()) {
    if (at - lastSeenAt > ACTIVE_USER_TTL_MS) activeUsers.delete(userId);
  }

  if (usageStatsCache && at - usageStatsCache.at < USAGE_STATS_CACHE_MS) {
    return usageStatsCache.value;
  }

  const activeRoomStates = activeRoomIds()
    .map((roomId) => rooms[roomId])
    .filter(Boolean);
  const roomUsers = new Set(
    activeRoomStates.flatMap((room) => room.users),
  );
  const recentUsers = new Set([...activeUsers.keys(), ...roomUsers]);
  const listeners = activeRoomStates.reduce(
    (total, room) =>
      total + (room.isPlaying && room.currentTrack ? room.users.length : 0),
    0,
  );

  const value = {
    activeUsers: recentUsers.size,
    activeRooms: activeRoomStates.length,
    roomParticipants: roomUsers.size,
    roomListeners: listeners,
  };
  usageStatsCache = { at, value };
  return value;
}

function createRoomState(roomId, dbRoom) {
  if (!rooms[roomId]) {
    rooms[roomId] = {
      roomId,
      name: dbRoom?.name || `Комната ${roomId}`,
      ownerId: dbRoom?.owner_id || null,
      isPrivate: dbRoom?.is_private === 1,
      users: [],
      userNicknames: {},
      userUsernames: {},
      // The creator owns the initial control plane even before their socket
      // joins. Otherwise the first user to connect could claim
      // leader-only play/upload/close commands.
      leaderId: dbRoom?.leader_id || dbRoom?.owner_id || null,
      currentTrack: null,
      currentTrackTitle: null,
      currentTrackArtist: null,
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
      artist: room.currentTrackArtist,
      trackTitle: room.currentTrackTitle,
      nowPlaying: room.currentTrack
        ? [room.currentTrackArtist, room.currentTrackTitle].filter(Boolean).join(" - ")
        : "",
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

function syncToSocket(ws, room, reason = "periodic") {
  const sessionId = socketState.get(ws)?.syncSessionId;
  safeSend(ws, syncManager.createSyncPayload(room, sessionId, reason));
}

function sendHeartbeatProbe(ws, state) {
  const probeId = crypto.randomUUID();
  syncManager.beginRTTProbe(state.syncSessionId, probeId);
  safeSend(ws, { type: "ping", probeId, serverTime: Date.now() });
}

function broadcastToRoom(roomId, data) {
  const sockets = roomSockets[roomId];
  if (!sockets) return;
  const serialized = JSON.stringify(data);
  for (const socket of sockets) {
    safeSendSerialized(socket, serialized);
  }
}

function broadcastChatToRoom(roomId, data) {
  const sockets = roomSockets[roomId];
  if (!sockets) return;
  const serialized = JSON.stringify(data);
  for (const socket of sockets) {
    const blockedUserIds = socketState.get(socket)?.blockedUserIds;
    if (blockedUserIds === null || blockedUserIds?.has(data.userId)) continue;
    safeSendSerialized(socket, serialized);
  }
}

function broadcastSyncToRoom(roomId, reason = "periodic") {
  const room = rooms[roomId];
  const sockets = roomSockets[roomId];
  if (!room || !sockets) return;
  // Every socket in a room receives the same state; only `rtt` differs, and it
  // is null for most sockets (no completed probe, or a stale measurement). One
  // JSON.stringify per socket re-serialized an identical payload for a whole
  // room on every play/pause/seek and every periodic tick, so both the payload
  // object and its bytes are built once per distinct rtt value.
  const serializedByRtt = new Map();
  // One snapshot for the whole room: a per-socket Date.now() would drift the
  // reported position across the loop.
  const serverTime = Date.now();
  // A null session id yields rtt: null, which is exactly the template every
  // socket shares apart from its own measurement.
  const basePayload = syncManager.createSyncPayload(room, null, reason, {
    serverTime,
  });
  for (const socket of sockets) {
    const sessionId = socketState.get(socket)?.syncSessionId;
    const rtt = sessionId ? (syncManager.getSessionRTT(sessionId) ?? null) : null;
    let serialized = serializedByRtt.get(rtt);
    if (serialized === undefined) {
      serialized = JSON.stringify(rtt === null ? basePayload : { ...basePayload, rtt });
      serializedByRtt.set(rtt, serialized);
    }
    safeSendSerialized(socket, serialized);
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
    ownerId: room.ownerId,
    ownerNickname: room.userNicknames[room.ownerId] || null,
  });

  log("ROOM state broadcast", `room=${roomId} users=${room.users.length}`);
}

async function activeRoomForUser(userId) {
  const room = await db.getUserActiveRoom(userId);
  return room ? room.room_id : null;
}

function persistentRoomState(room, changes = {}) {
  const next = { ...room, ...changes };
  return {
    currentTrack: next.currentTrack,
    isPlaying: next.isPlaying,
    position: next.position,
    lastStartedAt: next.lastStartedAt,
    leaderId: next.leaderId,
  };
}

function rejectRoomPersistence(ws, roomId, action, error) {
  log(
    "ERROR persisting room operation",
    `room=${roomId} action=${action} error=${error.message || String(error)}`,
  );
  safeSend(ws, {
    type: "error",
    code: "room_persistence_failed",
    message: "Не удалось сохранить изменение комнаты. Попробуйте снова.",
  });
}

async function persistRoomState(ws, room, changes, action) {
  try {
    await db.updateRoomState(
      room.roomId,
      persistentRoomState(room, changes),
    );
    return true;
  } catch (error) {
    rejectRoomPersistence(ws, room.roomId, action, error);
    return false;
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
  const origin = requestMediaOrigin(req, { publicOrigin: PUBLIC_BASE_URL });
  const createdAt = Date.now();
  mediaTokens.set(token, {
    filename,
    roomId,
    origin,
    createdAt,
    expiresAt: createdAt + MEDIA_TOKEN_TTL_MS,
  });
  return `${origin}/media/${token}/${encodeURIComponent(filename)}`;
}

function isMediaTokenExpired(tokenState, at = Date.now()) {
  return !tokenState || at >= tokenState.expiresAt;
}

function isMediaStateActive(tokenState, activeToken = null) {
  if (isMediaTokenExpired(tokenState)) return false;
  const room = tokenState?.roomId ? rooms[tokenState.roomId] : null;
  if (!room?.currentTrack) return false;
  // The caller may pass the room's already-extracted current token so a sweep
  // over N tokens does not re-parse the same URL N times.
  const token = activeToken !== null
    ? activeToken
    : mediaTokenFromUrl(room.currentTrack);
  if (!token) return false;
  return mediaTokens.get(token) === tokenState;
}

// Extracts the /media/<token>/<filename> token, or null when the URL is not one
// of ours.
function mediaTokenFromUrl(trackUrl) {
  try {
    const parsed = new URL(trackUrl);
    const parts = parsed.pathname.split("/").filter(Boolean);
    if (parts.length !== 3 || parts[0] !== "media") return null;
    return parts[1];
  } catch (_err) {
    return null;
  }
}

function pruneRoomMedia(roomId, targetCount) {
  // One pass over mediaTokens instead of three, and the room's current-track URL
  // is parsed once instead of once per candidate token.
  const room = rooms[roomId];
  const activeToken = room?.currentTrack
    ? (mediaTokenFromUrl(room.currentTrack) ?? "")
    : "";
  const candidates = [];
  let count = 0;
  for (const [token, state] of mediaTokens) {
    if (state.roomId !== roomId) continue;
    count += 1;
    if (!isMediaStateActive(state, activeToken)) candidates.push([token, state]);
  }
  candidates.sort((a, b) => a[1].createdAt - b[1].createdAt);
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
      !isMediaTokenExpired(mediaState) &&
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

function deleteUploadedFile(filename, attempt = 0) {
  if (!filename) return;
  const safeFilename = path.basename(filename);
  fs.unlink(path.join(uploadsDir, safeFilename), (err) => {
    if (
      err &&
      (err.code === "EBUSY" || err.code === "EPERM") &&
      attempt < 3
    ) {
      setTimeout(() => deleteUploadedFile(safeFilename, attempt + 1), 25 * (attempt + 1));
      return;
    }
    if (!err) uploadStorageBytesCache = null;
    if (err && err.code !== "ENOENT") {
      log("ERROR deleting upload", `file=${safeFilename} error=${err.message}`);
    }
  });
}

function uploadStorageBytes() {
  if (uploadStorageBytesCache !== null) {
    return uploadStorageBytesCache;
  }
  // Files still being written belong to the reservation side of the quota
  // (their full Content-Length is in reservedUploadBytes); counting their
  // partial bytes here as well refused uploads that fit with a false 507.
  const inFlight = new Set();
  for (const guard of activeUploadGuards) {
    if (!guard.committed && guard.filename) inFlight.add(guard.filename);
  }
  let total = 0;
  for (const entry of fs.readdirSync(uploadsDir, { withFileTypes: true })) {
    if (!entry.isFile() || inFlight.has(entry.name)) continue;
    try {
      total += fs.statSync(path.join(uploadsDir, entry.name)).size;
    } catch (err) {
      if (err.code !== "ENOENT") throw err;
    }
  }
  uploadStorageBytesCache = total;
  return total;
}

function releaseUploadGuard(req) {
  const guard = req.uploadGuard;
  if (!guard || guard.released) return;
  guard.requestComplete = Boolean(
    guard.requestComplete || req.complete || req.readableEnded || req.aborted,
  );
  if (
    !guard.processingComplete ||
    !guard.requestComplete ||
    !guard.transportComplete
  ) return;

  guard.released = true;
  activeUploadGuards.delete(guard);
  activeRoomUploads.delete(guard.roomId);
  reservedUploadBytes = Math.max(0, reservedUploadBytes - guard.reservedBytes);
  if (!guard.committed && guard.filename) deleteUploadedFile(guard.filename);
}

function markUploadRequestComplete(req) {
  const guard = req.uploadGuard;
  if (!guard || guard.released) return;
  guard.requestComplete = true;
  releaseUploadGuard(req);
}

function markUploadTransportComplete(req) {
  const guard = req.uploadGuard;
  if (!guard || guard.released) return;
  guard.transportComplete = true;
  releaseUploadGuard(req);
}

function replaceUploadReservationWithFileSize(req) {
  const guard = req.uploadGuard;
  if (!guard || guard.released || !req.file) return;
  reservedUploadBytes = Math.max(
    0,
    reservedUploadBytes - guard.reservedBytes + req.file.size,
  );
  guard.reservedBytes = req.file.size;
}

function validateUploadEnvelope(req, res, next) {
  if (!req.is("multipart/form-data")) {
    return res.status(415).json({
      code: "multipart_required",
      error: "Ожидается multipart/form-data",
    });
  }

  const rawContentLength = String(req.headers["content-length"] || "").trim();
  if (!/^[1-9]\d*$/.test(rawContentLength)) {
    return res.status(411).json({
      code: "content_length_required",
      error: "Для загрузки необходим корректный Content-Length",
    });
  }

  const contentLength = Number(rawContentLength);
  if (!Number.isSafeInteger(contentLength) || contentLength > MAX_UPLOAD_BODY_BYTES) {
    return res.status(413).json({
      code: "upload_body_too_large",
      error: "Размер загрузки превышает допустимый лимит",
    });
  }

  req.uploadContentLength = contentLength;
  next();
}

function reserveRoomUpload(req, res, next) {
  if (activeRoomUploads.has(req.roomId)) {
    log("HTTP /upload rejected", `room=${req.roomId} reason=upload_in_progress`);
    return res.status(409).json({
      code: "upload_in_progress",
      error: "Для этой комнаты уже выполняется загрузка",
    });
  }

  let storedBytes;
  try {
    storedBytes = uploadStorageBytes();
  } catch (err) {
    return next(err);
  }
  if (
    storedBytes + reservedUploadBytes + req.uploadContentLength >
    MAX_UPLOAD_STORAGE_BYTES
  ) {
    log(
      "HTTP /upload rejected",
      `room=${req.roomId} reason=storage_full stored=${storedBytes} reserved=${reservedUploadBytes} requested=${req.uploadContentLength}`,
    );
    return res.status(507).json({
      code: "upload_storage_full",
      error: "Хранилище загрузок заполнено",
    });
  }

  const guard = {
    roomId: req.roomId,
    reservedBytes: req.uploadContentLength,
    filename: null,
    processingComplete: true,
    requestComplete: req.complete,
    transportComplete: false,
    committed: false,
    released: false,
  };
  req.uploadGuard = guard;
  activeRoomUploads.add(req.roomId);
  activeUploadGuards.add(guard);
  reservedUploadBytes += guard.reservedBytes;

  req.once("end", () => markUploadRequestComplete(req));
  req.once("aborted", () => markUploadRequestComplete(req));
  res.once("finish", () => markUploadTransportComplete(req));
  res.once("close", () => markUploadTransportComplete(req));
  next();
}

function cleanupOrphanedUploads() {
  let removed = 0;
  for (const entry of fs.readdirSync(uploadsDir, { withFileTypes: true })) {
    if (!entry.isFile()) continue;
    fs.unlinkSync(path.join(uploadsDir, path.basename(entry.name)));
    removed += 1;
  }
  if (removed > 0) log("UPLOAD cleanup", `removed=${removed}`);
  uploadStorageBytesCache = null;
}

function cleanupEphemeralTokens() {
  const now = Date.now();
  for (const [token, tokenState] of uploadTokens.entries()) {
    if (now - tokenState.createdAt > UPLOAD_TOKEN_TTL_MS)
      uploadTokens.delete(token);
  }
  for (const [token, tokenState] of mediaTokens.entries()) {
    if (isMediaTokenExpired(tokenState, now)) {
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

function discardRoomRuntime(roomId, reason, { quarantine = false } = {}) {
  const room = rooms[roomId];
  if (quarantine) quarantinedRooms.add(roomId);
  else quarantinedRooms.delete(roomId);

  for (const userId of room?.users || []) {
    if (userCurrentRoom.get(userId) === roomId) userCurrentRoom.delete(userId);
  }

  const sockets = roomSockets[roomId] || new Set();
  for (const socket of sockets) {
    const state = socketState.get(socket);
    if (state?.userId) {
      const ownedSockets = userSockets.get(state.userId);
      ownedSockets?.delete(socket);
      if (ownedSockets && ownedSockets.size === 0) {
        userSockets.delete(state.userId);
      }
    }
    if (state) {
      revokeUploadToken(state.uploadToken);
      state.uploadToken = null;
      state.roomId = null;
    }
    safeSend(socket, { type: "roomClosed", reason });
  }

  revokeRoomMediaTokens(roomId);
  delete roomSockets[roomId];
  delete rooms[roomId];
  log(
    quarantine ? "ROOM quarantined" : "ROOM removed",
    `room=${roomId} reason=${reason}`,
  );
}

function quarantineRoom(roomId, action, error) {
  log(
    "ERROR room lifecycle persistence",
    `room=${roomId} action=${action} error=${error.message || String(error)}`,
  );
  discardRoomRuntime(roomId, "persistence_error", { quarantine: true });
}

// A quarantined room keeps its `is_active = 1` row, so `active_user_rooms` still
// points its members at a room that no longer exists in memory. Without a retry
// those accounts were locked out of every room until the process restarted.
// Retrying the deactivation is idempotent and clears both the DB row and the
// quarantine marker.
async function releaseQuarantinedRoom(roomId) {
  if (!quarantinedRooms.has(roomId)) return true;
  try {
    await db.deactivateRoom(roomId);
    quarantinedRooms.delete(roomId);
    log("ROOM quarantine released", `room=${roomId}`);
    return true;
  } catch (error) {
    log(
      "ROOM quarantine retry deferred",
      `room=${roomId} error=${error.message || String(error)}`,
    );
    return false;
  }
}

async function releaseQuarantinedRooms() {
  for (const roomId of [...quarantinedRooms]) {
    await releaseQuarantinedRoom(roomId);
  }
}

async function clearRoom(roomId, reason) {
  if (!rooms[roomId]) return false;

  try {
    await db.deactivateRoom(roomId);
  } catch (error) {
    quarantineRoom(roomId, "deactivate", error);
    return false;
  }

  discardRoomRuntime(roomId, reason);
  return true;
}

async function removeUserFromRoom(ws, reason) {
  const state = socketState.get(ws);
  if (!state || !state.roomId || !state.userId) return;

  const { roomId, userId } = state;
  const room = rooms[roomId];
  state.roomId = null;
  revokeUploadToken(state.uploadToken);
  state.uploadToken = null;

  roomSockets[roomId]?.delete(ws);
  const ownedSockets = userSockets.get(userId);
  ownedSockets?.delete(ws);
  if (ownedSockets && ownedSockets.size === 0) userSockets.delete(userId);

  const hasAnotherRoomSocket = [...(ownedSockets || [])].some(
    (socket) => socketState.get(socket)?.roomId === roomId,
  );
  if (hasAnotherRoomSocket) {
    log(
      "WS socket disconnected",
      `room=${roomId} user=${userId} membership=retained`,
    );
    return;
  }

  if (!room) {
    if (userCurrentRoom.get(userId) === roomId) userCurrentRoom.delete(userId);
    return;
  }

  const remainingUsers = room.users.filter((candidate) => candidate !== userId);
  if (remainingUsers.length === 0) {
    const emptyReason = room.leaderId === userId
      ? "leader_left_empty"
      : (reason || "empty");
    await clearRoom(roomId, emptyReason);
    return;
  }

  let newLeader = null;
  try {
    if (room.leaderId === userId) {
      newLeader = await db.removeParticipantAndTransferLeadership(
        roomId,
        userId,
        persistentRoomState(room),
      );
      if (!remainingUsers.includes(newLeader.user_id)) {
        throw new Error("Leadership successor is absent from runtime room");
      }
    } else {
      await db.removeParticipant(roomId, userId);
    }
  } catch (error) {
    quarantineRoom(roomId, "participant_leave", error);
    return;
  }

  room.users = remainingUsers;
  delete room.userUsernames[userId];
  delete room.userNicknames[userId];
  if (userCurrentRoom.get(userId) === roomId) userCurrentRoom.delete(userId);

  log(
    "WS disconnected",
    `room=${roomId} user=${userId} users=${room.users.length}`,
  );

  if (newLeader) {
    room.leaderId = newLeader.user_id;
    bumpRoomState(room);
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
  }

  await broadcastRoomUsers(roomId);
}

const roomUploadStorage = {
  _handleFile(req, file, cb) {
    const ext = path.extname(file.originalname || ".mp3").toLowerCase();
    const safeExt = allowedAudioExtensions.has(ext) ? ext : ".mp3";
    const filename = `${Date.now()}-${crypto.randomBytes(12).toString("hex")}${safeExt}`;
    const filePath = path.join(uploadsDir, filename);
    const output = fs.createWriteStream(filePath, { flags: "wx" });
    let settled = false;

    if (req.uploadGuard) req.uploadGuard.filename = filename;

    const removeAbortListener = () => req.off("aborted", onAborted);
    const fail = (err) => {
      if (settled) return;
      settled = true;
      removeAbortListener();
      const finishFailure = () => {
        fs.unlink(filePath, () => cb(err));
      };
      if (output.closed) finishFailure();
      else output.once("close", finishFailure);
      if (!output.destroyed) output.destroy();
    };
    const onAborted = () => {
      const error = httpError(400, "Загрузка была прервана");
      error.code = "upload_aborted";
      file.stream.unpipe(output);
      fail(error);
    };

    req.once("aborted", onAborted);
    output.once("error", fail);
    output.once("finish", () => {
      if (settled) return;
      settled = true;
      removeAbortListener();
      cb(null, {
        destination: uploadsDir,
        filename,
        path: filePath,
        size: output.bytesWritten,
      });
    });
    file.stream.pipe(output);
  },
  _removeFile(_req, file, cb) {
    const filePath = file.path;
    delete file.destination;
    delete file.filename;
    delete file.path;
    fs.unlink(filePath, (err) => cb(err?.code === "ENOENT" ? null : err));
  },
};

const upload = multer({
  storage: roomUploadStorage,
  limits: {
    fileSize: MAX_UPLOAD_FILE_BYTES,
    files: 1,
    // One small text part is allowed through Busboy so that a field preceding
    // the file cannot trigger Multer's late-file cleanup race. The request is
    // still rejected semantically below whenever any text field is present.
    fields: 1,
    // Busboy emits partsLimit when the counter reaches the configured value,
    // so 3 lets us observe one forbidden field plus the file, then rejects any
    // further part. The endpoint itself still accepts exactly one file only.
    parts: 3,
    fieldNameSize: MAX_UPLOAD_BODY_BYTES,
    fieldSize: MAX_UPLOAD_BODY_BYTES,
    headerPairs: 20,
  },
  fileFilter: (_req, file, cb) => {
    if (Object.keys(_req.body || {}).length > 0) {
      cb(httpError(400, "Некорректная multipart-загрузка"));
      return;
    }
    const ext = path.extname(file.originalname || "").toLowerCase();
    const mime = String(file.mimetype || "").toLowerCase();
    const isAudioMime = mime.startsWith("audio/") || mime === "application/ogg";
    if (!allowedAudioExtensions.has(ext) || !isAudioMime) {
      cb(httpError(400, "Разрешены только аудиофайлы"));
      return;
    }
    cb(null, true);
  },
});

function parseRoomUpload(req, res, next) {
  if (req.uploadGuard) req.uploadGuard.processingComplete = false;
  upload.single("file")(req, res, (err) => {
    const multipartError = !err && Object.keys(req.body || {}).length > 0
      ? httpError(400, "Некорректная multipart-загрузка")
      : err;
    if (!err && req.file) replaceUploadReservationWithFileSize(req);
    if (req.uploadGuard) req.uploadGuard.processingComplete = true;
    if (req.uploadGuard?.transportComplete) releaseUploadGuard(req);
    if (
      multipartError &&
      !req.complete &&
      !req.readableEnded &&
      !req.aborted
    ) {
      let continued = false;
      const continueAfterDrain = () => {
        if (continued) return;
        continued = true;
        req.off("end", continueAfterDrain);
        req.off("aborted", continueAfterDrain);
        next(multipartError);
      };
      req.once("end", continueAfterDrain);
      req.once("aborted", continueAfterDrain);
      req.resume();
      return;
    }
    next(multipartError);
  });
}

app.set(
  "trust proxy",
  Number.isFinite(TRUST_PROXY_HOPS) ? TRUST_PROXY_HOPS : 0,
);
app.disable("x-powered-by");
app.use(requestContextMiddleware);
app.use(
  cors({
    origin: (origin, cb) => {
      if (
        !origin ||
        ALLOWED_ORIGINS.length === 0 ||
        ALLOWED_ORIGINS.includes(origin)
      )
        return cb(null, true);
      return cb(httpError(403, "CORS origin rejected"));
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
  const edgeAdmission = checkEdgeRequest(req.headers, proxyConfig);
  if (!edgeAdmission.allowed) return res.status(404).end();
  next();
});

// Media route intentionally does not require mobile client headers: just_audio requests
// media streams itself. If RESONANSE_EDGE_SECRET is enabled, your edge/proxy must inject it.
app.get("/media/:token/:filename", async (req, res, next) => {
  const token = String(req.params.token || "");
  const filename = path.basename(String(req.params.filename || ""));
  const mediaState = mediaTokens.get(token);
  if (!mediaState || mediaState.filename !== filename)
    return res.status(404).end();
  if (isMediaTokenExpired(mediaState)) {
    deleteUploadedFile(mediaState.filename);
    mediaTokens.delete(token);
    return res.status(404).end();
  }
  const filePath = path.join(uploadsDir, filename);
  const stat = await fs.promises.stat(filePath).catch(() => null);
  if (!stat?.isFile()) return res.status(404).end();
  try {
    return sendBoundedMedia(req, res, {
      filePath,
      sizeBytes: stat.size,
      tokenKey: `room:${token}`,
      cacheControl: "private, no-store",
    });
  } catch (error) {
    return next(error);
  }
});

// Catalog URLs are signed and intentionally do not require mobile headers:
// just_audio performs the media request independently from the Dart API client.
app.get(
  "/catalog/media/:expires/:signature/:catalogId/:filename",
  asyncHandler(async (req, res) => {
    if (!CATALOG_ENABLED) return res.status(404).end();
    const origin = requestMediaOrigin(req, { publicOrigin: PUBLIC_BASE_URL });
    const asset = await catalogService.resolveMediaRequest({
      expires: req.params.expires,
      signature: req.params.signature,
      catalogId: req.params.catalogId,
      filename: req.params.filename,
      origin,
    });
    if (!asset) return res.status(404).end();
    return sendBoundedMedia(req, res, {
      filePath: asset.filePath,
      sizeBytes: asset.sizeBytes,
      tokenKey: `catalog:${req.params.catalogId}`,
      cacheControl: "private, max-age=3600",
    });
  }),
);

// Signed relay URL for a remote SoundCloud stream: the player fetches ranges
// through the server without replaying the Bearer token. The upstream URL
// itself never appears in the path — only its hash.
app.get(
  "/catalog/audio/:expires/:signature/:cacheKey",
  asyncHandler(async (req, res) => {
    if (!CATALOG_ENABLED) return res.status(404).end();
    const origin = requestMediaOrigin(req, { publicOrigin: PUBLIC_BASE_URL });
    const asset = await resolveAudioRelayRequest({
      expires: req.params.expires,
      signature: req.params.signature,
      cacheKey: req.params.cacheKey,
      origin,
    });
    if (!asset) return res.status(404).end();
    return sendBoundedMedia(req, res, {
      filePath: asset.filePath,
      sizeBytes: asset.sizeBytes,
      tokenKey: `audio-relay:${req.params.cacheKey}`,
      cacheControl: "private, max-age=0, must-revalidate",
    });
  }),
);

// Infrastructure probes are deliberately separate from /status. They expose
// no product versions or usage counters and do not require mobile headers.
app.get("/health/live", (_req, res) => {
  res.json({ ok: true });
});

app.get("/health/ready", (_req, res) => {
  res.status(serviceReady ? 200 : 503).json({ ready: serviceReady });
});

app.get("/admin/metrics", (req, res) => {
  if (!hasMetricsAccess(req)) return res.status(404).end();
  res.type("text/plain; version=0.0.4; charset=utf-8");
  return res.send(prometheusMetrics());
});

app.get("/governance", (_req, res) => res
  .status(GOVERNANCE_PUBLISHED ? 200 : 503)
  .json({
    published: GOVERNANCE_PUBLISHED,
    policyVersion: CURRENT_POLICY_VERSION,
    privacyUrl: "/governance/privacy",
    termsUrl: "/governance/terms",
    accountExportUrl: "/account/export",
    accountDeletionUrl: "/account",
  }));

app.get("/governance/privacy", (_req, res, next) => {
  if (!GOVERNANCE_PUBLISHED) return res.status(503).end();
  const documentPath = path.resolve(
    __dirname,
    "..",
    "docs",
    "PRIVACY_POLICY.md",
  );
  res.type("text/markdown; charset=utf-8");
  return res.sendFile(documentPath, (error) => {
    if (error) next(error);
  });
});

app.get("/governance/terms", (_req, res, next) => {
  if (!GOVERNANCE_PUBLISHED) return res.status(503).end();
  const documentPath = path.resolve(
    __dirname,
    "..",
    "docs",
    "TERMS_OF_USE.md",
  );
  res.type("text/markdown; charset=utf-8");
  return res.sendFile(documentPath, (error) => {
    if (error) next(error);
  });
});

app.get(
  "/admin/moderation/reports",
  asyncHandler(async (req, res) => {
    if (!hasModerationAccess(req)) return res.status(404).end();
    const status = String(req.query.status || "").trim() || null;
    if (status && !MODERATION_STATUSES.has(status)) {
      return res.status(400).json({ code: "invalid_report_status" });
    }
    const requestedLimit = Number.parseInt(String(req.query.limit || "100"), 10);
    const limit = Number.isSafeInteger(requestedLimit)
      ? Math.max(1, Math.min(requestedLimit, 500))
      : 100;
    const reports = await db.listAbuseReports({ status, limit });
    return res.json({ reports });
  }),
);

app.patch(
  "/admin/moderation/reports/:reportId",
  asyncHandler(async (req, res) => {
    if (!hasModerationAccess(req)) return res.status(404).end();
    const status = String(req.body?.status || "").trim();
    const resolutionNote = String(req.body?.resolutionNote || "").trim();
    if (!MODERATION_STATUSES.has(status) || resolutionNote.length > 500) {
      return res.status(400).json({ code: "invalid_report_resolution" });
    }
    const updated = await db.updateAbuseReport(
      req.params.reportId,
      status,
      resolutionNote || null,
    );
    return updated ? res.status(204).end() : res.status(404).end();
  }),
);

app.put(
  "/admin/moderation/users/:userId/suspension",
  asyncHandler(async (req, res) => {
    if (!hasModerationAccess(req)) return res.status(404).end();
    const userId = validUserId(req.params.userId);
    const durationHours = Number(req.body?.durationHours);
    const reason = String(req.body?.reason || "policy_violation").trim();
    if (
      !userId ||
      !Number.isFinite(durationHours) ||
      durationHours < 1 ||
      durationHours > 24 * 365 ||
      reason.length < 1 ||
      reason.length > 100
    ) {
      return res.status(400).json({ code: "invalid_suspension" });
    }
    const suspendedUntil = new Date(
      Date.now() + Math.round(durationHours * 60 * 60 * 1000),
    ).toISOString();
    const updated = await db.setUserSuspension(userId, suspendedUntil, reason);
    if (!updated) return res.status(404).end();
    revokeUserWsTickets(userId);
    revokeUserWebSockets(userId, "account_suspended");
    return res.json({ userId, suspendedUntil, reason });
  }),
);

app.delete(
  "/admin/moderation/users/:userId/suspension",
  asyncHandler(async (req, res) => {
    if (!hasModerationAccess(req)) return res.status(404).end();
    const userId = validUserId(req.params.userId);
    if (!userId) return res.status(400).json({ code: "invalid_user_id" });
    const updated = await db.clearUserSuspension(userId);
    return updated ? res.status(204).end() : res.status(404).end();
  }),
);

app.use((req, res, next) => {
  const client = String(req.headers["x-resonanse-client"] || "");
  const protocol = String(req.headers["x-resonanse-protocol"] || "");
  if (client !== "Resonanse" || protocol !== "1") return res.status(404).end();
  next();
});

app.get("/status", asyncHandler(async (req, res) => {
  const token = auth.extractBearerToken(req);
  let authenticatedUserId = null;
  if (token) {
    try {
      const result = await auth.verifyToken(token, (uid) => db.getUserSecret(uid));
      if (result.valid) {
        authenticatedUserId = result.userId;
        markUserActive(result.userId);
      }
    } catch (_err) {
      // /status remains public: an expired optional token must not hide health.
    }
  }
  // Live usage numbers describe other listeners and are reserved for
  // authenticated clients; anonymous callers get health and version gates.
  const usage = authenticatedUserId ? usageStats() : null;
  res.json({
    ok: true,
    protocolVersion: PROTOCOL_VERSION,
    minSupportedProtocolVersion: MIN_SUPPORTED_PROTOCOL_VERSION,
    latestAppBuild: LATEST_APP_BUILD,
    minimumAppBuild: MINIMUM_APP_BUILD,
    updateUrl: UPDATE_URL,
    updateMessage: UPDATE_MESSAGE,
    serverTime: Date.now(),
    catalog: catalogService.status,
    catalogEnabled: CATALOG_ENABLED,
    ...(usage || {}),
  });
}));

// --- Auth endpoints ---

// POST /auth/signup — атомарно создаёт аккаунт и профиль.
app.post("/auth/signup", security.authLimiter, async (req, res) => {
  const username = String(req.body?.username || "").trim().toLowerCase();
  let nickname = String(req.body?.nickname || "").trim();
  const password = typeof req.body?.password === "string" ? req.body.password : "";
  if (!GOVERNANCE_PUBLISHED) {
    return res.status(503).json({
      code: "governance_unavailable",
      error: "Регистрация закрыта до публикации обязательных документов",
    });
  }
  const acceptedPolicyVersion = String(
    req.body?.acceptedPolicyVersion || "",
  ).trim();
  if (
    req.body?.policyAccepted !== true ||
    acceptedPolicyVersion !== CURRENT_POLICY_VERSION
  ) {
    return res.status(400).json({
      code: "policy_acceptance_required",
      error: "Перед регистрацией примите политику конфиденциальности и условия использования",
      policyVersion: CURRENT_POLICY_VERSION,
    });
  }
  const signupAdmission = authAbuse.signupAdmission();
  if (!signupAdmission.allowed) {
    return res.status(503).json({
      code: signupAdmission.code,
      error: "Регистрация временно закрыта",
    });
  }
  const usernameCheck = validation.validateUsername(username);
  const nicknameCheck = validation.validateNickname(nickname);
  const passwordCheck = security.validateAccountPassword(password);
  if (!usernameCheck.valid) return res.status(400).json({ error: usernameCheck.error });
  if (!nicknameCheck.valid) return res.status(400).json({ error: nicknameCheck.error });
  // Персистится очищенная форма: сырое имя больше нигде не используется.
  nickname = nicknameCheck.cleaned;
  if (!passwordCheck.valid) {
    return res.status(400).json({
      code: passwordCheck.code,
      error: passwordCheck.error,
    });
  }

  try {
    if (!(await enforcePersistentAuthRateLimit(
      req,
      res,
      "signup",
      username,
    ))) return;
    const userId = `user_${crypto.randomUUID()}`;
    const tokenSecret = auth.generateUserSecret();
    const passwordHash = await security.hashAccountPassword(password);
    await db.createPasswordUser({
      userId,
      tokenSecret,
      passwordHash,
      username,
      nickname,
      acceptedPolicyVersion,
    });
    const token = auth.createToken(userId, tokenSecret);
    log("AUTH signup", `user=${userId}`);
    return res.status(201).json({
      token,
      userId,
      username,
      nickname,
      hasPassword: true,
    });
  } catch (err) {
    if (String(err.code) === "SQLITE_CONSTRAINT") {
      return res.status(409).json({
        code: "username_taken",
        error: "Имя пользователя уже занято",
      });
    }
    log("ERROR auth signup", err.message);
    return res.status(500).json({ error: "Ошибка регистрации" });
  }
});

// POST /auth/login — вход по публичному username и секретному паролю.
app.post("/auth/login", security.authLimiter, async (req, res) => {
  const username = String(req.body?.username || "").trim().toLowerCase();
  const password = typeof req.body?.password === "string" ? req.body.password : "";

  try {
    if (!(await enforcePersistentAuthRateLimit(
      req,
      res,
      "login",
      username,
    ))) return;
    const user = await db.getUserAuthByUsername(username);
    if (!user) {
      await security.verifyAccountPassword(password || "invalid", DUMMY_PASSWORD_HASH);
      return res.status(401).json({
        code: "invalid_credentials",
        error: "Неверное имя пользователя или пароль",
      });
    }
    if (!user.password_hash) {
      await security.verifyAccountPassword(password || "invalid", DUMMY_PASSWORD_HASH);
      return res.status(401).json({
        code: "invalid_credentials",
        error: "Неверное имя пользователя или пароль",
      });
    }
    if (!(await security.verifyAccountPassword(password, user.password_hash))) {
      return res.status(401).json({
        code: "invalid_credentials",
        error: "Неверное имя пользователя или пароль",
      });
    }

    await db.clearAuthRateLimits(
      authAbuse.identityRateLimitKeys("login", username),
    );

    await db.updateUserLastLogin(user.user_id);
    const token = auth.createToken(user.user_id, user.token_secret);
    log("AUTH login", `user=${user.user_id}`);
    return res.json({
      token,
      userId: user.user_id,
      username: user.username,
      nickname: user.nickname,
      hasPassword: true,
    });
  } catch (err) {
    log("ERROR auth login", err.message);
    return res.status(500).json({ error: "Ошибка входа" });
  }
});

// POST /auth/refresh — обновить токен, если старый близок к истечению
app.post("/auth/refresh", security.authLimiter, asyncHandler(async (req, res) => {
  const token = auth.extractBearerToken(req);
  if (!token) {
    return res.status(401).json({ error: "Токен не передан" });
  }

  // Secret + suspension state come from one users row: refresh used to read the
  // same row three times (verify, moderation, re-read of the secret).
  let authContext = null;
  const result = await auth.verifyToken(token, async (uid) => {
    authContext = await db.getUserAuthContext(uid);
    return authContext?.token_secret || null;
  });
  if (!result.valid) {
    return res.status(401).json({ error: result.expired ? "Токен истёк" : "Недействительный токен" });
  }

  // A suspended account must not keep extending its session, nor be told its
  // current token is still fine. Every other authenticated route already goes
  // through requireAuth's identical check.
  const moderationState = db.evaluateModerationState(authContext);
  if (!moderationState) {
    return res.status(401).json({ error: "Пользователь не найден" });
  }
  if (moderationState.suspended) {
    return res.status(403).json({
      code: "account_suspended",
      error: "Аккаунт временно заблокирован",
      suspendedUntil: moderationState.suspendedUntil,
    });
  }

  const canRefresh = auth.canRefreshToken(token);
  if (!canRefresh) {
    // Если токен нельзя обновить — возвращаем тот же токен (он ещё годен)
    return res.json({ token });
  }

  // Абсолютный предел сессии считается от первичного входа, а не от последнего
  // refresh. Иначе украденный токен продлевался бы бесконечно, а отозвать его
  // можно было только сбросом token_secret — то есть разлогином со всех
  // устройств пользователя сразу.
  if (auth.isSessionExpired(result.issuedAt)) {
    log("AUTH refresh rejected", `user=${result.userId} reason=session_max_age`);
    return res.status(401).json({
      code: "session_expired",
      error: "Срок сессии истёк, войдите заново",
    });
  }

  // Полная верификация для обновления
  try {
    const userSecret = authContext?.token_secret || null;
    if (!userSecret) {
      return res.status(401).json({ error: "Пользователь не найден" });
    }

    const newToken = auth.createToken(result.userId, userSecret, undefined, {
      issuedAt: result.issuedAt,
    });
    await db.updateUserLastLogin(result.userId);
    log("AUTH refresh", `user=${result.userId}`);

    return res.json({ token: newToken, userId: result.userId });
  } catch (err) {
    log("ERROR auth refresh", err.message);
    return res.status(500).json({ error: "Ошибка обновления токена" });
  }
}));

// Middleware: проверка авторизации для HTTP-запросов, которые этого требуют
async function requireAuth(req, res, next) {
  try {
    const token = auth.extractBearerToken(req);
    if (!token) {
      return res.status(401).json({ error: "Требуется авторизация" });
    }

    // One users row covers both the token secret and the suspension state, so
    // an authenticated request costs a single SELECT instead of two.
    let authContext = null;
    const result = await auth.verifyToken(token, async (uid) => {
      authContext = await db.getUserAuthContext(uid);
      return authContext?.token_secret || null;
    });
    if (!result.valid) {
      return res.status(401).json({ error: result.expired ? "Токен истёк" : "Недействительный токен" });
    }

    const moderationState = db.evaluateModerationState(authContext);
    if (!moderationState) {
      return res.status(401).json({ error: "Пользователь не найден" });
    }
    if (moderationState.suspended) {
      return res.status(403).json({
        code: "account_suspended",
        error: "Аккаунт временно заблокирован",
        suspendedUntil: moderationState.suspendedUntil,
      });
    }

    req.authenticatedUserId = result.userId;
    markUserActive(result.userId);
    next();
  } catch (err) {
    next(err);
  }
}

app.put("/auth/password", requireAuth, security.authLimiter, async (req, res) => {
  const password = typeof req.body?.password === "string" ? req.body.password : "";
  const currentPassword = typeof req.body?.currentPassword === "string"
    ? req.body.currentPassword
    : "";
  const passwordCheck = security.validateAccountPassword(password);
  if (!passwordCheck.valid) {
    return res.status(400).json({
      code: passwordCheck.code,
      error: passwordCheck.error,
    });
  }

  try {
    const userId = req.authenticatedUserId;
    const user = await db.getUserAuth(userId);
    if (!user) return res.status(404).json({ error: "Пользователь не найден" });
    if (user.password_hash &&
        !(await security.verifyAccountPassword(currentPassword, user.password_hash))) {
      return res.status(401).json({ error: "Неверный текущий пароль" });
    }

    const tokenSecret = auth.generateUserSecret();
    const passwordHash = await security.hashAccountPassword(password);
    const updated = await db.updatePasswordCredentials({
      userId,
      expectedPasswordHash: user.password_hash,
      expectedTokenSecret: user.token_secret,
      passwordHash,
      tokenSecret,
    });
    if (!updated) {
      return res.status(409).json({
        code: "credentials_changed",
        error: "Учётные данные уже изменились. Войдите снова.",
      });
    }
    revokeUserWsTickets(userId);
    revokeUserWebSockets(userId, "password_changed");
    const token = auth.createToken(userId, tokenSecret);
    log("AUTH password set", `user=${userId}`);
    return res.json({ token, userId, hasPassword: true });
  } catch (err) {
    log("ERROR auth password", err.message);
    return res.status(500).json({ error: "Ошибка сохранения пароля" });
  }
});

app.post("/auth/ws-ticket", requireAuth, security.authLimiter, (req, res) => {
  const ticket = crypto.randomBytes(32).toString("base64url");
  wsTickets.set(ticket, { userId: req.authenticatedUserId, createdAt: Date.now() });
  return res.json({ ticket, expiresInMs: WS_TICKET_TTL_MS });
});

app.post("/auth/logout", requireAuth, security.authLimiter, async (req, res) => {
  try {
    const userId = req.authenticatedUserId;
    activeUsers.delete(userId);
    await db.resetUserSecret(userId);
    revokeUserWsTickets(userId);
    revokeUserWebSockets(userId, "logout");
    log("AUTH logout", `user=${userId}`);
    return res.status(204).end();
  } catch (err) {
    log("ERROR auth logout", err.message);
    return res.status(500).json({ error: "Ошибка выхода" });
  }
});

app.delete("/account", requireAuth, security.authLimiter, async (req, res) => {
  const userId = req.authenticatedUserId;
  const password = typeof req.body?.password === "string" ? req.body.password : "";

  try {
    const user = await db.getUserAuth(userId);
    const passwordValid = user?.password_hash && password
      ? await security.verifyAccountPassword(password, user.password_hash)
      : false;
    if (!passwordValid) {
      return res.status(401).json({ error: "Неверный пароль" });
    }

    for (const [roomId, room] of Object.entries(rooms)) {
      if (room.ownerId === userId) {
        await enqueueRoomOperation(
          roomId,
          () => clearRoom(roomId, "account_deleted"),
        );
      }
    }
    const userRoomSockets = [...socketState.entries()]
      .filter(([, state]) => state.userId === userId)
      .map(([socket]) => socket);
    for (const socket of userRoomSockets) {
      const roomId = socketState.get(socket)?.roomId;
      if (roomId) {
        await enqueueRoomOperation(
          roomId,
          () => removeUserFromRoom(socket, "account_deleted"),
        );
      }
    }

    revokeUserWsTickets(userId);
    revokeUserWebSockets(userId, "account_deleted");
    activeUsers.delete(userId);
    const deleted = await catalogService.deleteUserData(userId);
    if (!deleted) return res.status(404).json({ error: "Пользователь не найден" });
    log("AUTH account deleted", `user=${userId}`);
    return res.status(204).end();
  } catch (err) {
    log("ERROR deleting account", err.message);
    return res.status(500).json({ error: "Ошибка удаления аккаунта" });
  }
});

app.get(
  "/account/export",
  requireAuth,
  security.authLimiter,
  asyncHandler(async (req, res) => {
    const data = await db.getUserDataExport(req.authenticatedUserId);
    if (!data) return res.status(404).json({ error: "Пользователь не найден" });
    if (data.exportOverflow) {
      return res.status(413).json({
        code: "account_export_too_large",
        error: "Экспорт слишком велик для автоматической выдачи. Обратитесь к оператору.",
      });
    }
    const exportData = { ...data };
    delete exportData.exportOverflow;
    const serialized = JSON.stringify({
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      data: exportData,
    });
    if (Buffer.byteLength(serialized, "utf8") > 8 * 1024 * 1024) {
      return res.status(413).json({
        code: "account_export_too_large",
        error: "Экспорт слишком велик для автоматической выдачи. Обратитесь к оператору.",
      });
    }
    res.setHeader(
      "Content-Disposition",
      'attachment; filename="resonanse-account-export.json"',
    );
    res.type("application/json; charset=utf-8");
    return res.send(serialized);
  }),
);

app.get(
  "/moderation/blocks",
  requireAuth,
  asyncHandler(async (req, res) => {
    const blockedUsers = await db.getBlockedUsers(req.authenticatedUserId);
    return res.json({ blockedUsers });
  }),
);

app.put(
  "/moderation/blocks/:userId",
  requireAuth,
  security.moderationLimiter,
  asyncHandler(async (req, res) => {
    const blockedUserId = validUserId(req.params.userId);
    if (!blockedUserId) {
      return res.status(400).json({ code: "invalid_user_id" });
    }
    try {
      await db.blockUser(req.authenticatedUserId, blockedUserId);
      updateConnectedBlockCache(req.authenticatedUserId, blockedUserId, true);
      return res.status(204).end();
    } catch (error) {
      if (error.code === "BLOCK_SELF") {
        return res.status(400).json({ code: "block_self", error: "Нельзя заблокировать себя" });
      }
      if (error.code === "BLOCK_TARGET_NOT_FOUND") {
        return res.status(404).json({ code: "user_not_found" });
      }
      throw error;
    }
  }),
);

app.delete(
  "/moderation/blocks/:userId",
  requireAuth,
  security.moderationLimiter,
  asyncHandler(async (req, res) => {
    const blockedUserId = validUserId(req.params.userId);
    if (!blockedUserId) {
      return res.status(400).json({ code: "invalid_user_id" });
    }
    await db.unblockUser(req.authenticatedUserId, blockedUserId);
    updateConnectedBlockCache(req.authenticatedUserId, blockedUserId, false);
    return res.status(204).end();
  }),
);

app.post(
  "/moderation/reports",
  requireAuth,
  security.moderationLimiter,
  asyncHandler(async (req, res) => {
    const category = String(req.body?.category || "").trim();
    const comment = String(req.body?.comment || "").trim();
    const reportedUserId = req.body?.reportedUserId == null
      ? null
      : validUserId(req.body.reportedUserId);
    const roomId = req.body?.roomId == null
      ? null
      : String(req.body.roomId).trim();
    const messageId = req.body?.messageId == null
      ? null
      : Number(req.body.messageId);
    if (
      !MODERATION_CATEGORIES.has(category) ||
      comment.length > 500 ||
      (req.body?.reportedUserId != null && !reportedUserId) ||
      (roomId != null && (roomId.length < 1 || roomId.length > 128)) ||
      (messageId !== null && (!Number.isSafeInteger(messageId) || messageId < 1))
    ) {
      return res.status(400).json({ code: "invalid_report" });
    }
    try {
      const report = await db.createAbuseReport({
        reporterId: req.authenticatedUserId,
        reportedUserId,
        roomId,
        messageId,
        category,
        comment: comment || null,
      });
      return res.status(201).json(report);
    } catch (error) {
      const badRequestCodes = new Set([
        "REPORT_SELF",
        "REPORT_TARGET_MISMATCH",
        "REPORT_CONTEXT_REQUIRED",
      ]);
      if (badRequestCodes.has(error.code)) {
        return res.status(400).json({ code: error.code.toLowerCase() });
      }
      if (
        error.code === "REPORT_TARGET_NOT_FOUND" ||
        error.code === "REPORT_CONTEXT_NOT_FOUND"
      ) {
        return res.status(404).json({ code: error.code.toLowerCase() });
      }
      throw error;
    }
  }),
);

app.get("/profile", requireAuth, asyncHandler(async (req, res) => {
  const profile = await db.getUserProfile(req.authenticatedUserId);
  return profile ? res.json({ userId: profile.user_id, username: profile.username,
    nickname: profile.nickname, createdAt: profile.created_at,
    acceptedPolicyVersion: profile.accepted_policy_version,
    acceptedPolicyAt: profile.accepted_policy_at,
    hasPassword: Boolean(profile.has_password) }) : res.status(404).end();
}));

app.put("/profile", requireAuth, security.authLimiter, async (req, res) => {
  const username = String(req.body?.username || "").trim().toLowerCase();
  const rawNickname = String(req.body?.nickname || "").trim();
  const userCheck = validation.validateUsername(username);
  const nickCheck = rawNickname
    ? validation.validateNickname(rawNickname)
    : { valid: true, cleaned: "" };
  if (!userCheck.valid) return res.status(400).json({ error: userCheck.error });
  if (!nickCheck.valid) return res.status(400).json({ error: nickCheck.error });
  const nickname = nickCheck.cleaned ?? "";
  try {
    await db.updateUserProfile(req.authenticatedUserId, username, nickname);
    return res.json({ userId: req.authenticatedUserId, username, nickname });
  } catch (err) {
    if (String(err.code) === "SQLITE_CONSTRAINT")
      return res.status(409).json({ error: "Имя пользователя уже занято" });
    return res.status(500).json({ error: "Ошибка обновления профиля" });
  }
});

app.get(
  "/catalog/search",
  requireCatalogEnabled,
  requireAuth,
  security.catalogSearchLimiter,
  asyncHandler(async (req, res) => {
    const query = String(req.query.q || "");
    const limit = Number.parseInt(String(req.query.limit || "20"), 10);
    const offset = Number.parseInt(String(req.query.offset || "0"), 10);
    const tracks = await catalogService.search(query, { limit, offset });
    return res.json({ tracks, provider: "soundcloud", nextOffset: tracks.nextOffset ?? null });
  }),
);

app.post(
  "/catalog/resolve-url",
  requireCatalogEnabled,
  requireAuth,
  security.catalogSearchLimiter,
  asyncHandler(async (req, res) => {
    const track = await catalogService.resolveUrl(req.body?.url);
    return res.json({ track });
  }),
);

app.post(
  "/catalog/import-url",
  requireCatalogEnabled,
  requireAuth,
  security.catalogIngestionLimiter,
  asyncHandler(async (req, res) => {
    const track = await catalogService.importUrl(
      req.body?.url,
      req.authenticatedUserId,
    );
    return res.status(track.stored ? 200 : 202).json({ track });
  }),
);

app.get(
  "/catalog/library",
  requireCatalogEnabled,
  requireAuth,
  asyncHandler(async (req, res) => {
    const library = await catalogService.getUserLibrary(
      req.authenticatedUserId,
      {
        req,
        limit: Number.parseInt(String(req.query.limit || "1000"), 10),
        offset: Number.parseInt(String(req.query.offset || "0"), 10),
      },
    );
    return res.json({ tracks: library.tracks, nextOffset: library.nextOffset });
  }),
);

app.get(
  "/catalog/tracks/:catalogId",
  requireCatalogEnabled,
  requireAuth,
  asyncHandler(async (req, res) => {
    const track = await catalogService.getTrack(req.params.catalogId, {
      req,
      userId: req.authenticatedUserId,
    });
    return track ? res.json({ track }) : res.status(404).json({ error: "Трек не найден" });
  }),
);

app.delete(
  "/catalog/tracks/:catalogId",
  requireCatalogEnabled,
  requireAuth,
  security.catalogIngestionLimiter,
  asyncHandler(async (req, res) => {
    const removed = await catalogService.remove(
      req.params.catalogId,
      req.authenticatedUserId,
    );
    return removed
      ? res.status(204).end()
      : res.status(404).json({ error: "Трек не найден в библиотеке" });
  }),
);

app.post(
  "/catalog/tracks/:catalogId/ingest",
  requireCatalogEnabled,
  requireAuth,
  security.catalogIngestionLimiter,
  asyncHandler(async (req, res) => {
    const track = await catalogService.ingest(
      req.params.catalogId,
      req.authenticatedUserId,
      { sourceUrl: req.body?.sourceUrl },
    );
    return track
      ? res.status(track.stored ? 200 : 202).json({ track })
      : res.status(404).json({ error: "Сначала найдите трек через поиск" });
  }),
);

app.post(
  "/catalog/tracks/:catalogId/play",
  requireCatalogEnabled,
  requireAuth,
  security.catalogIngestionLimiter,
  asyncHandler(async (req, res) => {
    const result = await catalogService.play(
      req.params.catalogId,
      req.authenticatedUserId,
      req,
      { sourceUrl: req.body?.sourceUrl },
    );
    if (!result) {
      return res.status(404).json({ error: "Сначала найдите трек через поиск" });
    }
    // A proxied remote stream additionally carries a signed relay URL: the
    // player on a network without direct SoundCloud access plays through the
    // server, while the direct URL remains available.
    if (result.playback?.mode === "remote" && result.playback?.url) {
      audioRelay.registerSource(result.playback.url);
      result.playback.relayUrl = createAudioRelayUrl(req, result.playback.url);
    }
    return res.json(result);
  }),
);

// Server-side artwork relay: the client fetches covers through the server when
// SoundCloud's CDN is unreachable from the listener's network. Responses are
// cached on the server and bounded by the same media egress limiter as audio.
app.get(
  "/catalog/artwork",
  requireCatalogEnabled,
  requireAuth,
  security.catalogSearchLimiter,
  asyncHandler(async (req, res, _next) => {
    const artworkUrl = String(req.query.url || "");
    const asset = await artworkRelay.resolve(artworkUrl);
    return sendBoundedMedia(req, res, {
      filePath: asset.filePath,
      sizeBytes: asset.sizeBytes,
      tokenKey: `artwork:${ArtworkRelay.cacheKeyFor(artworkUrl)}`,
      cacheControl: "private, max-age=604800",
    });
  }),
);

app.get("/rooms", requireAuth, security.roomsListLimiter, asyncHandler(async (_req, res) => {
  log("HTTP /rooms", `user=${_req.authenticatedUserId}`);
  res.json({ rooms: await activeRooms() });
}));

app.post("/rooms", requireAuth, security.createRoomLimiter, async (req, res) => {
  let activeRoomCount;
  try {
    activeRoomCount = await db.countActiveRooms();
  } catch (err) {
    log("ERROR counting active rooms", err.message);
    return res.status(500).json({ error: "Ошибка создания комнаты" });
  }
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

  let existingRoomId;
  try {
    existingRoomId = await activeRoomForUser(ownerId);
  } catch (err) {
    log("ERROR checking owner active room", err.message);
    return res.status(500).json({ error: "Ошибка создания комнаты" });
  }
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
  // Очищенная форма из валидатора, а не сырой ввод: bidi/control символы в
  // названии комнаты видны каждому участнику.
  const roomName = requestedName
    ? roomNameValidation.cleaned.slice(0, 80)
    : `Комната ${roomId}`;

  try {
    await db.createRoom({
      roomId,
      name: roomName,
      ownerId,
      isPrivate,
      passwordHash,
      maxActiveRooms: MAX_TOTAL_ROOMS,
    });
    log("HTTP /rooms created", `room=${roomId} private=${isPrivate}`);
    return res.status(201).json({ roomId, name: roomName });
  } catch (err) {
    if (err.code === "USER_ACTIVE_ROOM_CONFLICT") {
      log(
        "HTTP /rooms rejected",
        `owner=${ownerId} activeRoom=${err.activeRoomId || "unknown"}`,
      );
      return res.status(409).json({
        error: "owner_has_active_room",
        roomId: err.activeRoomId || undefined,
      });
    }
    if (err.code === "ACTIVE_ROOM_LIMIT") {
      return res
        .status(503)
        .json({ error: "Сервер перегружен. Попробуйте позже." });
    }
    log("ERROR creating room", err.message);
    return res.status(500).json({ error: "Ошибка создания комнаты" });
  }
});

app.post(
  "/upload",
  security.uploadLimiter,
  validateUploadToken,
  validateUploadEnvelope,
  reserveRoomUpload,
  (req, res, next) => {
    if (pruneRoomMedia(req.roomId, MAX_UPLOADS_PER_ROOM) >= MAX_UPLOADS_PER_ROOM) {
      return res.status(409).json({
        error: "Достигнут лимит загруженных треков комнаты",
      });
    }
    next();
  },
  parseRoomUpload,
  validateUploadedAudio,
  (req, res) => {
    if (!req.file) return res.status(400).json({ error: "Файл не передан" });
    const room = rooms[req.roomId];
    if (!room) {
      log("HTTP /upload rejected", `room=${req.roomId} reason=room_closed_during_upload`);
      return res.status(409).json({
        code: "room_closed",
        error: "Комната была закрыта во время загрузки",
      });
    }
    if (room.leaderId !== req.userId) {
      log(
        "HTTP /upload rejected",
        `room=${req.roomId} user=${req.userId} reason=leadership_changed_during_upload`,
      );
      return res.status(403).json({
        code: "leadership_changed",
        error: "Лидер комнаты изменился во время загрузки",
      });
    }
    const fileUrl = createMediaUrl(req, req.file.filename);
    if (req.uploadGuard) req.uploadGuard.committed = true;
    // Only advance a cache that is still valid. A delete during this upload
    // set it to null (a full rescan is pending); seeding it from null with just
    // this file's size would hide every other file on disk from the quota
    // check until the next invalidation.
    if (uploadStorageBytesCache !== null) uploadStorageBytesCache += req.file.size;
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
  const isCatalogRequest = req.path === "/catalog" || req.path.startsWith("/catalog/");
  const catalogFailure = isCatalogRequest ? publicCatalogFailure(err) : null;
  log(
    "HTTP error",
    isCatalogRequest
      ? `code=${catalogFailure.code} diagnostic=${privateCatalogDiagnostic(err)}`
      : (err.message || String(err)),
  );
  const requestedStatus = Number(err.status || err.statusCode);
  const status = catalogFailure?.status || (err instanceof multer.MulterError
    ? (err.code === "LIMIT_FILE_SIZE" ? 413 : 400)
    : (Number.isInteger(requestedStatus) && requestedStatus >= 400 && requestedStatus < 600
      ? requestedStatus
      : 500));
  if (catalogFailure) {
    return res.status(status).json({
      code: catalogFailure.code,
      error: catalogFailure.message,
    });
  }
  const safeServerMessages = new Set([
    "catalog_storage_full",
    "CATALOG_USER_STORAGE_LIMIT",
    "soundcloud_unavailable",
    "soundcloud_web_client_unavailable",
    "soundcloud_upstream_error",
    "upload_probe_unavailable",
  ]);
  const multerMessage = err instanceof multer.MulterError
    ? (err.code === "LIMIT_FILE_SIZE"
      ? "Файл превышает допустимый размер"
      : "Некорректная multipart-загрузка")
    : null;
  const message = multerMessage || (status >= 500 && !safeServerMessages.has(err.code)
    ? "Внутренняя ошибка сервера"
    : (err.message || "Некорректный запрос"));
  return res.status(status).json({ error: message });
});

async function handleWsMessage(ws, raw) {
  const state = socketState.get(ws);
  if (!state) return;
  state.lastSeenAtMonotonic = syncManager.monotonicNow();

  const rateLimitCheck = security.wsRateLimiter.checkLimit(
    state.userId || state.rateLimitKey,
  );
  if (!rateLimitCheck.allowed) {
    safeSend(ws, { type: "error", message: rateLimitCheck.error });
    return;
  }

  let payload;
  try {
    payload = JSON.parse(raw.toString());
  } catch (_error) {
    state.protocolViolations += 1;
    safeSend(ws, { type: "error", message: "Некорректное WebSocket-сообщение" });
    if (state.protocolViolations >= 3) ws.close(1008, "invalid_messages");
    return;
  }
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    state.protocolViolations += 1;
    safeSend(ws, { type: "error", message: "Некорректное WebSocket-сообщение" });
    if (state.protocolViolations >= 3) ws.close(1008, "invalid_messages");
    return;
  }

  if (payload.type === "pong") {
    const probeId = String(payload.probeId || "");
    if (probeId) {
      syncManager.completeRTTProbe(state.syncSessionId, probeId);
    }
    return;
  }

  if (payload.type === "ping") {
    safeSend(ws, {
      type: "pong",
      serverTimestamp: Date.now(),
      probeId: payload.probeId || null,
      rtt: null,
    });
    return;
  }

  const operationRoomId = payload.type === "join"
    ? String(payload.roomId || "")
    : state.roomId;
  if (!operationRoomId) return;
  return enqueueRoomOperation(
    operationRoomId,
    () => handleRoomWsMessage(ws, state, payload, operationRoomId),
  );
}

async function handleRoomWsMessage(ws, state, payload, operationRoomId) {
  if (state.closed) return;
  if (payload.type !== "join" && state.roomId !== operationRoomId) return;

  if (payload.type === "join") {
    // Rate limit: не более 5 join за 60 секунд на пользователя
    if (state.userId) {
      const joinLimit = security.wsRateLimiter.checkJoinLimit(state.userId);
      if (!joinLimit.allowed) {
        return safeSend(ws, { type: "error", message: joinLimit.error });
      }
    }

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
    if (quarantinedRooms.has(roomId)) {
      // Retry the failed deactivation instead of refusing forever: the original
      // failure may have been transient, and the caller is asking for this exact
      // room.
      const released = await releaseQuarantinedRoom(roomId);
      log(
        "WS join rejected",
        `room=${roomId} user=${effectiveUserId} reason=room_quarantined released=${released}`,
      );
      return safeSend(ws, {
        type: "joinRejected",
        reason: released ? "room_not_found" : "server_error",
      });
    }
    let accountProfile;
    try {
      accountProfile = await db.getUserProfile(effectiveUserId);
    } catch (err) {
      log("ERROR fetching join profile", err.message);
      return safeSend(ws, { type: "joinRejected", reason: "server_error" });
    }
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
      // Строки, сохранённые до добавления чистки, всё ещё содержат bidi/control
      // символы. Комната раздаёт этот никнейм всем участникам, поэтому он
      // чистится и на чтении, а не только на записи.
      nickname = nicknameValidation.cleaned;
    }

    let existingRoomId;
    try {
      existingRoomId = await activeRoomForUser(effectiveUserId);
      // The stale membership may point at a quarantined room. Clearing it here
      // is what stops a persistence failure from locking the account out of
      // every room until the process restarts.
      if (existingRoomId &&
          existingRoomId !== roomId &&
          quarantinedRooms.has(existingRoomId) &&
          await releaseQuarantinedRoom(existingRoomId)) {
        existingRoomId = await activeRoomForUser(effectiveUserId);
      }
    } catch (err) {
      log("ERROR checking join active room", err.message);
      return safeSend(ws, { type: "joinRejected", reason: "server_error" });
    }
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

    let dbRoom;
    try {
      dbRoom = await db.getRoom(roomId);
    } catch (err) {
      log("ERROR fetching room for join", err.message);
      return safeSend(ws, { type: "joinRejected", reason: "server_error" });
    }
    if (!dbRoom || dbRoom.is_active !== 1) {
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

    try {
      await db.addParticipant(roomId, effectiveUserId, username, nickname, {
        maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
      });
    } catch (err) {
      if (err.code === "USER_ACTIVE_ROOM_CONFLICT") {
        log(
          "WS join rejected",
          `room=${roomId} user=${effectiveUserId} reason=already_in_room ` +
            `activeRoom=${err.activeRoomId || "unknown"}`,
        );
        return safeSend(ws, {
          type: "joinRejected",
          reason: "already_in_room",
          activeRoomId: err.activeRoomId || undefined,
        });
      }
      if (err.code === "ROOM_FULL") {
        return safeSend(ws, {
          type: "joinRejected",
          reason: "room_full",
          maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
        });
      }
      if (err.code === "ROOM_NOT_ACTIVE") {
        return safeSend(ws, { type: "joinRejected", reason: "room_not_found" });
      }
      log("ERROR adding participant to DB", err.message);
      return safeSend(ws, { type: "joinRejected", reason: "server_error" });
    }

    const room = createRoomState(roomId, dbRoom);
    if (!room.users.includes(effectiveUserId)) room.users.push(effectiveUserId);
    if (nickname) room.userNicknames[effectiveUserId] = nickname;
    if (username) room.userUsernames[effectiveUserId] = username;
    // Legacy/hand-crafted rows may have no owner. Fresh rooms always use the
    // authenticated owner as their initial leader in createRoomState().
    if (!room.leaderId) room.leaderId = room.ownerId || effectiveUserId;

    userCurrentRoom.set(effectiveUserId, roomId);
    roomSockets[roomId].add(ws);
    if (!userSockets.has(effectiveUserId)) userSockets.set(effectiveUserId, new Set());
    userSockets.get(effectiveUserId).add(ws);

    state.roomId = roomId;
    state.userId = effectiveUserId;
    revokeUploadToken(state.uploadToken);
    state.uploadToken = createUploadToken(roomId, effectiveUserId);

    log("WS join", `room=${roomId} user=${effectiveUserId} users=${room.users.length}`);

    try {
      const blockedUsers = await db.getBlockedUsers(effectiveUserId);
      state.blockedUserIds = new Set(
        blockedUsers.map((blocked) => blocked.user_id),
      );
    } catch (err) {
      // Chat remains fail-closed for this socket. Playback and room control do
      // not need to fail because the block-list read is unavailable.
      state.blockedUserIds = null;
      log("ERROR fetching block list", err.message);
    }

    safeSend(ws, {
      type: "joinAccepted",
      roomId,
      userId: effectiveUserId,
      serverTime: Date.now(),
    });
    sendHeartbeatProbe(ws, state);

    try {
      const chatHistory = await db.getChatHistory(roomId, 100, effectiveUserId);
      if (chatHistory.length > 0)
        safeSend(ws, { type: "chatHistory", messages: chatHistory });
    } catch (err) {
      log("ERROR fetching chat history", err.message);
    }

    safeSend(ws, { type: "roomCredentials", uploadToken: state.uploadToken });
    syncToSocket(ws, room, "join");
    await broadcastRoomUsers(roomId);
    return;
  }

  if (!state.roomId) return;
  const room = rooms[state.roomId];
  if (!room) return;

  // last_seen_at used to be UPDATEd here on every non-join frame (sync, chat,
  // play, pause, seek). No query reads that column, so each frame paid an
  // autocommit transaction — a WAL fsync at synchronous=FULL — for nothing.
  // Liveness already lives in memory: state.lastSeenAtMonotonic drives the
  // heartbeat sweep and markUserActive() runs for every inbound message.

  if (payload.type === "requestUploadToken") {
    if (!requireRoomLeader(ws, room, state, "requestUploadToken")) return;
    revokeUploadToken(state.uploadToken);
    state.uploadToken = createUploadToken(state.roomId, state.userId);
    safeSend(ws, {
      type: "roomCredentials",
      uploadToken: state.uploadToken,
    });
    log(
      "WS upload credentials refreshed",
      `room=${state.roomId} user=${state.userId}`,
    );
    return;
  }

  if (payload.type === "transferLeadership") {
    if (!requireRoomLeader(ws, room, state, "transferLeadership")) return;
    const targetUserId = String(payload.targetUserId || "").trim();
    const targetValidation = validation.validateUserId(targetUserId);
    if (!targetValidation.valid) {
      return safeSend(ws, {
        type: "error",
        code: "invalid_leader_target",
        message: "Некорректный участник для передачи лидерства",
      });
    }
    if (!room.users.includes(targetUserId)) {
      return safeSend(ws, {
        type: "error",
        code: "leader_target_not_in_room",
        message: "Передать лидерство можно только участнику комнаты",
      });
    }
    if (targetUserId === room.leaderId) return;

    const oldLeaderId = room.leaderId;
    const persisted = await persistRoomState(
      ws,
      room,
      { leaderId: targetUserId },
      "transferLeadership",
    );
    if (!persisted) return;
    room.leaderId = targetUserId;
    bumpRoomState(room);
    broadcastToRoom(state.roomId, {
      type: "leaderChanged",
      oldLeaderId,
      newLeaderId: room.leaderId,
      reason: "transferred",
      transferredBy: state.userId,
    });
    broadcastSyncToRoom(state.roomId, "leader_transferred");
    log(
      "ROOM leader transferred explicitly",
      `room=${state.roomId} oldLeader=${oldLeaderId} newLeader=${room.leaderId}`,
    );
    return;
  }

  if (payload.type === "play") {
    if (!requireRoomLeader(ws, room, state, "play")) return;
    const incomingTrack = String(payload.trackUrl || "").trim();
    const titleValidation = validation.validateTrackMetadata(
      payload.trackTitle,
      "Название трека",
    );
    const artistValidation = validation.validateTrackMetadata(
      payload.trackArtist,
      "Исполнитель",
    );
    if (!titleValidation.valid)
      return safeSend(ws, { type: "error", message: titleValidation.error });
    if (!artistValidation.valid)
      return safeSend(ws, { type: "error", message: artistValidation.error });
    let nextCurrentTrack = room.currentTrack;
    let nextTrackTitle = room.currentTrackTitle;
    let nextTrackArtist = room.currentTrackArtist;
    let trackChanged = false;
    if (incomingTrack) {
      const trackValidation = validation.validateTrackUrl(incomingTrack);
      if (!trackValidation.valid)
        return safeSend(ws, { type: "error", message: trackValidation.error });
      if (!isManagedMediaUrl(incomingTrack) &&
          !(await catalogService.isManagedMediaUrl(incomingTrack)))
        return safeSend(ws, { type: "error", message: "Разрешены только загруженные на сервер треки" });
      if (incomingTrack !== room.currentTrack) {
        trackChanged = true;
        nextTrackTitle = titleValidation.cleaned;
        nextTrackArtist = artistValidation.cleaned;
      }
      nextCurrentTrack = incomingTrack;
    }
    if (Object.prototype.hasOwnProperty.call(payload, "trackTitle"))
      nextTrackTitle = titleValidation.cleaned;
    if (Object.prototype.hasOwnProperty.call(payload, "trackArtist"))
      nextTrackArtist = artistValidation.cleaned;
    if (!nextCurrentTrack)
      return safeSend(ws, { type: "error", message: "Сначала выберите трек" });

    const changes = {
      currentTrack: nextCurrentTrack,
      currentTrackTitle: nextTrackTitle,
      currentTrackArtist: nextTrackArtist,
      position: trackChanged
      ? 0
        : normalizePosition(currentRoomPosition(room)),
      isPlaying: true,
      lastStartedAt: Date.now(),
    };
    const persisted = await persistRoomState(ws, room, changes, "play");
    if (!persisted) return;

    Object.assign(room, changes);
    bumpRoomState(room, {
      trackChanged,
      playbackChanged: true,
    });

    log(
      "WS play",
      `room=${state.roomId} user=${state.userId} track=${redactedTrackLabel(room.currentTrack)}`,
    );
    broadcastToRoom(state.roomId, {
      type: "play",
      trackUrl: room.currentTrack,
      trackTitle: room.currentTrackTitle,
      trackArtist: room.currentTrackArtist,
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
    const changes = {
      position: normalizePosition(currentRoomPosition(room)),
      isPlaying: false,
      lastStartedAt: null,
    };
    const wasPlaying = room.isPlaying;
    const persisted = await persistRoomState(ws, room, changes, "pause");
    if (!persisted) return;

    Object.assign(room, changes);
    if (wasPlaying) bumpRoomState(room, { playbackChanged: true });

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
    const changes = {
      position: normalizePosition(payload.position),
      lastStartedAt: room.isPlaying ? Date.now() : null,
    };
    const persisted = await persistRoomState(ws, room, changes, "seek");
    if (!persisted) return;

    Object.assign(room, changes);
    bumpRoomState(room, { playbackChanged: true });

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
      text: chatValidation.cleaned,
      userId: state.userId,
      username: room.userUsernames[state.userId] || null,
      nickname: room.userNicknames[state.userId] || null,
      timestamp: new Date().toISOString(),
    };

    try {
      chatEvent.messageId = await db.saveChatMessage(
        state.roomId,
        chatEvent.userId,
        chatEvent.username,
        chatEvent.nickname,
        chatEvent.text,
        chatEvent.timestamp,
      );
    } catch (err) {
      rejectRoomPersistence(ws, state.roomId, "chat", err);
      return;
    }

    log(
      "WS chat",
      `room=${state.roomId} user=${chatEvent.userId} length=${chatEvent.text.length}`,
    );
    broadcastChatToRoom(state.roomId, chatEvent);
    return;
  }

  if (payload.type === "track") {
    if (!requireRoomLeader(ws, room, state, "track")) return;
    const trackUrl = String(payload.trackUrl || "").trim();
    const trackValidation = validation.validateTrackUrl(trackUrl);
    if (!trackValidation.valid)
      return safeSend(ws, { type: "error", message: trackValidation.error });
    if (!isManagedMediaUrl(trackUrl) &&
        !(await catalogService.isManagedMediaUrl(trackUrl)))
      return safeSend(ws, { type: "error", message: "Разрешены только загруженные на сервер треки" });
    const titleValidation = validation.validateTrackMetadata(
      payload.trackTitle,
      "Название трека",
    );
    const artistValidation = validation.validateTrackMetadata(
      payload.trackArtist,
      "Исполнитель",
    );
    if (!titleValidation.valid)
      return safeSend(ws, { type: "error", message: titleValidation.error });
    if (!artistValidation.valid)
      return safeSend(ws, { type: "error", message: artistValidation.error });

    const changes = {
      currentTrack: trackUrl,
      currentTrackTitle: titleValidation.cleaned,
      currentTrackArtist: artistValidation.cleaned,
      position: 0,
      lastStartedAt: room.isPlaying ? Date.now() : null,
    };
    const persisted = await persistRoomState(ws, room, changes, "track");
    if (!persisted) return;

    Object.assign(room, changes);
    bumpRoomState(room, {
      trackChanged: true,
      playbackChanged: room.isPlaying,
    });

    log(
      "WS track",
      `room=${state.roomId} user=${state.userId} track=${redactedTrackLabel(trackUrl)}`,
    );
    broadcastToRoom(state.roomId, {
      type: "track",
      trackUrl,
      trackTitle: room.currentTrackTitle,
      trackArtist: room.currentTrackArtist,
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
    syncToSocket(ws, room, "requested");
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
    // Как и на join: чистим на чтении, чтобы никнейм, записанный до добавления
    // проверки, не разошёлся по комнате в исходном виде.
    const nickname = validation.stripUnsafeDisplayChars(profile?.nickname || "");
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

async function startServer({
  installSignalHandlers = true,
  audioProbeFile = probeAudioFile,
} = {}) {
  let databaseInitAttempted = false;
  let databaseStarted = false;
  serviceReady = false;
  try {
    app.locals.audioProbeFile = audioProbeFile;
    authAbuse.validateAuthAbuseConfig(authAbuse.config);
    if (process.env.NODE_ENV === "production") {
      validateProductionProxyConfig(proxyConfig);
      if (ALLOWED_ORIGINS.length === 0) {
        throw new Error("RESONANSE_ALLOWED_ORIGINS is required in production");
      }
      if (!PUBLIC_BASE_URL) {
        throw new Error("RESONANSE_PUBLIC_BASE_URL is required in production");
      }
      const configuredMetricsToken = metricsToken();
      if (configuredMetricsToken && configuredMetricsToken.length < 32) {
        throw new Error(
          "RESONANSE_METRICS_TOKEN must contain at least 32 characters",
        );
      }
      if (moderationToken().length < 32) {
        throw new Error(
          "RESONANSE_MODERATION_TOKEN must contain at least 32 characters",
        );
      }
      if (!CURRENT_POLICY_VERSION) {
        throw new Error("RESONANSE_POLICY_VERSION is required in production");
      }
      validateCatalogMediaSecret(process.env.RESONANSE_CATALOG_MEDIA_SECRET, {
        production: true,
        catalogEnabled: CATALOG_ENABLED,
      });
    }
    databaseInitAttempted = true;
    await db.initDatabase();
    databaseStarted = true;
    log("Database initialized");
    await db.cleanupAuthRateLimits();
    await db.cleanupAbuseReports();
    await db.cleanupCatalogIngestionJobs();
    cleanupOrphanedUploads();
    if (CATALOG_ENABLED) await catalogService.initialize();
    await db.deactivateActiveRoomsOnStartup();
    await db.cleanupOldRooms(7);
    serviceReady = true;

    const httpServer = http.createServer(app);
    await new Promise((resolve, reject) => {
      httpServer.once("error", reject);
      httpServer.listen(HTTP_PORT, HOST, () => {
        httpServer.off("error", reject);
        log(
          "HTTP server listening",
          `address=http://${HOST}:${httpServer.address().port}`,
        );
        resolve();
      });
    });

    // --- WebSocket servers ---
    // 1) Основной WS на том же порту, что и HTTP (через Upgrade).
    // Это позволяет клиенту использовать один base URL и не думать о WS_PORT.
    const wsServers = [];
    const socketCleanupPromises = new Set();
    let pendingWsAdmissions = 0;
    const pendingWsAdmissionsByUser = new Map();
    const verifyWsClient = ({ req }, done) => {
      try {
        if (totalWsClients(wsServers) + pendingWsAdmissions >= MAX_WS_CLIENTS) {
          done(false, 503, "WebSocket capacity reached");
          return;
        }
        if (!checkEdgeRequest(req.headers, proxyConfig).allowed) {
          done(false, 403, "Forbidden");
          return;
        }
        if (
          req.headers["x-resonanse-client"] !== "Resonanse" ||
          req.headers["x-resonanse-protocol"] !== "1"
        ) {
          done(false, 400, "Unsupported client protocol");
          return;
        }

        const url = new URL(
          req.url || "/",
          `http://${req.headers.host || "localhost"}`,
        );
        const ticket = url.searchParams.get("ticket") || "";
        const ticketState = wsTickets.get(ticket);
        if (
          !ticketState ||
          Date.now() - ticketState.createdAt > WS_TICKET_TTL_MS
        ) {
          if (ticket) wsTickets.delete(ticket);
          done(false, 401, "Valid WebSocket ticket required");
          return;
        }

        // The per-account cap is checked before the ticket is consumed: tickets
        // are short-lived and rate-limited, and a client with stale sockets
        // used to burn one per rejected attempt until it had none left to
        // reconnect with. A rejected ticket stays valid until its TTL or its
        // first successful admission; it is still single-use.
        const pendingForUser = pendingWsAdmissionsByUser.get(ticketState.userId) || 0;
        if (
          userWsClients(ticketState.userId) + pendingForUser >= MAX_WS_CLIENTS_PER_USER
        ) {
          log("WS admission rejected", `user=${ticketState.userId} reason=per_user_limit`);
          done(false, 429, "Too many connections for this account");
          return;
        }
        wsTickets.delete(ticket);
        req.resonanseWsUserId = ticketState.userId;
        pendingWsAdmissions += 1;
        pendingWsAdmissionsByUser.set(ticketState.userId, pendingForUser + 1);
        let admissionReleased = false;
        req.resonanseReleaseAdmission = () => {
          if (admissionReleased) return;
          admissionReleased = true;
          pendingWsAdmissions = Math.max(0, pendingWsAdmissions - 1);
          const remaining = (pendingWsAdmissionsByUser.get(ticketState.userId) || 1) - 1;
          if (remaining > 0) {
            pendingWsAdmissionsByUser.set(ticketState.userId, remaining);
          } else {
            pendingWsAdmissionsByUser.delete(ticketState.userId);
          }
        };
        req.socket.once("close", req.resonanseReleaseAdmission);
        done(true);
      } catch (error) {
        log("WS admission error", error.message || String(error));
        done(false, 400, "Invalid WebSocket request");
      }
    };
    const wss = new WebSocket.Server({
      server: httpServer,
      maxPayload: MAX_WS_PAYLOAD_BYTES,
      verifyClient: verifyWsClient,
    });
    wsServers.push(wss);
    log(
      "WebSocket server listening",
      `address=ws://${HOST}:${httpServer.address().port}`,
    );

    // 2) Legacy WS на отдельном порту (если WS_PORT отличается).
    // Если он не нужен — поставь WS_PORT равным HTTP_PORT или просто игнорируй.
    if (WS_PORT !== HTTP_PORT) {
      const legacyWss = new WebSocket.Server({
        port: WS_PORT,
        host: HOST,
        maxPayload: MAX_WS_PAYLOAD_BYTES,
        verifyClient: verifyWsClient,
      });
      wsServers.push(legacyWss);
      log(
        "Legacy WebSocket server listening",
        `address=ws://${HOST}:${WS_PORT}`,
      );
    }

    const onWsConnection = (ws, req) => {
      withLogContext({ connectionId: crypto.randomUUID() }, () => {
        req.resonanseReleaseAdmission?.();

      log(
        "WS connected",
        `clients=${totalWsClients(wsServers)}`,
      );

      const state = {
        roomId: null,
        userId: req.resonanseWsUserId,
        authenticated: true,
        uploadToken: null,
        syncSessionId: crypto.randomUUID(),
        lastSeenAtMonotonic: syncManager.monotonicNow(),
        closed: false,
        messageChain: Promise.resolve(),
        rateLimitKey: `socket:${crypto.randomUUID()}`,
        protocolViolations: 0,
        // Null is fail-closed for chat until the account block list is loaded.
        blockedUserIds: null,
      };
      registerSocketState(ws, state);

      markUserActive(state.userId);
      state._authPromise = Promise.resolve();
      log("WS authenticated", `user=${state.userId}`);

      ws.on("message", (raw, isBinary) => {
        if (isBinary) {
          safeSend(ws, { type: "error", message: "Бинарные сообщения не поддерживаются" });
          state.protocolViolations += 1;
          if (state.protocolViolations >= 3) ws.close(1008, "invalid_messages");
          return;
        }
        if (state.userId) markUserActive(state.userId);
        state.messageChain = state.messageChain
          .then(() => {
            if (state.closed) return undefined;
            return handleWsMessage(ws, raw);
          })
          .catch((err) => {
            log("WS handler error", err.message || String(err));
            safeSend(ws, { type: "error", message: "Ошибка обработки события" });
          });
      });

      ws.on("close", () => {
        const cleanup = (async () => {
          state.closed = true;
          await state.messageChain;
          const roomId = state.roomId;
          if (roomId) {
            await enqueueRoomOperation(
              roomId,
              () => removeUserFromRoom(ws, "disconnect"),
            );
          }
          syncManager.removeSession(state.syncSessionId);
          unregisterSocketState(ws);
        })().catch((err) => {
          log("WS cleanup error", err.message || String(err));
          syncManager.removeSession(state.syncSessionId);
          unregisterSocketState(ws);
        });
        socketCleanupPromises.add(cleanup);
        cleanup.finally(() => socketCleanupPromises.delete(cleanup));
      });

        ws.on("error", (err) => {
          log("WS socket error", err.message || String(err));
        });
      });
    };

    for (const server of wsServers) {
      server.on("connection", onWsConnection);
    }

    const timers = [];

    timers.push(
      setInterval(() => {
        const now = syncManager.monotonicNow();
        for (const server of wsServers) {
          for (const ws of server.clients) {
            const state = socketState.get(ws);
            if (!state) continue;
            if (now - state.lastSeenAtMonotonic > 60000) {
              log(
                "WS timeout terminate",
                `room=${state.roomId || "-"} user=${state.userId || "-"}`,
              );
              ws.terminate();
              continue;
            }
            sendHeartbeatProbe(ws, state);
          }
        }
      }, 30000),
    );

    // WS tickets live for WS_TICKET_TTL_MS (60s), so an hourly sweep let a
    // flood of never-used tickets sit in memory for up to an hour. Admission
    // re-validates everything anyway; this is just honest garbage collection.
    timers.push(setInterval(cleanupEphemeralTokens, 2 * 60 * 1000));

    timers.push(
      setInterval(() => {
        // A paused room's sync payload is identical every tick, so re-sending it
        // every 2s only burns battery and radio on every listener's phone. The
        // client still hears from the server through the heartbeat probe, and
        // any actual state change broadcasts immediately.
        for (const roomId of activeRoomIds()) {
          if (rooms[roomId]?.isPlaying) broadcastSyncToRoom(roomId, "periodic");
        }
      }, SYNC_BROADCAST_INTERVAL_MS),
    );

    timers.push(
      setInterval(() => {
        // Retry any room whose deactivation failed, so a transient DB error
        // cannot keep its members locked out until the next restart.
        releaseQuarantinedRooms().catch((err) => {
          log("ERROR releasing quarantined rooms", err.message || String(err));
        });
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
          await db.cleanupAuthRateLimits();
          // Abuse-report retention used to run only at startup, so a
          // long-running process never enforced it.
          await db.cleanupAbuseReports();
          // Terminal ingestion jobs had no retention at all.
          await db.cleanupCatalogIngestionJobs();
          // Refresh sqlite_stat1 after the day's deletions so the planner keeps
          // choosing the right index instead of falling back to a scan.
          await db.optimizeDatabase();
        } catch (err) {
          log("ERROR running database cleanup", err.message);
        }
      }, 86400000),
    );

    let checkpointRunning = false;
    timers.push(setInterval(async () => {
      if (checkpointRunning) return;
      checkpointRunning = true;
      try {
        const result = await db.checkpointWal("PASSIVE");
        if (result.busy !== 0) {
          log("SQLite checkpoint deferred", `busy=${result.busy}`);
        }
      } catch (err) {
        log("ERROR running SQLite checkpoint", err.message);
      } finally {
        checkpointRunning = false;
      }
    }, db.getSqliteProfile().checkpointIntervalMs));

    // Graceful shutdown
    let shutdownPromise = null;
    const gracefulShutdown = (signal = "PROGRAMMATIC") => {
      if (shutdownPromise) return shutdownPromise;
      serviceReady = false;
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

      // WebSocket.Server waits for transport closure, but EventEmitter does
      // not await our async room/database cleanup handlers. Drain them before
      // closing SQLite so shutdown cannot write into a closed connection.
      while (socketCleanupPromises.size > 0) {
        await Promise.allSettled([...socketCleanupPromises]);
      }
      while (roomOperationChains.size > 0) {
        await Promise.allSettled([...roomOperationChains.values()]);
      }

      // Закрываем HTTP сервер
      await new Promise((resolve) => httpServer.close(() => {
        log("HTTP server closed");
        resolve();
      }));

      // Закрываем БД
      try {
        await catalogService.shutdown();
      } catch (err) {
        log("ERROR closing catalog", err.message);
      }
      try {
        await db.closeDatabase();
        log("Database closed");
      } catch (err) {
        log("ERROR closing database", err.message);
      }

      if (ownsTemporaryUploadsDir) {
        try {
          fs.rmSync(uploadsDir, { recursive: true, force: true });
        } catch (err) {
          log("ERROR cleaning temporary uploads", err.message);
        }
      }

      log("Shutdown complete");
      })();
      return shutdownPromise;
    };

    if (installSignalHandlers) {
      process.once("SIGTERM", () => gracefulShutdown("SIGTERM").finally(() => process.exit(0)));
      process.once("SIGINT", () => gracefulShutdown("SIGINT").finally(() => process.exit(0)));
      // A stray throw outside a request handler (a library emitting "error"
      // without a listener, a late callback) otherwise terminates the process
      // with no log line and no chance to checkpoint SQLite. Fail loudly, flush
      // state, then exit non-zero so the supervisor restarts a clean process.
      const fatal = (kind) => (error) => {
        log(
          `ERROR ${kind}`,
          error?.stack || error?.message || String(error),
        );
        const abort = setTimeout(() => process.exit(1), 5000);
        abort.unref();
        gracefulShutdown(kind.toUpperCase()).finally(() => process.exit(1));
      };
      process.once("uncaughtException", fatal("uncaughtException"));
      process.once("unhandledRejection", fatal("unhandledRejection"));
    }
    return {
      httpServer,
      wsServers,
      port: httpServer.address().port,
      close: gracefulShutdown,
    };
  } catch (err) {
    serviceReady = false;
    log("ERROR server startup", err.message || String(err));
    if (databaseInitAttempted) {
      try {
        if (databaseStarted) await catalogService.shutdown();
      } catch (shutdownError) {
        log(
          "ERROR stopping catalog after startup failure",
          shutdownError.message || String(shutdownError),
        );
      }
      try {
        await db.closeDatabase();
      } catch (closeError) {
        log(
          "ERROR closing database after startup failure",
          closeError.message || String(closeError),
        );
      }
    }
    if (installSignalHandlers) process.exit(1);
    throw err;
  }
}

if (require.main === module) {
  startServer();
}

module.exports = {
  app,
  startServer,
  // Exported for tests: the backpressure guard and the connection caps are
  // pure policy that should be verifiable without standing up a server.
  safeSend,
  wsLimits: {
    maxClients: MAX_WS_CLIENTS,
    maxClientsPerUser: MAX_WS_CLIENTS_PER_USER,
    maxBufferedBytes: MAX_WS_BUFFERED_BYTES,
  },
};

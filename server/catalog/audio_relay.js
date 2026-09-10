const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const DEFAULT_MAX_BYTES = 2 * 1024 * 1024 * 1024;
const DEFAULT_MAX_STREAM_BYTES = 200 * 1024 * 1024;
const DEFAULT_TTL_MS = 6 * 60 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 30_000;
const DEFAULT_MAX_CONCURRENT = 4;
// A saturated relay must fail fast instead of parking listeners forever: the
// client request has its own timeout, so an unbounded wait only produces
// requests nobody is listening for any more.
const DEFAULT_MAX_PENDING = 32;
const DEFAULT_PENDING_TIMEOUT_MS = 20_000;
// Signed-key -> upstream index cap. Each entry is a 64-char key plus a CDN URL
// in memory and a tiny sidecar on disk; 4096 covers far more distinct tracks
// than a day of listening on one server while keeping both bounded.
const DEFAULT_MAX_SOURCE_ENTRIES = 4096;

// SoundCloud progressive/HLS stream CDNs — the same egress allowlist the
// client enforces. Anything else would turn the relay into an open proxy.
const STREAM_HOSTS = new Set([
  "sndcdn.com",
  "playback.media-streaming.soundcloud.cloud",
]);

function isAllowedStreamUrl(value) {
  try {
    const parsed = new URL(String(value));
    if (parsed.protocol !== "https:" || parsed.username || parsed.password) return false;
    return STREAM_HOSTS.has(parsed.hostname) || parsed.hostname.endsWith(".sndcdn.com");
  } catch (_err) {
    return false;
  }
}

function audioError(status, code, message) {
  const error = new Error(message);
  error.status = status;
  error.code = code;
  return error;
}

function extensionForContentType(contentType) {
  const type = String(contentType || "").split(";")[0].trim().toLowerCase();
  switch (type) {
    case "audio/mpeg":
    case "audio/mp3":
      return "mp3";
    case "audio/mp4":
      return "m4a";
    case "audio/aac":
      return "aac";
    case "audio/ogg":
    case "application/ogg":
      return "ogg";
    default:
      return "";
  }
}

/**
 * Server-side relay + cache for remote SoundCloud audio streams.
 *
 * A listener whose network cannot reach SoundCloud's stream CDNs asks the
 * server to relay the audio: the server downloads the stream with its own
 * network into a content-addressed cache and serves byte ranges to the
 * player, which supports seeking without buffering the whole file client-side.
 *
 * Security mirrors the catalog media route: allowlisted upstream hosts only,
 * bounded download size, concurrency caps, hash-based filenames (no
 * caller-controlled path segments), and LRU eviction with a byte budget.
 */
class AudioRelay {
  constructor({
    cacheDir,
    maxBytes = DEFAULT_MAX_BYTES,
    ttlMs = DEFAULT_TTL_MS,
    maxStreamBytes = DEFAULT_MAX_STREAM_BYTES,
    maxConcurrent = DEFAULT_MAX_CONCURRENT,
    maxPendingFetches = DEFAULT_MAX_PENDING,
    pendingTimeoutMs = DEFAULT_PENDING_TIMEOUT_MS,
    maxSourceEntries = DEFAULT_MAX_SOURCE_ENTRIES,
    fetchImpl = globalThis.fetch,
    log = () => {},
    now = Date.now,
  } = {}) {
    if (!cacheDir) throw new Error("AudioRelay requires a cache directory");
    this.cacheDir = path.resolve(cacheDir);
    this.maxBytes = maxBytes;
    this.ttlMs = ttlMs;
    this.maxStreamBytes = maxStreamBytes;
    this.maxConcurrent = maxConcurrent;
    this.maxPendingFetches = maxPendingFetches;
    this.pendingTimeoutMs = pendingTimeoutMs;
    this.maxSourceEntries = Math.max(1, Number(maxSourceEntries) || 1);
    this.fetchImpl = fetchImpl;
    this.log = log;
    this.now = now;
    this.entries = new Map(); // cacheKey -> { filePath, contentType, sizeBytes, expiresAt, atime, sourceUrl }
    // Running total of entries' sizeBytes. Summing the map inside the eviction
    // loop condition made eviction O(n^2) over a cache holding thousands of
    // files; every insert and delete goes through _trackEntry/_untrackEntry.
    this._cacheBytes = 0;
    this.inFlight = new Map(); // cacheKey -> Promise
    this.activeFetches = 0;
    this.pendingQueue = [];
    // Signed-URL key -> upstream source, seeded by registerSource() so a relay
    // URL can be served before its first download.
    this.sourceByKey = new Map();
  }

  initialize() {
    fs.mkdirSync(this.cacheDir, { recursive: true });
    this._reindex();
  }

  get cacheBytes() {
    return this._cacheBytes;
  }

  _trackEntry(cacheKey, entry) {
    const previous = this.entries.get(cacheKey);
    if (previous) this._cacheBytes -= previous.sizeBytes;
    this.entries.set(cacheKey, entry);
    this._cacheBytes += entry.sizeBytes;
  }

  _untrackEntry(cacheKey) {
    const entry = this.entries.get(cacheKey);
    if (!entry) return null;
    this.entries.delete(cacheKey);
    this._cacheBytes = Math.max(0, this._cacheBytes - entry.sizeBytes);
    return entry;
  }

  get cachedFileCount() {
    return this.entries.size;
  }

  /**
   * Resolves an asset by its cache key (the signed URL carries only the hash,
   * never the upstream stream URL). When the entry expired or was evicted,
   * the cached-file sidecar index supplies the source URL for a re-fetch.
   */
  async resolveByCacheKey(cacheKey) {
    const safeKey = String(cacheKey || "");
    if (!/^[a-f0-9]{64}$/.test(safeKey)) return null;
    const cached = this._getCached(safeKey);
    if (cached) return cached;
    const registered = this.sourceByKey.get(safeKey);
    if (registered) return this.resolve(registered);
    const sourceUrl = await this._readSourceSidecar(safeKey);
    if (!sourceUrl) return null;
    return this.resolve(sourceUrl);
  }

  /**
   * Seeds the key -> source mapping for a stream the server is about to hand
   * out as a signed relay URL. The player may hit that URL before any download
   * happened; without the mapping the first request would 404.
   *
   * An explicit [cacheKey] may be supplied when the key was derived from the
   * stream URL (the normal case); re-registering an existing key with a
   * different source is refused so a signed URL can never be redirected to
   * another upstream.
   */
  registerSource(sourceUrl, cacheKey = null) {
    const source = String(sourceUrl || "").trim();
    if (!isAllowedStreamUrl(source)) return false;
    const key = cacheKey || AudioRelay.cacheKeyFor(source);
    if (!/^[a-f0-9]{64}$/.test(key)) return false;
    const known = this.sourceByKey.get(key);
    if (known && known !== source) return false;
    if (known === source) {
      // Re-signing a track that keeps being played marks its key as recently
      // used (Map keeps insertion order, so re-inserting moves it to the end).
      this.sourceByKey.delete(key);
      this.sourceByKey.set(key, source);
      return true;
    }
    this.sourceByKey.set(key, source);
    // Persist immediately: a restart between signing and the player's request
    // must not lose the mapping.
    this._queueSidecarOp(() =>
      fs.promises.writeFile(this._sourceSidecarPath(key), source, "utf8"));
    this._evictSourceIndex();
    return true;
  }

  /**
   * Keeps the signed-key index bounded. Every remote /play registers a key, so
   * without a cap the map and its `<key>.src` sidecars grew for the whole
   * uptime of the process. Least recently registered keys go first; their
   * sidecars go with them, which pairs the index with the signed URLs' own
   * expiry: a listener whose URL outlived the index simply requests /play
   * again. Cached media is untouched here — the byte-budget LRU owns it.
   */
  _evictSourceIndex() {
    while (this.sourceByKey.size > this.maxSourceEntries) {
      const oldestKey = this.sourceByKey.keys().next().value;
      this.sourceByKey.delete(oldestKey);
      this._queueSidecarOp(() => fs.promises.unlink(this._sourceSidecarPath(oldestKey)));
    }
  }

  // Sidecar writes and unlinks are serialised: the thread pool does not keep
  // fs operations in order, so an eviction's unlink could otherwise land before
  // the registration's write and leave the evicted key's sidecar behind.
  _queueSidecarOp(operation) {
    this._sidecarQueue = (this._sidecarQueue || Promise.resolve())
      .then(operation)
      .catch(() => {});
    return this._sidecarQueue;
  }

  /** Resolves once every queued sidecar write/unlink has settled. */
  flushSourceIndex() {
    return this._sidecarQueue || Promise.resolve();
  }

  // Sidecar `<key>.src` files survive LRU eviction of the media file and let
  // a signed relay URL re-fetch its upstream even after the cache dropped it.
  _sourceSidecarPath(cacheKey) {
    return this._contained(this.cacheDir, `${cacheKey}.src`);
  }

  async _writeSourceSidecar(cacheKey, sourceUrl) {
    await fs.promises.writeFile(
      this._sourceSidecarPath(cacheKey),
      String(sourceUrl),
      "utf8",
    ).catch(() => {});
  }

  async _readSourceSidecar(cacheKey) {
    const raw = await fs.promises.readFile(
      this._sourceSidecarPath(cacheKey),
      "utf8",
    ).catch(() => null);
    const value = String(raw || "").trim();
    return isAllowedStreamUrl(value) ? value : null;
  }

  /**
   * Returns { filePath, contentType, sizeBytes } for a remote stream URL,
   * downloading and caching it on miss. Concurrent requests for the same
   * stream share one upstream fetch.
   */
  async resolve(rawUrl) {
    const source = String(rawUrl || "").trim();
    if (!isAllowedStreamUrl(source)) {
      throw audioError(400, "catalog_audio_rejected", "Недопустимый адрес аудиопотока");
    }
    const cacheKey = AudioRelay.cacheKeyFor(source);
    const cached = this._getCached(cacheKey);
    if (cached) return cached;

    const inFlight = this.inFlight.get(cacheKey);
    if (inFlight) return inFlight;

    const operation = this._fetchAndStore(source, cacheKey).finally(() => {
      this.inFlight.delete(cacheKey);
    });
    this.inFlight.set(cacheKey, operation);
    return operation;
  }

  static cacheKeyFor(source) {
    return crypto.createHash("sha256").update(String(source), "utf8").digest("hex");
  }

  _getCached(cacheKey) {
    const entry = this.entries.get(cacheKey);
    if (!entry) return null;
    if (this.now() > entry.expiresAt) {
      this._untrackEntry(cacheKey);
      fs.promises.unlink(entry.filePath).catch(() => {});
      return null;
    }
    entry.atime = this.now();
    return {
      filePath: entry.filePath,
      contentType: entry.contentType,
      sizeBytes: entry.sizeBytes,
    };
  }

  async _fetchAndStore(source, cacheKey) {
    await this._acquireFetchSlot();
    let response;
    try {
      response = await this.fetchImpl(source, {
        headers: { accept: "audio/mpeg,audio/mp4,audio/aac,audio/ogg,*/*;q=0.1" },
        redirect: "error",
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
    } catch (error) {
      this._releaseFetchSlot();
      throw this._upstreamError(error);
    }

    const contentType = String(response.headers?.get?.("content-type") || "")
      .split(";")[0].trim().toLowerCase();
    const extension = extensionForContentType(contentType);
    if (!response.ok || !extension) {
      this._releaseFetchSlot();
      if (!response.ok) throw this._upstreamErrorStatus(response.status);
      throw audioError(502, "catalog_audio_invalid", "Поток не является аудио");
    }
    const declaredLength = Number(response.headers?.get?.("content-length"));
    if (Number.isFinite(declaredLength) && declaredLength > this.maxStreamBytes) {
      this._releaseFetchSlot();
      throw audioError(502, "catalog_audio_invalid", "Поток слишком большой");
    }

    // Stream to disk with a hard byte cap so a hostile upstream cannot fill
    // the disk through the relay.
    const filePath = this._contained(this.cacheDir, `${cacheKey}.${extension}`);
    const temporaryPath = `${filePath}.tmp-${process.pid}-${Date.now()}`;
    try {
      await this._writeStream(response.body, temporaryPath, this.maxStreamBytes);
    } catch (error) {
      this._releaseFetchSlot();
      await fs.promises.unlink(temporaryPath).catch(() => {});
      throw error;
    }
    try {
      await fs.promises.rename(temporaryPath, filePath);
    } catch (error) {
      this._releaseFetchSlot();
      await fs.promises.unlink(temporaryPath).catch(() => {});
      throw error;
    }
    this._releaseFetchSlot();
    const stat = await fs.promises.stat(filePath);
    await this._writeSourceSidecar(cacheKey, source);
    this._remember(cacheKey, {
      filePath,
      contentType,
      sizeBytes: stat.size,
      sourceUrl: source,
    });
    return {
      filePath,
      contentType,
      sizeBytes: stat.size,
    };
  }

  _writeStream(body, targetPath, maxBytes) {
    return new Promise((resolve, reject) => {
      const writeBytes = (bytes) => {
        if (bytes.length === 0 || bytes.length > maxBytes) {
          reject(audioError(502, "catalog_audio_invalid", "Поток слишком большой"));
          return;
        }
        fs.promises.writeFile(targetPath, bytes).then(resolve, reject);
      };
      // Non-streaming body (Buffer from a test double or a buffered response):
      // consume it directly; Node Buffers have no arrayBuffer() method.
      if (body == null) {
        reject(audioError(502, "catalog_audio_invalid", "Пустой поток"));
        return;
      }
      if (typeof Buffer !== "undefined" && Buffer.isBuffer(body)) {
        writeBytes(body);
        return;
      }
      if (typeof body.arrayBuffer === "function") {
        body.arrayBuffer().then(
          (buffer) => writeBytes(Buffer.from(buffer)),
          reject,
        );
        return;
      }
      if (typeof body.getReader !== "function") {
        reject(audioError(502, "catalog_audio_invalid", "Пустой поток"));
        return;
      }
      const reader = body.getReader();
      const output = fs.createWriteStream(targetPath);
      let received = 0;
      let settled = false;
      const fail = (error) => {
        if (settled) return;
        settled = true;
        output.destroy();
        reject(error);
      };
      output.on("error", fail);
      const pump = () => {
        reader.read().then(({ done, value }) => {
          if (settled) return;
          if (done) {
            if (received === 0) {
              fail(audioError(502, "catalog_audio_invalid", "Пустой поток"));
              return;
            }
            settled = true;
            output.end(() => resolve());
            return;
          }
          received += value.length;
          if (received > maxBytes) {
            fail(audioError(502, "catalog_audio_invalid", "Поток слишком большой"));
            return;
          }
          output.write(value, pump);
        }, fail);
      };
      pump();
    });
  }

  _remember(cacheKey, { filePath, contentType, sizeBytes, sourceUrl }) {
    this._trackEntry(cacheKey, {
      filePath,
      contentType,
      sizeBytes,
      expiresAt: this.now() + this.ttlMs,
      atime: this.now(),
      sourceUrl: sourceUrl || null,
    });
    this._evictToBudget();
  }

  _evictToBudget() {
    if (this._cacheBytes <= this.maxBytes) return;
    const ordered = [...this.entries.entries()].sort(
      (a, b) => a[1].atime - b[1].atime,
    );
    for (const [key, entry] of ordered) {
      if (this._cacheBytes <= this.maxBytes) break;
      this._untrackEntry(key);
      fs.promises.unlink(entry.filePath).catch(() => {});
    }
  }

  _acquireFetchSlot() {
    if (this.activeFetches < this.maxConcurrent) {
      this.activeFetches += 1;
      return Promise.resolve();
    }
    // The wait itself is bounded: without a deadline a saturated relay queued
    // every listener indefinitely, and the caller's own request timeout had
    // already expired by the time a slot opened.
    if (this.pendingQueue.length >= this.maxPendingFetches) {
      return Promise.reject(audioError(
        503,
        "catalog_audio_busy",
        "Сервер занят загрузкой аудио, попробуйте ещё раз",
      ));
    }
    return new Promise((resolve, reject) => {
      const waiter = { resolve, reject, timer: null };
      waiter.timer = setTimeout(() => {
        const index = this.pendingQueue.indexOf(waiter);
        if (index >= 0) this.pendingQueue.splice(index, 1);
        reject(audioError(
          503,
          "catalog_audio_busy",
          "Сервер занят загрузкой аудио, попробуйте ещё раз",
        ));
      }, this.pendingTimeoutMs);
      waiter.timer.unref?.();
      this.pendingQueue.push(waiter);
    });
  }

  _releaseFetchSlot() {
    const next = this.pendingQueue.shift();
    if (next) {
      if (next.timer) clearTimeout(next.timer);
      next.resolve();
    } else {
      this.activeFetches = Math.max(0, this.activeFetches - 1);
    }
  }

  _upstreamError(cause) {
    const error = new Error("Не удалось получить аудиопоток");
    error.status = 502;
    error.code = "catalog_audio_unavailable";
    error.cause = cause;
    return error;
  }

  _upstreamErrorStatus(status) {
    const error = new Error("Не удалось получить аудиопоток");
    error.status = 502;
    error.code = "catalog_audio_unavailable";
    error.upstreamStatus = Number(status);
    return error;
  }

  // Rebuilds the in-memory index from disk so restarts keep warm entries.
  _reindex() {
    this.entries.clear();
    this._cacheBytes = 0;
    for (const entry of fs.readdirSync(this.cacheDir, { withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const match = /^([a-f0-9]{64})\.(mp3|m4a|aac|ogg)$/.exec(entry.name);
      if (!match) continue;
      const filePath = this._contained(this.cacheDir, entry.name);
      let stat;
      try {
        stat = fs.statSync(filePath);
      } catch (_err) {
        continue;
      }
      if (!stat.isFile() || stat.size <= 0) continue;
      if (this.now() - stat.mtimeMs > this.ttlMs) {
        fs.unlinkSync(filePath);
        continue;
      }
      this._trackEntry(match[1], {
        filePath,
        contentType: `audio/${match[2] === "mp3" ? "mpeg" : (match[2] === "m4a" ? "mp4" : match[2])}`,
        sizeBytes: stat.size,
        expiresAt: stat.mtimeMs + this.ttlMs,
        atime: stat.mtimeMs,
      });
    }
    this._evictToBudget();
  }

  _contained(root, child) {
    const resolvedRoot = path.resolve(root);
    const candidate = path.resolve(resolvedRoot, child);
    const relative = path.relative(resolvedRoot, candidate);
    if (!relative || relative.startsWith(`..${path.sep}`) || relative === ".." ||
        path.isAbsolute(relative)) {
      throw new Error("Audio path escaped its cache directory");
    }
    return candidate;
  }
}

module.exports = { AudioRelay, isAllowedStreamUrl };

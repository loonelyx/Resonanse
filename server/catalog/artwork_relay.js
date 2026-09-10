const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const MAX_ARTWORK_BYTES = 8 * 1024 * 1024;
const DEFAULT_CACHE_BYTES = 256 * 1024 * 1024;
const DEFAULT_TTL_MS = 7 * 24 * 60 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 3_000;
const MAX_CONCURRENT_FETCHES = 8;
// A saturated relay must reject instead of parking a request forever: the
// caller has its own timeout, so an unbounded queue only accumulates work for
// clients that already gave up.
const MAX_PENDING_FETCHES = 64;
const PENDING_TIMEOUT_MS = 10_000;
// SoundCloud artwork CDNs only; anything else would turn the relay into an
// open proxy for third-party images.
const ARTWORK_HOSTNAME = "sndcdn.com";

const SIZE_SUFFIX_PATTERN = /-(?:mini|tiny|small|badge|large|crop|t\d+x\d+|original)(\.(?:jpe?g|png|webp))$/i;

function isAllowedArtworkUrl(value) {
  try {
    const parsed = new URL(String(value));
    if (parsed.protocol !== "https:" || parsed.username || parsed.password) return false;
    return parsed.hostname === ARTWORK_HOSTNAME ||
      parsed.hostname.endsWith(`.${ARTWORK_HOSTNAME}`);
  } catch (_err) {
    return false;
  }
}

function artworkError(status, code, message) {
  const error = new Error(message);
  error.status = status;
  error.code = code;
  return error;
}

/**
 * Server-side relay + cache for SoundCloud catalog artwork.
 *
 * Listener devices in networks where SoundCloud's CDN is unreachable (the
 * primary motivation: artwork must never silently disappear) fetch covers
 * through the server, which egresses through its own network and caches the
 * result on disk. Only sndcdn.com hosts are accepted, downloads are bounded
 * and stored content-addressed, so the relay can never be turned into an
 * arbitrary proxy or a path-traversal target.
 */
class ArtworkRelay {
  constructor({
    cacheDir,
    maxBytes = DEFAULT_CACHE_BYTES,
    ttlMs = DEFAULT_TTL_MS,
    maxArtworkBytes = MAX_ARTWORK_BYTES,
    maxPendingFetches = MAX_PENDING_FETCHES,
    pendingTimeoutMs = PENDING_TIMEOUT_MS,
    fetchImpl = globalThis.fetch,
    log = () => {},
    now = Date.now,
  } = {}) {
    if (!cacheDir) throw new Error("ArtworkRelay requires a cache directory");
    this.cacheDir = path.resolve(cacheDir);
    this.maxBytes = maxBytes;
    this.ttlMs = ttlMs;
    this.maxArtworkBytes = maxArtworkBytes;
    this.maxPendingFetches = maxPendingFetches;
    this.pendingTimeoutMs = pendingTimeoutMs;
    this.fetchImpl = fetchImpl;
    this.log = log;
    this.now = now;
    this.entries = new Map(); // cacheKey -> { filePath, contentType, sizeBytes, expiresAt, atime }
    // Running byte total. Summing the map inside the eviction loop condition
    // made eviction quadratic in the number of cached covers.
    this._cacheBytes = 0;
    this.inFlight = new Map(); // cacheKey -> Promise
    this.activeFetches = 0;
    this.pendingQueue = [];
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
   * Returns { filePath, contentType, sizeBytes } for an artwork URL, fetching
   * and caching it on miss. Concurrent requests for the same artwork share a
   * single upstream fetch.
   */
  async resolve(rawUrl) {
    const source = ArtworkRelay.normaliseSourceUrl(rawUrl);
    if (!source) {
      throw artworkError(
        400,
        "catalog_artwork_rejected",
        "Недопустимый адрес обложки",
      );
    }
    const cacheKey = ArtworkRelay.cacheKeyFor(source);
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

  // Normalises a SoundCloud artwork URL to the t500x500 variant (the size the
  // app actually renders) and validates the host. Returns null when the URL
  // is not a relayable SoundCloud artwork.
  static normaliseSourceUrl(rawUrl) {
    const value = String(rawUrl || "").trim();
    if (!isAllowedArtworkUrl(value)) return null;
    try {
      const parsed = new URL(value);
      if (SIZE_SUFFIX_PATTERN.test(parsed.pathname)) {
        parsed.pathname = parsed.pathname.replace(
          SIZE_SUFFIX_PATTERN,
          (_match, extension) => `-t500x500${extension}`,
        );
      }
      return parsed.toString();
    } catch (_err) {
      return null;
    }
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
        headers: { accept: "image/jpeg,image/png,image/webp" },
        redirect: "error",
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
    } catch (error) {
      this._releaseFetchSlot();
      throw this._upstreamError(error);
    }
    let buffer;
    let contentType;
    try {
      if (!response.ok) throw this._upstreamErrorStatus(response.status);
      contentType = String(response.headers?.get?.("content-type") || "")
        .split(";")[0].trim().toLowerCase();
      if (!contentType.startsWith("image/")) {
        throw artworkError(502, "catalog_artwork_invalid", "Обложка не является изображением");
      }
      const declaredLength = Number(response.headers?.get?.("content-length"));
      if (Number.isFinite(declaredLength) && declaredLength > this.maxArtworkBytes) {
        throw artworkError(502, "catalog_artwork_invalid", "Обложка слишком большая");
      }
      const chunks = [];
      let totalBytes = 0;
      if (response.body?.getReader) {
        const reader = response.body.getReader();
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          totalBytes += value.byteLength;
          if (totalBytes > this.maxArtworkBytes) {
            throw artworkError(502, "catalog_artwork_invalid", "Обложка слишком большая");
          }
          chunks.push(Buffer.from(value));
        }
        buffer = Buffer.concat(chunks, totalBytes);
      } else {
        buffer = Buffer.from(await response.arrayBuffer());
      }
      if (buffer.length === 0 || buffer.length > this.maxArtworkBytes) {
        throw artworkError(502, "catalog_artwork_invalid", "Обложка слишком большая");
      }
    } finally {
      this._releaseFetchSlot();
    }

    const extension = contentType.split("/")[1] === "png" ? "png" : "jpg";
    const filePath = this._contained(this.cacheDir, `${cacheKey}.${extension}`);
    await fs.promises.writeFile(filePath, buffer, { flag: "wx" }).catch(async (error) => {
      if (error.code !== "EEXIST") throw error;
      // A previous incarnation of this artwork already occupies the slot.
      await fs.promises.writeFile(filePath, buffer, { flag: "w" }).catch(() => {});
    });
    this._remember(cacheKey, {
      filePath,
      contentType,
      sizeBytes: buffer.length,
    });
    return {
      filePath,
      contentType,
      sizeBytes: buffer.length,
    };
  }

  _remember(cacheKey, { filePath, contentType, sizeBytes }) {
    this._trackEntry(cacheKey, {
      filePath,
      contentType,
      sizeBytes,
      expiresAt: this.now() + this.ttlMs,
      atime: this.now(),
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
    if (this.activeFetches < MAX_CONCURRENT_FETCHES) {
      this.activeFetches += 1;
      return Promise.resolve();
    }
    if (this.pendingQueue.length >= this.maxPendingFetches) {
      return Promise.reject(artworkError(
        503,
        "catalog_artwork_busy",
        "Сервер занят загрузкой обложек, попробуйте ещё раз",
      ));
    }
    return new Promise((resolve, reject) => {
      const waiter = { resolve, reject, timer: null };
      waiter.timer = setTimeout(() => {
        const index = this.pendingQueue.indexOf(waiter);
        if (index >= 0) this.pendingQueue.splice(index, 1);
        reject(artworkError(
          503,
          "catalog_artwork_busy",
          "Сервер занят загрузкой обложек, попробуйте ещё раз",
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
    const error = new Error("Не удалось получить обложку");
    error.status = 502;
    error.code = "catalog_artwork_unavailable";
    error.cause = cause;
    return error;
  }

  _upstreamErrorStatus(status) {
    const error = new Error("Не удалось получить обложку");
    error.status = 502;
    error.code = "catalog_artwork_unavailable";
    error.upstreamStatus = Number(status);
    return error;
  }

  // Rebuilds the in-memory index from the on-disk cache directory so a server
  // restart keeps serving warm artwork without re-downloading it.
  _reindex() {
    this.entries.clear();
    this._cacheBytes = 0;
    for (const entry of fs.readdirSync(this.cacheDir, { withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const match = /^([a-f0-9]{64})\.(jpg|png)$/.exec(entry.name);
      if (!match) continue;
      const filePath = this._contained(this.cacheDir, entry.name);
      let stat;
      try {
        stat = fs.statSync(filePath);
      } catch (_err) {
        continue;
      }
      if (!stat.isFile() || stat.size <= 0 || stat.size > this.maxArtworkBytes) continue;
      if (this.now() - stat.mtimeMs > this.ttlMs) {
        fs.unlinkSync(filePath);
        continue;
      }
      this._trackEntry(match[1], {
        filePath,
        contentType: match[2] === "png" ? "image/png" : "image/jpeg",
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
      throw new Error("Artwork path escaped its cache directory");
    }
    return candidate;
  }
}

module.exports = { ArtworkRelay, isAllowedArtworkUrl };

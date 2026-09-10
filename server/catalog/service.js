const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const { SoundCloudProvider, isSoundCloudPermalink, publicWebFlagUnset } = require("./soundcloud_provider");
const { CatalogDownloader } = require("./downloader");
const { CatalogStorage } = require("./storage");
const { catalogFailureRecord, privateCatalogDiagnostic } = require("./errors");
const { parsePublicOrigin, requestMediaOrigin } = require("../media_origin");

function positiveNumber(value, fallback) {
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

// Capacity limits govern the background MP3 copy, never the right to listen.
// A full disk or a saturated ingestion queue must degrade playback to the
// remote stream instead of rejecting it.
const CACHING_CAPACITY_ERROR_CODES = new Set([
  "catalog_storage_full",
  "CATALOG_USER_TRACK_LIMIT",
  "CATALOG_USER_STORAGE_LIMIT",
  "CATALOG_USER_JOB_LIMIT",
  "CATALOG_QUEUE_LIMIT",
]);

// Re-resolving an expired discovery entry costs several outbound requests
// (page bootstrap plus api-v2 resolve, optionally a yt-dlp process), so both
// the outcomes and the attempts are budgeted: a failed recovery is remembered
// briefly so one missing track cannot be retried in a tight loop, and each
// account may only trigger a handful of recoveries per minute regardless of
// which tracks it asks about.
const RECOVERY_FAILURE_TTL_MS = 60 * 1000;
const RECOVERY_BUDGET_WINDOW_MS = 60 * 1000;
const RECOVERY_BUDGET_MAX = 5;

function publicTrack(row, { playbackUrl = null, job = null } = {}) {
  return {
    id: row.catalog_id,
    provider: row.provider,
    providerTrackId: row.provider_track_id,
    title: row.title,
    artist: row.artist,
    artworkUrl: row.artwork_url || null,
    durationMs: row.duration_ms == null ? null : Number(row.duration_ms),
    playbackCount: row.playback_count == null ? null : Number(row.playback_count),
    sourceUrl: row.permalink_url,
    storageState: row.storage_state,
    stored: row.storage_state === "stored",
    format: row.storage_state === "stored" ? "mp3" : null,
    bitrate: row.storage_state === "stored" ? Number(row.stored_bitrate || 320000) : null,
    playbackUrl,
    ingestion: job ? {
      id: job.job_id,
      status: job.status,
      attempts: Number(job.attempts || 0),
      errorCode: job.last_error_code || null,
      error: job.last_error || null,
    } : null,
  };
}

function discoveredTrack(track) {
  return {
    id: track.catalogId,
    provider: track.provider,
    providerTrackId: track.providerTrackId,
    title: track.title,
    artist: track.artist,
    artworkUrl: track.artworkUrl || null,
    durationMs: track.durationMs == null ? null : Number(track.durationMs),
    playbackCount: track.playbackCount == null ? null : Number(track.playbackCount),
    sourceUrl: track.permalinkUrl,
    storageState: "remote",
    stored: false,
    format: null,
    bitrate: null,
    playbackUrl: null,
    ingestion: null,
  };
}

class CatalogService {
  constructor({
    db,
    uploadsDir,
    provider = new SoundCloudProvider(),
    downloader = new CatalogDownloader(),
    storage,
    mediaSecret = process.env.RESONANSE_CATALOG_MEDIA_SECRET,
    publicBaseUrl = process.env.RESONANSE_PUBLIC_BASE_URL,
    log = () => {},
  }) {
    this.db = db;
    this.provider = provider;
    this.downloader = downloader;
    this.storage = storage || new CatalogStorage({ uploadsDir });
    this.mediaSecret = String(mediaSecret || crypto.randomBytes(32).toString("hex"));
    this.publicBaseUrl = parsePublicOrigin(publicBaseUrl);
    this.log = log;
    this.running = false;
    this.stopping = false;
    this.wakeRequested = false;
    this.workerPromise = null;
    this.workerRetryTimer = null;
    this.workerRetryDelayMs = 1000;
    this.activeAbort = null;
    this.activeCatalogId = null;
    this.activeJobPromise = null;
    this.cancelledCatalogIds = new Set();
    this.toolStatus = { available: false, missing: ["unchecked"] };
    this.providerConfigured = false;
    this.maxStorageBytes = positiveNumber(
      process.env.RESONANSE_CATALOG_MAX_STORAGE_BYTES,
      20 * 1024 * 1024 * 1024,
    );
    this.maxTracksPerUser = positiveNumber(
      process.env.RESONANSE_CATALOG_MAX_TRACKS_PER_USER,
      1000,
    );
    this.maxLogicalBytesPerUser = positiveNumber(
      process.env.RESONANSE_CATALOG_MAX_LOGICAL_BYTES_PER_USER,
      5 * 1024 * 1024 * 1024,
    );
    this.maxActiveJobsPerUser = positiveNumber(
      process.env.RESONANSE_CATALOG_MAX_ACTIVE_JOBS_PER_USER,
      10,
    );
    this.maxActiveJobsTotal = positiveNumber(
      process.env.RESONANSE_CATALOG_MAX_ACTIVE_JOBS,
      100,
    );
    this.minFreeBytes = positiveNumber(
      process.env.RESONANSE_CATALOG_MIN_FREE_BYTES,
      512 * 1024 * 1024,
    );
    this.maxTrackBytes = positiveNumber(
      this.downloader.maxFileBytes,
      200 * 1024 * 1024,
    );
    this.maxDownloadReservationBytes = this.maxTrackBytes + 8 * 1024 * 1024;
    this.activeStorageReservationBytes = 0;
    this.discoveryCache = new Map();
    this.discoveryTtlMs = 15 * 60 * 1000;
    this.maxDiscoveryEntries = 1000;
    this.recoveryFailures = new Map();
    this.recoveryBudget = new Map();
  }

  async initialize({ startWorker = true } = {}) {
    this.storage.initialize();
    const removed = this.storage.cleanupStaging();
    if (removed) this.log("CATALOG staging cleanup", `removed=${removed}`);
    if (typeof this.db.pruneUnreferencedCatalogTracks === "function") {
      await this.db.pruneUnreferencedCatalogTracks();
    }
    if (typeof this.db.listStoredCatalogFilenames === "function" &&
        typeof this.storage.cleanupUnreferencedStoredFiles === "function") {
      const referencedFilenames = await this.db.listStoredCatalogFilenames();
      const orphaned = this.storage.cleanupUnreferencedStoredFiles(referencedFilenames);
      if (orphaned) this.log("CATALOG orphan cleanup", `removed=${orphaned}`);
    }
    await this.db.recoverCatalogIngestions();
    if (typeof this.provider.initialize === "function") {
      await this.provider.initialize();
    }
    this.providerConfigured = this.provider.isConfigured;
    this.toolStatus = await this.downloader.checkTools();
    if (!this.toolStatus.available) {
      this.log("CATALOG downloader unavailable", `missing=${this.toolStatus.missing.join(",")}`);
    }
    if (!this.providerConfigured) {
      this.log("CATALOG provider unavailable", "SoundCloud source is disabled");
    }
    if (this.provider.publicWebEnabled && publicWebFlagUnset()) {
      this.log(
        "CATALOG public-web development default active",
        "SOUNDCLOUD_PUBLIC_WEB_ENABLED unset; set it explicitly outside local development",
      );
    }
    const ytDlp = this.provider.ytDlpStatus;
    if (ytDlp?.enabled && !ytDlp.available) {
      this.log("CATALOG yt-dlp unavailable", "fallback=disabled");
    }
    if (startWorker) this.wakeWorker();
  }

  async search(query, { limit = 20, offset = 0 } = {}) {
    const found = await this.provider.search(query, { limit, offset });
    // One SELECT for the whole page instead of one per result, and one
    // transaction to refresh the already-known rows instead of an autocommit
    // upsert per track (each a WAL fsync in production).
    const knownRows = await this._lookupKnownTracks(found);
    const knownTracks = found.filter((track) => knownRows.has(track.catalogId));
    const refreshed = await this._refreshKnownTracks(knownTracks);
    const tracks = [];
    for (const track of found) {
      const row = refreshed.get(track.catalogId) || knownRows.get(track.catalogId);
      if (row) {
        tracks.push(publicTrack(row));
      } else {
        this._cacheDiscovery(track);
        tracks.push(discoveredTrack(track));
      }
    }
    tracks.nextOffset = found.nextOffset;
    return tracks;
  }

  async _lookupKnownTracks(discoveries) {
    if (discoveries.length === 0) return new Map();
    if (typeof this.db.getCatalogTracksByIds === "function") {
      return this.db.getCatalogTracksByIds(
        discoveries.map((track) => track.catalogId),
      );
    }
    const rows = new Map();
    for (const track of discoveries) {
      const row = await this.db.getCatalogTrack(track.catalogId);
      if (row) rows.set(track.catalogId, row);
    }
    return rows;
  }

  async _refreshKnownTracks(discoveries) {
    if (discoveries.length === 0) return new Map();
    if (typeof this.db.upsertCatalogTracks === "function") {
      return this.db.upsertCatalogTracks(discoveries);
    }
    const rows = new Map();
    for (const track of discoveries) {
      const row = await this.db.upsertCatalogTrack(track);
      if (row) rows.set(track.catalogId, row);
    }
    return rows;
  }

  async resolveUrl(url) {
    const discovered = await this.provider.resolveUrl(url);
    const existing = await this.db.getCatalogTrack(discovered.catalogId);
    if (existing) {
      return publicTrack(await this.db.upsertCatalogTrack(discovered));
    }
    this._cacheDiscovery(discovered);
    return discoveredTrack(discovered);
  }

  async importUrl(url, userId) {
    const discovered = await this.provider.resolveUrl(url);
    const row = await this.db.upsertCatalogTrack(discovered);
    await this._claimTrack(row, userId, {
      queueIngestion: row.storage_state !== "stored",
    });
    return this.getTrack(row.catalog_id);
  }

  // `userId` scopes the lookup to the caller's own library. Without it the
  // endpoint answered for any catalog id, which told an authenticated account
  // what other people had imported and let it read a track it never claimed.
  async getTrack(catalogId, { req = null, userId = null } = {}) {
    const row = await this.db.getCatalogTrack(catalogId);
    if (!row) return null;
    // Ownership and ingestion status are independent reads; awaiting them in
    // sequence made this endpoint three serial round-trips deep.
    const [owned, job] = await Promise.all([
      userId && typeof this.db.userOwnsCatalogTrack === "function"
        ? this.db.userOwnsCatalogTrack(userId, catalogId)
        : Promise.resolve(true),
      this.db.getCatalogIngestionJob(catalogId),
    ]);
    if (!owned) return null;
    const playbackUrl = row.storage_state === "stored" && req
      ? this.createMediaUrl(req, row)
      : null;
    return publicTrack(row, { playbackUrl, job });
  }

  async getUserLibrary(userId, { req = null, limit = 1000, offset = 0 } = {}) {
    const safeLimit = Math.max(1, Math.min(1000, Number(limit) || 1000));
    const safeOffset = Math.max(0, Number(offset) || 0);
    const rows = await this.db.getUserCatalogTracks(userId, {
      limit: safeLimit + 1,
      offset: safeOffset,
    });
    // Signing a media URL costs an HMAC per stored track. Computing the origin
    // once per request instead of once per row keeps a 200-track library from
    // re-deriving the same value 200 times.
    const origin = req ? this.mediaOrigin(req) : null;
    const hasMore = rows.length > safeLimit;
    const page = rows.slice(0, safeLimit);
    return {
      tracks: page.map((row) => publicTrack(row, {
        playbackUrl: row.storage_state === "stored" && origin
          ? this.createMediaUrl(req, row, { origin })
          : null,
      })),
      nextOffset: hasMore ? safeOffset + safeLimit : null,
    };
  }

  async remove(catalogId, userId) {
    if (this.activeCatalogId === catalogId) {
      this.activeAbort?.abort();
      await this.activeJobPromise?.catch(() => {});
    }
    const result = await this.db.removeUserCatalogTrack(userId, catalogId);
    if (!result?.removed) return false;
    if (result.filename) {
      await this.storage.removeStoredFile(result.filename).catch((error) => {
        this.log(
          "CATALOG orphan cleanup deferred",
          `track=${catalogId} diagnostic=${privateCatalogDiagnostic(error)}`,
        );
      });
    }
    return true;
  }

  async deleteUserData(userId) {
    const result = await this.db.deleteUserAccount(userId);
    if (!result?.deleted) return false;
    const deletedCatalogIds = new Set(result.deletedCatalogIds || []);
    const activeCatalogId = this.activeCatalogId;
    if (activeCatalogId && deletedCatalogIds.has(activeCatalogId)) {
      this.cancelledCatalogIds.add(activeCatalogId);
      this.activeAbort?.abort();
      try {
        await this.activeJobPromise?.catch(() => {});
      } finally {
        this.cancelledCatalogIds.delete(activeCatalogId);
      }
    }
    for (const filename of new Set(result.filenames || [])) {
      await this.storage.removeStoredFile(filename).catch((error) => {
        this.log(
          "CATALOG account cleanup deferred",
          `file=${filename} diagnostic=${privateCatalogDiagnostic(error)}`,
        );
      });
    }
    return true;
  }

  async ingest(catalogId, userId, { sourceUrl = null } = {}) {
    const row = await this._ensurePersistentTrack(catalogId, {
      sourceUrl,
      userId,
    });
    if (!row) return null;
    await this._claimTrack(row, userId, {
      queueIngestion: row.storage_state !== "stored",
    });
    return this.getTrack(catalogId);
  }

  async play(catalogId, userId, req, { sourceUrl = null } = {}) {
    const row = await this._ensurePersistentTrack(catalogId, {
      sourceUrl,
      userId,
    });
    if (!row) return null;
    if (row.storage_state === "stored") {
      await this._claimTrack(row, userId, { queueIngestion: false });
      return {
        track: publicTrack(row),
        playback: {
          mode: "managed",
          url: this.createMediaUrl(req, row),
          codec: row.stored_codec || "mp3",
        },
      };
    }
    const queued = await this._claimForPlayback(row, userId);
    const playback = await this.provider.playback(row.provider_track_id, {
      permalinkUrl: row.permalink_url,
    });
    return {
      track: publicTrack(
        queued ? { ...row, storage_state: "queued" } : row,
      ),
      playback: { mode: "remote", ...playback },
    };
  }

  // Claims the track for the listener and queues the background copy. The copy
  // is an optimisation, so a capacity rejection is logged and swallowed: the
  // caller still receives the remote stream. Anything else (a database fault,
  // for instance) still aborts playback.
  async _claimForPlayback(row, userId) {
    try {
      await this._claimTrack(row, userId, { queueIngestion: true });
      return true;
    } catch (error) {
      if (!CACHING_CAPACITY_ERROR_CODES.has(String(error?.code || ""))) throw error;
      this.log(
        "CATALOG offline copy skipped",
        `track=${row.catalog_id} diagnostic=${privateCatalogDiagnostic(error)}`,
      );
      return false;
    }
  }

  wakeWorker() {
    if (this.stopping || !this.providerConfigured || !this.toolStatus.available) return;
    this.wakeRequested = true;
    if (!this.workerPromise) {
      this.workerPromise = this._drain()
        .then(() => {
          this.workerRetryDelayMs = 1000;
        })
        .catch((error) => {
            this.log("CATALOG worker error", privateCatalogDiagnostic(error));
          if (!this.stopping) {
            this.wakeRequested = true;
            const delay = this.workerRetryDelayMs;
            this.workerRetryDelayMs = Math.min(delay * 2, 30_000);
            this.workerRetryTimer = setTimeout(() => {
              this.workerRetryTimer = null;
              this.wakeWorker();
            }, delay);
            this.workerRetryTimer.unref?.();
          }
        })
        .finally(() => {
          this.workerPromise = null;
          if (this.wakeRequested && !this.stopping && !this.workerRetryTimer) this.wakeWorker();
        });
    }
  }

  _cacheDiscovery(track) {
    const now = Date.now();
    // A full sweep of the cache on every insert made one 20-result search page
    // walk up to 20 000 entries. Map preserves insertion order and every entry
    // shares one TTL, so the oldest keys sit at the front: expiring from the
    // head stops at the first live entry instead of touching all of them.
    for (const [id, cached] of this.discoveryCache) {
      if (cached.expiresAt > now) break;
      this.discoveryCache.delete(id);
    }
    while (this.discoveryCache.size >= this.maxDiscoveryEntries) {
      this.discoveryCache.delete(this.discoveryCache.keys().next().value);
    }
    // Re-inserting must move the key to the back, otherwise a refreshed entry
    // keeps the eviction position of its first insertion.
    this.discoveryCache.delete(track.catalogId);
    this.discoveryCache.set(track.catalogId, {
      track,
      expiresAt: now + this.discoveryTtlMs,
    });
  }

  async _ensurePersistentTrack(
    catalogId,
    { sourceUrl = null, userId = null } = {},
  ) {
    const existing = await this.db.getCatalogTrack(catalogId);
    if (existing) return existing;
    const cached = this.discoveryCache.get(String(catalogId));
    if (cached && cached.expiresAt > Date.now()) {
      return this.db.upsertCatalogTrack(cached.track);
    }
    this.discoveryCache.delete(String(catalogId));
    return this._recoverDiscovery(catalogId, sourceUrl, userId);
  }

  // A search result stays transient for discoveryTtlMs and lives only in this
  // process, so a listener who taps a result after that window — or after a
  // restart — would otherwise be told to search again. The permalink the client
  // already holds is enough to re-resolve the track.
  _recoverDiscoveryAllowed(userId) {
    const now = Date.now();
    for (const [id, bucket] of this.recoveryBudget) {
      if (now - bucket.windowStart >= RECOVERY_BUDGET_WINDOW_MS) {
        this.recoveryBudget.delete(id);
      }
    }
    const key = String(userId || "anonymous");
    const bucket = this.recoveryBudget.get(key);
    if (!bucket) {
      this.recoveryBudget.set(key, { count: 1, windowStart: now });
      return true;
    }
    if (bucket.count >= RECOVERY_BUDGET_MAX) return false;
    bucket.count += 1;
    return true;
  }

  async _recoverDiscovery(catalogId, sourceUrl, userId) {
    const permalink = String(sourceUrl || "").trim();
    if (!isSoundCloudPermalink(permalink) ||
        typeof this.provider.resolveUrl !== "function") {
      return null;
    }
    const failKey = `${String(catalogId)}|${permalink}`;
    const failedUntil = this.recoveryFailures.get(failKey);
    if (failedUntil && failedUntil > Date.now()) return null;
    if (!this._recoverDiscoveryAllowed(userId)) {
      const error = new Error("catalog discovery recovery budget exceeded");
      error.code = "CATALOG_RECOVERY_LIMIT";
      error.status = 429;
      throw error;
    }
    const discovered = await this.provider.resolveUrl(permalink);
    // The path parameter stays authoritative: a permalink must never redirect
    // the request onto a different catalog entry.
    if (!discovered || discovered.catalogId !== String(catalogId)) {
      const now = Date.now();
      for (const [key, expiry] of this.recoveryFailures) {
        if (expiry <= now) this.recoveryFailures.delete(key);
      }
      this.recoveryFailures.set(failKey, now + RECOVERY_FAILURE_TTL_MS);
      return null;
    }
    return this.db.upsertCatalogTrack(discovered);
  }

  async _claimTrack(row, userId, { queueIngestion }) {
    let requiresNewJob = queueIngestion;
    if (queueIngestion && typeof this.db.getCatalogIngestionJob === "function") {
      const existingJob = await this.db.getCatalogIngestionJob(row.catalog_id);
      requiresNewJob = !existingJob || ["failed", "cancelled"].includes(existingJob.status);
    }
    if (requiresNewJob) {
      this._assertStorageAvailable(this.maxDownloadReservationBytes);
    }
    if (typeof this.db.claimCatalogTrack === "function") {
      await this.db.claimCatalogTrack({
        userId,
        catalogId: row.catalog_id,
        queueIngestion,
        maxTracks: this.maxTracksPerUser,
        maxLogicalBytes: this.maxLogicalBytesPerUser,
        maxTrackBytes: this.maxTrackBytes,
        maxActiveJobsPerUser: this.maxActiveJobsPerUser,
        maxActiveJobsTotal: this.maxActiveJobsTotal,
      });
    } else {
      await this.db.addUserCatalogTrack(userId, row.catalog_id);
      if (queueIngestion) {
        await this.db.queueCatalogIngestion(row.catalog_id, userId);
      }
    }
    if (queueIngestion) this.wakeWorker();
  }

  _assertStorageAvailable(additionalBytes = 0, {
    excludeActiveReservation = false,
    checkFreeSpace = true,
  } = {}) {
    const requestedBytes = Math.max(0, Number(additionalBytes) || 0);
    const activeBytes = excludeActiveReservation
      ? 0
      : this.activeStorageReservationBytes;
    const requiredBytes = requestedBytes + activeBytes;
    const quotaAvailable = this.storage.storageBytes() + requiredBytes <=
      this.maxStorageBytes;
    const freeBytes = checkFreeSpace && typeof this.storage.availableBytes === "function"
      ? this.storage.availableBytes()
      : null;
    const diskAvailable = !Number.isFinite(freeBytes) ||
      freeBytes >= requiredBytes + this.minFreeBytes;
    if (quotaAvailable && diskAvailable) return;
    const error = new Error("Хранилище музыкального каталога заполнено");
    error.status = 507;
    error.code = "catalog_storage_full";
    throw error;
  }

  async _drain() {
    if (this.running || this.stopping) return;
    this.running = true;
    try {
      while (!this.stopping && this.wakeRequested) {
        this.wakeRequested = false;
        if (!this.toolStatus.available) continue;
        const jobs = await this.db.listQueuedCatalogIngestions();
        let processedAny = false;
        for (const job of jobs) {
          if (this.stopping) break;
          processedAny = true;
          this.activeCatalogId = job.catalog_id;
          const operation = this._processJob(job);
          this.activeJobPromise = operation;
          try {
            await operation;
          } finally {
            if (this.activeJobPromise === operation) {
              this.activeJobPromise = null;
              this.activeCatalogId = null;
            }
          }
        }
        // Re-checking the queue used to run a second full query per iteration,
        // including on an empty queue. Only a run that actually processed
        // something can have left work behind; wakeWorker() covers new arrivals.
        if (processedAny && !this.stopping) this.wakeRequested = true;
      }
    } finally {
      this.running = false;
    }
  }

  async _processJob(job) {
    if (!(await this.db.markCatalogIngestionRunning(job.catalog_id))) return;
    const outputPath = this.storage.stagingMp3Path(job.job_id);
    this.activeAbort = new AbortController();
    let publishedAsset = null;
    try {
      if (this.cancelledCatalogIds.has(job.catalog_id)) {
        const error = new Error("Catalog download cancelled");
        error.code = "catalog_download_cancelled";
        throw error;
      }
      this._assertStorageAvailable(this.maxDownloadReservationBytes);
      this.activeStorageReservationBytes = this.maxDownloadReservationBytes;
      const [playback, track] = await Promise.all([
        this.provider.playback(job.provider_track_id, {
          permalinkUrl: job.permalink_url,
        }),
        this.db.getCatalogTrack(job.catalog_id),
      ]);
      const probe = await this.downloader.download({
        sourceUrl: playback.url,
        artworkUrl: track?.artwork_url,
        title: job.title,
        artist: job.artist,
        expectedDurationMs: job.duration_ms ?? track?.duration_ms,
        expectedOutputPath: outputPath,
        signal: this.activeAbort.signal,
      });
      this._assertStorageAvailable(probe.sizeBytes, {
        excludeActiveReservation: true,
        checkFreeSpace: false,
      });
      publishedAsset = await this.storage.publish(outputPath);
      const stored = await this.db.markCatalogIngestionStored(job.catalog_id, {
        ...publishedAsset,
        codec: probe.codec,
        bitrate: probe.bitrate,
      });
      if (stored === false) {
        if (publishedAsset.created) {
          await this.storage.removeStoredFile(publishedAsset.filename);
        }
        return;
      }
      this.log("CATALOG stored", `track=${job.catalog_id} size=${publishedAsset.sizeBytes}`);
    } catch (error) {
      await this.storage.removeStaging(job.job_id).catch(() => {});
      if (publishedAsset?.created) {
        await this.storage.removeStoredFile(publishedAsset.filename).catch(() => {});
      }
      if (error.code === "catalog_download_cancelled" && this.stopping) {
        await this.db.requeueCatalogIngestion(job.catalog_id);
        this.log("CATALOG paused", `track=${job.catalog_id}`);
        return;
      }
      const failure = catalogFailureRecord(error);
      await this.db.markCatalogIngestionFailed(job.catalog_id, failure);
      this.log(
        "CATALOG failed",
        `track=${job.catalog_id} code=${failure.code} diagnostic=${failure.diagnostic}`,
      );
    } finally {
      this.activeStorageReservationBytes = 0;
      this.activeAbort = null;
    }
  }

  // The canonical media origin for a request. Derived once per request by
  // callers that sign many URLs (a whole library) instead of once per row.
  mediaOrigin(req) {
    return requestMediaOrigin(req, { publicOrigin: this.publicBaseUrl });
  }

  createMediaUrl(req, row, { origin } = {}) {
    const filename = path.basename(String(row.stored_filename || ""));
    const expires = Math.floor(Date.now() / 1000) + 12 * 60 * 60;
    const resolvedOrigin = origin || this.mediaOrigin(req);
    const signature = this._sign(expires, row.catalog_id, filename, resolvedOrigin);
    return `${resolvedOrigin}/catalog/media/${expires}/${signature}/${encodeURIComponent(row.catalog_id)}/${filename}`;
  }

  async resolveMediaRequest({ expires, signature, catalogId, filename, origin }) {
    const expiry = Number(expires);
    const safeCatalogId = String(catalogId || "");
    const safeFilename = path.basename(String(filename || ""));
    if (!Number.isInteger(expiry) || expiry < Math.floor(Date.now() / 1000)) return null;
    if (!/^[a-z0-9_:-]{3,160}$/i.test(safeCatalogId)) return null;
    const expected = this._sign(expiry, safeCatalogId, safeFilename, origin);
    const supplied = Buffer.from(String(signature || ""));
    const calculated = Buffer.from(expected);
    if (supplied.length !== calculated.length || !crypto.timingSafeEqual(supplied, calculated)) return null;
    const row = await this.db.getCatalogTrack(safeCatalogId);
    if (!row || row.storage_state !== "stored" || row.stored_filename !== safeFilename) return null;
    let filePath;
    try {
      filePath = this.storage.resolveStoredFile(safeFilename);
    } catch (_err) {
      return null;
    }
    const stat = await fs.promises.stat(filePath).catch(() => null);
    return stat?.isFile() ? { row, filePath, sizeBytes: stat.size } : null;
  }

  async isManagedMediaUrl(rawUrl) {
    try {
      const parsed = new URL(rawUrl);
      const parts = parsed.pathname.split("/").filter(Boolean).map(decodeURIComponent);
      if (parts.length !== 6 || parts[0] !== "catalog" || parts[1] !== "media") return false;
      return Boolean(await this.resolveMediaRequest({
        expires: parts[2],
        signature: parts[3],
        catalogId: parts[4],
        filename: parts[5],
        origin: parsed.origin,
      }));
    } catch (_err) {
      return false;
    }
  }

  _sign(expires, catalogId, filename, origin) {
    return crypto.createHmac("sha256", this.mediaSecret)
      .update(`${expires}\n${catalogId}\n${filename}\n${origin}`, "utf8")
      .digest("base64url");
  }

  async shutdown() {
    this.stopping = true;
    this.wakeRequested = false;
    if (this.workerRetryTimer) {
      clearTimeout(this.workerRetryTimer);
      this.workerRetryTimer = null;
    }
    this.activeAbort?.abort();
    await this.workerPromise;
  }

  get status() {
    const ytDlp = this.provider.ytDlpStatus || {
      enabled: false,
      available: false,
      version: null,
    };
    return {
      provider: "soundcloud",
      providerMode: this.provider.mode || "unknown",
      searchReady: this.provider.searchConfigured ?? this.providerConfigured,
      resolveReady: this.providerConfigured,
      downloaderReady: this.toolStatus.available,
      missingTools: [...this.toolStatus.missing],
      ytDlpEnabled: Boolean(ytDlp.enabled),
      ytDlpReady: Boolean(ytDlp.available),
      ytDlpVersion: ytDlp.available ? ytDlp.version : null,
    };
  }
}

/**
 * Production must configure the HMAC secret behind signed /catalog/media and
 * /catalog/audio URLs explicitly. The constructor's per-process random fallback
 * is fine for development, but in production it means every signed URL handed
 * to clients dies on restart and two instances behind one edge cannot verify
 * each other's signatures. Same 32-character floor as the edge and moderation
 * secrets. Not required when the catalog is disabled: nothing is signed then.
 */
function validateCatalogMediaSecret(secret, { production, catalogEnabled }) {
  if (!production || !catalogEnabled) return;
  const value = String(secret || "");
  if (!value) {
    throw new Error(
      "RESONANSE_CATALOG_MEDIA_SECRET is required in production when the catalog is enabled",
    );
  }
  if (value.length < 32) {
    throw new Error(
      "RESONANSE_CATALOG_MEDIA_SECRET must contain at least 32 characters",
    );
  }
}

module.exports = {
  CatalogService,
  publicTrack,
  discoveredTrack,
  validateCatalogMediaSecret,
};

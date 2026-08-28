function limitError(status, code, message, headers = {}) {
  const error = new Error(message);
  error.status = status;
  error.code = code;
  error.headers = headers;
  return error;
}

function parseRequestedBytes(rangeHeader, sizeBytes) {
  const size = Number(sizeBytes);
  if (!Number.isSafeInteger(size) || size <= 0) {
    throw limitError(404, "media_missing", "Медиафайл не найден");
  }
  const rawRange = String(rangeHeader || "").trim();
  if (!rawRange) return size;
  if (!rawRange.startsWith("bytes=") || rawRange.includes(",")) {
    throw limitError(416, "media_range_invalid", "Некорректный диапазон медиа", {
      "Content-Range": `bytes */${size}`,
    });
  }
  const match = /^bytes=(\d*)-(\d*)$/.exec(rawRange);
  if (!match || (!match[1] && !match[2])) {
    throw limitError(416, "media_range_invalid", "Некорректный диапазон медиа", {
      "Content-Range": `bytes */${size}`,
    });
  }

  let start;
  let end;
  if (!match[1]) {
    const suffixLength = Number(match[2]);
    if (!Number.isSafeInteger(suffixLength) || suffixLength <= 0) {
      throw limitError(416, "media_range_invalid", "Некорректный диапазон медиа", {
        "Content-Range": `bytes */${size}`,
      });
    }
    start = Math.max(0, size - suffixLength);
    end = size - 1;
  } else {
    start = Number(match[1]);
    end = match[2] ? Number(match[2]) : size - 1;
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) ||
        start < 0 || start >= size || end < start) {
      throw limitError(416, "media_range_invalid", "Некорректный диапазон медиа", {
        "Content-Range": `bytes */${size}`,
      });
    }
    end = Math.min(end, size - 1);
  }
  return end - start + 1;
}

class MediaEgressLimiter {
  constructor({
    maxConcurrent = 64,
    maxConcurrentPerClient = 4,
    maxBytesPerClientWindow = 512 * 1024 * 1024,
    maxBytesPerTokenWindow = 1024 * 1024 * 1024,
    maxBytesGlobalWindow = 8 * 1024 * 1024 * 1024,
    windowMs = 60 * 1000,
    now = Date.now,
  } = {}) {
    this.maxConcurrent = maxConcurrent;
    this.maxConcurrentPerClient = maxConcurrentPerClient;
    this.maxBytesPerClientWindow = maxBytesPerClientWindow;
    this.maxBytesPerTokenWindow = maxBytesPerTokenWindow;
    this.maxBytesGlobalWindow = maxBytesGlobalWindow;
    this.windowMs = windowMs;
    this.now = now;
    this.concurrent = 0;
    this.concurrentByClient = new Map();
    this.clientBuckets = new Map();
    this.tokenBuckets = new Map();
    this.globalBucket = { windowId: null, bytes: 0 };
    this.currentWindowId = null;
  }

  // Buckets are keyed by client IP and media token, both attacker-chosen and
  // unbounded in cardinality. They used to accumulate for the process lifetime;
  // every entry from an elapsed window is dead weight, so drop them when the
  // window rolls over.
  _pruneExpiredBuckets(windowId) {
    if (this.currentWindowId === windowId) return;
    this.currentWindowId = windowId;
    for (const map of [this.clientBuckets, this.tokenBuckets]) {
      for (const [key, bucket] of map) {
        if (bucket.windowId !== windowId) map.delete(key);
      }
    }
  }

  get trackedBucketCount() {
    return this.clientBuckets.size + this.tokenBuckets.size;
  }

  _bucket(map, key, windowId) {
    const current = map.get(key);
    if (current?.windowId === windowId) return current;
    const bucket = { windowId, bytes: 0 };
    map.set(key, bucket);
    return bucket;
  }

  _retryAfterSeconds(now) {
    return Math.max(1, Math.ceil(
      (this.windowMs - (now % this.windowMs)) / 1000,
    ));
  }

  admit({ clientKey, tokenKey, sizeBytes, rangeHeader }) {
    const requestedBytes = parseRequestedBytes(rangeHeader, sizeBytes);
    const client = String(clientKey || "unknown");
    const token = String(tokenKey || "unknown");
    if (this.concurrent >= this.maxConcurrent ||
        Number(this.concurrentByClient.get(client) || 0) >=
          this.maxConcurrentPerClient) {
      throw limitError(
        429,
        "media_concurrency_limit",
        "Слишком много одновременных загрузок медиа",
        { "Retry-After": "1" },
      );
    }

    const now = this.now();
    const windowId = Math.floor(now / this.windowMs);
    this._pruneExpiredBuckets(windowId);
    const clientBucket = this._bucket(this.clientBuckets, client, windowId);
    const tokenBucket = this._bucket(this.tokenBuckets, token, windowId);
    if (this.globalBucket.windowId !== windowId) {
      this.globalBucket = { windowId, bytes: 0 };
    }
    const exceeded =
      clientBucket.bytes + requestedBytes > this.maxBytesPerClientWindow ||
      tokenBucket.bytes + requestedBytes > this.maxBytesPerTokenWindow ||
      this.globalBucket.bytes + requestedBytes > this.maxBytesGlobalWindow;
    if (exceeded) {
      throw limitError(
        429,
        "media_egress_limit",
        "Превышен лимит загрузки медиа. Попробуйте позже.",
        { "Retry-After": String(this._retryAfterSeconds(now)) },
      );
    }

    clientBucket.bytes += requestedBytes;
    tokenBucket.bytes += requestedBytes;
    this.globalBucket.bytes += requestedBytes;
    this.concurrent += 1;
    this.concurrentByClient.set(
      client,
      Number(this.concurrentByClient.get(client) || 0) + 1,
    );
    let released = false;
    return {
      requestedBytes,
      release: () => {
        if (released) return;
        released = true;
        this.concurrent = Math.max(0, this.concurrent - 1);
        const remaining = Math.max(
          0,
          Number(this.concurrentByClient.get(client) || 0) - 1,
        );
        if (remaining === 0) this.concurrentByClient.delete(client);
        else this.concurrentByClient.set(client, remaining);
      },
    };
  }
}

module.exports = { MediaEgressLimiter, parseRequestedBytes };

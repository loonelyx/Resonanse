const { runProcess } = require("./downloader");
const { BoundedSemaphore } = require("./semaphore");

const DEFAULT_TIMEOUT_MS = 30_000;
const DEFAULT_MAX_OUTPUT_BYTES = 1024 * 1024;
const MAX_TIMEOUT_MS = 120_000;
const MAX_OUTPUT_BYTES = 4 * 1024 * 1024;
const DEFAULT_MAX_CONCURRENT = 2;
const DEFAULT_MAX_QUEUED = 8;

function boundedInteger(value, fallback, { min = 1, max = Number.MAX_SAFE_INTEGER } = {}) {
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) return fallback;
  return parsed;
}

function isSoundCloudPageUrl(value) {
  try {
    const parsed = new URL(String(value));
    return parsed.protocol === "https:" &&
      !parsed.username &&
      !parsed.password &&
      ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com", "on.soundcloud.com"]
        .includes(parsed.hostname);
  } catch (_error) {
    return false;
  }
}

function isSoundCloudMediaUrl(value) {
  try {
    const parsed = new URL(String(value));
    if (parsed.protocol !== "https:" || parsed.username || parsed.password) return false;
    return parsed.hostname === "sndcdn.com" ||
      parsed.hostname.endsWith(".sndcdn.com") ||
      parsed.hostname === "playback.media-streaming.soundcloud.cloud";
  } catch (_error) {
    return false;
  }
}

function cleanText(value, fallback = "") {
  const cleaned = [...String(value || "")]
    .map((character) => {
      const code = character.codePointAt(0);
      return code < 32 || code === 127 ? " " : character;
    })
    .join("")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 300);
  return cleaned || fallback;
}

function adapterError(code, message, status, cause = null) {
  const error = new Error(message);
  error.code = code;
  error.status = status;
  if (cause) error.cause = cause;
  return error;
}

function normalizedImpersonate(value) {
  const target = String(value || "").trim().toLowerCase();
  if (!target) return null;
  if (!["chrome", "edge", "firefox", "safari"].includes(target)) {
    throw new Error("YTDLP_IMPERSONATE must be chrome, edge, firefox or safari");
  }
  return target;
}

function selectedMedia(payload) {
  const candidates = [
    payload,
    ...(Array.isArray(payload?.requested_downloads) ? payload.requested_downloads : []),
    ...(Array.isArray(payload?.requested_formats) ? payload.requested_formats : []),
  ];
  return candidates.find((candidate) => isSoundCloudMediaUrl(candidate?.url)) || null;
}

function normalizedProtocol(value) {
  const protocol = String(value || "").toLowerCase();
  if (protocol.includes("m3u8") || protocol === "hls") return "hls";
  if (["http", "https"].includes(protocol)) return "progressive";
  return protocol || "unknown";
}

function normalizedCodec(value, extension) {
  const codec = String(value || "").toLowerCase();
  const ext = String(extension || "").toLowerCase();
  if (codec.includes("mp3") || ext === "mp3") return "mp3";
  if (codec.includes("aac") || codec.includes("mp4a") || ["aac", "m4a"].includes(ext)) {
    return "aac";
  }
  if (codec.includes("opus") || ext === "opus") return "opus";
  if (codec.includes("vorbis") || ["ogg", "oga"].includes(ext)) return "vorbis";
  return null;
}

class YtDlpAdapter {
  constructor({
    enabled = process.env.RESONANSE_YTDLP_ENABLED === "true",
    executable = process.env.YTDLP_PATH || "yt-dlp",
    timeoutMs = process.env.YTDLP_TIMEOUT_MS,
    maxOutputBytes = process.env.YTDLP_MAX_OUTPUT_BYTES,
    impersonate = process.env.YTDLP_IMPERSONATE,
    maxConcurrent = process.env.YTDLP_MAX_CONCURRENT,
    maxQueued = process.env.YTDLP_MAX_QUEUED,
    processRunner = runProcess,
  } = {}) {
    this.enabled = Boolean(enabled);
    this.executable = String(executable || "yt-dlp").trim() || "yt-dlp";
    this.timeoutMs = boundedInteger(timeoutMs, DEFAULT_TIMEOUT_MS, {
      min: 5_000,
      max: MAX_TIMEOUT_MS,
    });
    this.maxOutputBytes = boundedInteger(maxOutputBytes, DEFAULT_MAX_OUTPUT_BYTES, {
      min: 16 * 1024,
      max: MAX_OUTPUT_BYTES,
    });
    this.impersonate = normalizedImpersonate(impersonate);
    this.processRunner = processRunner;
    // Each resolve spawns a Python process that can run for timeoutMs, so the
    // fan-out is capped independently of the HTTP rate limit.
    this.semaphore = new BoundedSemaphore({
      maxConcurrent: boundedInteger(maxConcurrent, DEFAULT_MAX_CONCURRENT, {
        min: 1,
        max: 16,
      }),
      maxQueued: boundedInteger(maxQueued, DEFAULT_MAX_QUEUED, { min: 0, max: 128 }),
      label: "yt-dlp",
      rejectionCode: "soundcloud_ytdlp_busy",
      rejectionStatus: 503,
      rejectionMessage: "yt-dlp занят, попробуйте позже",
    });
    this.available = false;
    this.version = null;
  }

  get isAvailable() {
    return this.enabled && this.available;
  }

  get status() {
    return {
      enabled: this.enabled,
      available: this.isAvailable,
      version: this.isAvailable ? this.version : null,
      impersonate: this.enabled ? this.impersonate : null,
    };
  }

  async initialize() {
    if (!this.enabled) return this.status;
    try {
      const { stdout } = await this.processRunner(this.executable, ["--version"], {
        timeoutMs: 8_000,
        maxCaptureBytes: 4096,
      });
      const version = cleanText(String(stdout || "").split(/\r?\n/, 1)[0]);
      if (!/^[0-9A-Za-z][0-9A-Za-z._+-]{0,63}$/.test(version)) {
        throw new Error("invalid yt-dlp version output");
      }
      if (this.impersonate) {
        const { stdout: targets } = await this.processRunner(
          this.executable,
          ["--list-impersonate-targets"],
          { timeoutMs: 8_000, maxCaptureBytes: 64 * 1024 },
        );
        const targetPattern = new RegExp(`^${this.impersonate}(?:-|\\s)`, "im");
        if (!targetPattern.test(String(targets || ""))) {
          throw new Error("configured yt-dlp impersonation target is unavailable");
        }
      }
      this.version = version;
      this.available = true;
    } catch (_error) {
      this.version = null;
      this.available = false;
    }
    return this.status;
  }

  async resolve(rawUrl, { expectedTrackId = null } = {}) {
    const permalink = String(rawUrl || "").trim();
    if (!isSoundCloudPageUrl(permalink)) {
      throw adapterError(
        "soundcloud_invalid_url",
        "Введите корректную HTTPS-ссылку на трек SoundCloud",
        400,
      );
    }
    if (!this.isAvailable) {
      throw adapterError(
        "soundcloud_ytdlp_unavailable",
        "yt-dlp fallback недоступен",
        503,
      );
    }

    let stdout;
    try {
      ({ stdout } = await this.semaphore.run(() => this.processRunner(
        this.executable,
        [
          "--ignore-config",
          "--no-playlist",
          "--skip-download",
          "--no-warnings",
          "--no-progress",
          ...(this.impersonate ? ["--impersonate", this.impersonate] : []),
          "--socket-timeout",
          String(Math.max(5, Math.ceil(this.timeoutMs / 1000))),
          "--retries",
          "1",
          "--extractor-retries",
          "1",
          "--fragment-retries",
          "1",
          "--format",
          "bestaudio/best",
          "--dump-single-json",
          "--",
          permalink,
        ],
        {
          timeoutMs: this.timeoutMs,
          maxCaptureBytes: this.maxOutputBytes,
        },
      )));
    } catch (error) {
      if (error?.code === "soundcloud_ytdlp_busy") throw error;
      throw adapterError(
        error?.code === "catalog_tool_missing"
          ? "soundcloud_ytdlp_unavailable"
          : "soundcloud_ytdlp_failed",
        "yt-dlp не смог разрешить SoundCloud-трек",
        error?.code === "catalog_tool_missing" ? 503 : 502,
        error,
      );
    }

    let payload;
    try {
      payload = JSON.parse(String(stdout || ""));
    } catch (error) {
      throw adapterError(
        "soundcloud_ytdlp_invalid_result",
        "yt-dlp вернул некорректный результат",
        502,
        error,
      );
    }
    return this._normalize(payload, permalink, expectedTrackId);
  }

  _normalize(payload, requestedPermalink, expectedTrackId) {
    const extractor = `${payload?.extractor || ""} ${payload?.extractor_key || ""}`
      .toLowerCase();
    const providerTrackId = String(payload?.id || "").trim();
    const permalinkUrl = String(payload?.webpage_url || requestedPermalink).trim();
    const media = selectedMedia(payload);
    const expectedId = String(expectedTrackId || "").trim();
    const invalid = !payload || typeof payload !== "object" ||
      payload._type === "playlist" || payload.is_live === true ||
      !extractor.includes("soundcloud") || !/^\d+$/.test(providerTrackId) ||
      (expectedId && providerTrackId !== expectedId) ||
      !isSoundCloudPageUrl(permalinkUrl) || !media;
    if (invalid) {
      throw adapterError(
        "soundcloud_ytdlp_invalid_result",
        "yt-dlp вернул неподходящий SoundCloud-трек",
        502,
      );
    }

    const title = cleanText(payload.title);
    if (!title) {
      throw adapterError(
        "soundcloud_ytdlp_invalid_result",
        "yt-dlp не вернул название SoundCloud-трека",
        502,
      );
    }
    const durationSeconds = Number(payload.duration);
    const viewCount = Number(payload.view_count);
    const thumbnail = String(payload.thumbnail || "").trim();
    return {
      providerTrackId,
      permalinkUrl,
      title,
      artist: cleanText(payload.artist || payload.uploader, "Неизвестный исполнитель"),
      artworkUrl: isSoundCloudMediaUrl(thumbnail) ? thumbnail : null,
      durationMs: Number.isFinite(durationSeconds) && durationSeconds > 0
        ? Math.round(durationSeconds * 1000)
        : null,
      playbackCount: Number.isFinite(viewCount) && viewCount >= 0
        ? Math.round(viewCount)
        : null,
      playback: {
        url: String(media.url),
        protocol: normalizedProtocol(media.protocol || payload.protocol),
        codec: normalizedCodec(
          media.acodec || payload.acodec,
          media.ext || payload.ext,
        ),
      },
    };
  }
}

module.exports = {
  YtDlpAdapter,
  isSoundCloudPageUrl,
  isSoundCloudMediaUrl,
  selectedMedia,
  normalizedProtocol,
  normalizedCodec,
  normalizedImpersonate,
};

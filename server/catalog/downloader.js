const { spawn } = require("child_process");
const fs = require("fs");

const MAX_CAPTURE_BYTES = 64 * 1024;
const DEFAULT_TIMEOUT_MS = 10 * 60 * 1000;
const DEFAULT_MAX_FILE_BYTES = 200 * 1024 * 1024;

function isAllowedSoundCloudMediaUrl(value) {
  try {
    const parsed = new URL(String(value));
    if (parsed.protocol !== "https:" || parsed.username || parsed.password) return false;
    return ["soundcloud.com", "sndcdn.com"].some(
      (domain) => parsed.hostname === domain || parsed.hostname.endsWith(`.${domain}`),
    ) || parsed.hostname === "playback.media-streaming.soundcloud.cloud";
  } catch (_err) {
    return false;
  }
}

function cleanMetadata(value, fallback) {
  return [...String(value || fallback || "")]
    .map((character) => {
      const code = character.codePointAt(0);
      return code < 32 || code === 127 ? " " : character;
    })
    .join("")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 300);
}

function abortedError() {
  const error = new Error("Catalog download cancelled");
  error.code = "catalog_download_cancelled";
  return error;
}

function runProcess(executable, args, {
  timeoutMs = DEFAULT_TIMEOUT_MS,
  maxCaptureBytes = MAX_CAPTURE_BYTES,
  signal,
} = {}) {
  return new Promise((resolve, reject) => {
    // An already-aborted signal never fires the "abort" event, so shutdown and
    // track deletion used to wait for the full process timeout.
    if (signal?.aborted) {
      reject(abortedError());
      return;
    }
    const child = spawn(executable, args, {
      shell: false,
      windowsHide: true,
      stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    let settled = false;
    let spawned = false;
    let killRequested = false;
    const append = (current, chunk) =>
      `${current}${chunk.toString("utf8")}`.slice(-maxCaptureBytes);
    child.stdout.on("data", (chunk) => { stdout = append(stdout, chunk); });
    child.stderr.on("data", (chunk) => { stderr = append(stderr, chunk); });
    const kill = () => {
      // Before the "spawn" event there is no OS process to signal yet; remember
      // the request and deliver it as soon as the child exists.
      if (!spawned) {
        killRequested = true;
        return;
      }
      child.kill("SIGKILL");
    };
    child.once("spawn", () => {
      spawned = true;
      if (killRequested) child.kill("SIGKILL");
    });
    const timer = setTimeout(kill, timeoutMs);
    timer.unref?.();
    const abort = () => kill();
    signal?.addEventListener("abort", abort, { once: true });

    child.once("error", (error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      signal?.removeEventListener("abort", abort);
      error.code = error.code === "ENOENT" ? "catalog_tool_missing" : error.code;
      reject(error);
    });
    child.once("close", (code, childSignal) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      signal?.removeEventListener("abort", abort);
      if (signal?.aborted) {
        reject(abortedError());
        return;
      }
      if (code !== 0) {
        const detail = stderr.trim().split("\n").slice(-3).join(" ").slice(0, 500);
        const error = new Error(detail || `Catalog tool exited with code ${code ?? childSignal}`);
        error.code = "catalog_tool_failed";
        reject(error);
        return;
      }
      resolve({ stdout, stderr });
    });
  });
}

class CatalogDownloader {
  constructor({
    // External tools are an explicit operator dependency. Resonanse no longer
    // redistributes ffmpeg-static/ffprobe-static binaries.
    ffmpegPath = process.env.FFMPEG_PATH || "ffmpeg",
    ffprobePath = process.env.FFPROBE_PATH || "ffprobe",
    maxFileBytes = Number(process.env.CATALOG_MAX_FILE_BYTES) || DEFAULT_MAX_FILE_BYTES,
    timeoutMs = Number(process.env.CATALOG_DOWNLOAD_TIMEOUT_MS) || DEFAULT_TIMEOUT_MS,
    processRunner = runProcess,
    fetchImpl = globalThis.fetch,
  } = {}) {
    this.ffmpegPath = ffmpegPath;
    this.ffprobePath = ffprobePath;
    this.maxFileBytes = maxFileBytes;
    this.timeoutMs = timeoutMs;
    this.processRunner = processRunner;
    this.fetchImpl = fetchImpl;
  }

  async checkTools() {
    const tools = [
      ["ffmpeg", this.ffmpegPath],
      ["ffprobe", this.ffprobePath],
    ];
    const missing = [];
    for (const [name, executable] of tools) {
      try {
        await this.processRunner(executable, ["-version"], { timeoutMs: 8_000 });
      } catch (_err) {
        missing.push(name);
      }
    }
    return { available: missing.length === 0, missing };
  }

  async download({
    sourceUrl,
    artworkUrl,
    title,
    artist,
    expectedDurationMs,
    expectedOutputPath,
    signal,
  }) {
    if (!isAllowedSoundCloudMediaUrl(sourceUrl)) {
      const error = new Error("Downloader принимает только поток, разрешённый SoundCloud API");
      error.code = "catalog_source_rejected";
      throw error;
    }
    const artworkPath = await this._cacheArtwork(artworkUrl, expectedOutputPath, signal);
    // Protocol whitelists are per-input: the network stream must never be
    // allowed to follow a redirect onto file://, and only the locally cached
    // cover art reads through the file protocol.
    const ffmpegArgs = [
      "-nostdin",
      "-hide_banner",
      "-loglevel",
      "error",
      "-protocol_whitelist",
      "http,https,tcp,tls,crypto",
      "-i",
      sourceUrl,
      ...(artworkPath ? ["-protocol_whitelist", "file", "-i", artworkPath] : []),
      "-map",
      "0:a:0",
      ...(artworkPath ? ["-map", "1:v:0"] : []),
      "-map_metadata",
      "-1",
      "-vn",
      "-c:a",
      "libmp3lame",
      "-b:a",
      "320k",
      "-id3v2_version",
      "3",
      "-metadata",
      `title=${cleanMetadata(title, "Неизвестный трек")}`,
      "-metadata",
      `artist=${cleanMetadata(artist, "Неизвестный исполнитель")}`,
      ...(artworkPath ? [
        "-c:v",
        "mjpeg",
        "-disposition:v",
        "attached_pic",
        "-metadata:s:v",
        "title=Album cover",
        "-metadata:s:v",
        "comment=Cover (front)",
      ] : []),
      "-fs",
      String(Math.max(1, Math.floor(this.maxFileBytes))),
      "-y",
      expectedOutputPath,
    ];
    // `-vn` conflicts with an embedded cover, so remove it only when an image
    // was accepted into the bounded staging cache.
    if (artworkPath) ffmpegArgs.splice(ffmpegArgs.indexOf("-vn"), 1);
    try {
      await this.processRunner(
        this.ffmpegPath,
        ffmpegArgs,
        { timeoutMs: this.timeoutMs, signal },
      );
    } finally {
      if (artworkPath) {
        await fs.promises.unlink(artworkPath).catch((err) => {
          if (err.code !== "ENOENT") throw err;
        });
      }
    }

    const stat = await fs.promises.stat(expectedOutputPath).catch(() => null);
    if (!stat?.isFile() || stat.size <= 0 || stat.size > this.maxFileBytes) {
      const error = new Error("Downloader не создал допустимый MP3-файл");
      error.code = "catalog_output_invalid";
      throw error;
    }
    const probe = await this._probe(expectedOutputPath, signal);
    const expectedDuration = Number(expectedDurationMs);
    if (Number.isFinite(expectedDuration) && expectedDuration > 0 &&
      Number.isFinite(probe.durationMs) && probe.durationMs < expectedDuration * 0.9) {
      const error = new Error("MP3-файл оказался короче исходного трека");
      error.code = "catalog_output_truncated";
      throw error;
    }
    return { ...probe, sizeBytes: stat.size };
  }

  async _cacheArtwork(rawUrl, outputPath, signal) {
    if (!rawUrl || !isAllowedSoundCloudMediaUrl(rawUrl) || !this.fetchImpl) return null;
    const artworkPath = `${outputPath}.cover.jpg`;
    try {
      const response = await this.fetchImpl(rawUrl, {
        headers: { accept: "image/jpeg,image/png,image/webp" },
        redirect: "manual",
        signal: signal
          ? AbortSignal.any([signal, AbortSignal.timeout(12_000)])
          : AbortSignal.timeout(12_000),
      });
      const sizeHeader = Number(response.headers?.get?.("content-length"));
      if (!response.ok || (Number.isFinite(sizeHeader) && sizeHeader > 8 * 1024 * 1024)) {
        return null;
      }
      const bytes = Buffer.from(await response.arrayBuffer());
      if (bytes.length === 0 || bytes.length > 8 * 1024 * 1024) return null;
      await fs.promises.writeFile(artworkPath, bytes, { flag: "wx" });
      return artworkPath;
    } catch (_err) {
      await fs.promises.unlink(artworkPath).catch(() => {});
      return null;
    }
  }

  async _probe(filename, signal) {
    const { stdout } = await this.processRunner(
      this.ffprobePath,
      [
        "-v",
        "error",
        "-select_streams",
        "a:0",
        "-show_entries",
        "stream=codec_name,bit_rate,duration",
        "-of",
        "json",
        filename,
      ],
      { timeoutMs: 30_000, signal },
    );
    let payload;
    try {
      payload = JSON.parse(stdout);
    } catch (_err) {
      const error = new Error("FFprobe вернул некорректный результат");
      error.code = "catalog_output_invalid";
      throw error;
    }
    const stream = Array.isArray(payload?.streams) ? payload.streams[0] : null;
    if (!stream || String(stream.codec_name).toLowerCase() !== "mp3") {
      const error = new Error("Результат не содержит MP3-аудиодорожку");
      error.code = "catalog_output_invalid";
      throw error;
    }
    const durationSeconds = Number(stream.duration);
    if (Number.isFinite(durationSeconds) && durationSeconds <= 0) {
      const error = new Error("Результат содержит пустую аудиодорожку");
      error.code = "catalog_output_invalid";
      throw error;
    }
    return {
      codec: "mp3",
      bitrate: Number(stream.bit_rate) || 320000,
      durationMs: Number.isFinite(durationSeconds) ? Math.round(durationSeconds * 1000) : null,
    };
  }
}

module.exports = {
  CatalogDownloader,
  runProcess,
  isAllowedSoundCloudMediaUrl,
  cleanMetadata,
};

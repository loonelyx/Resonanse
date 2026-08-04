const path = require("path");

const { runProcess } = require("./catalog/downloader");

// Deliberately do not bundle a GPL FFprobe binary in the application package.
// Operators install a reviewed system build and can pin its absolute path.
const DEFAULT_FFPROBE_PATH = process.env.FFPROBE_PATH || "ffprobe";
const DEFAULT_TIMEOUT_MS = 15_000;
const DEFAULT_MAX_DURATION_MS = 6 * 60 * 60 * 1000;
const MAX_CAPTURE_BYTES = 64 * 1024;

const formatRules = new Map([
  [".mp3", {
    formats: new Set(["mp3"]),
    codecs: new Set(["mp3"]),
  }],
  [".wav", {
    formats: new Set(["wav"]),
    codecPattern: /^(?:pcm_|adpcm_)/,
  }],
  [".ogg", {
    formats: new Set(["ogg"]),
    codecs: new Set(["vorbis", "opus", "flac", "speex"]),
  }],
  [".m4a", {
    formats: new Set(["mov", "mp4", "m4a"]),
    codecs: new Set(["aac", "alac", "mp3"]),
  }],
  [".flac", {
    formats: new Set(["flac"]),
    codecs: new Set(["flac"]),
  }],
]);

function probeError(code, message, status) {
  const error = new Error(message);
  error.code = code;
  error.status = status;
  return error;
}

function invalidAudio() {
  return probeError(
    "upload_audio_invalid",
    "Файл не содержит поддерживаемую аудиодорожку",
    400,
  );
}

function parseDurationMs(stream, format) {
  const durationSeconds = Number(stream?.duration ?? format?.duration);
  return Number.isFinite(durationSeconds)
    ? Math.round(durationSeconds * 1000)
    : null;
}

function validateProbePayload(payload, extension, maxDurationMs) {
  const rule = formatRules.get(String(extension || "").toLowerCase());
  const streams = Array.isArray(payload?.streams) ? payload.streams : [];
  const formats = new Set(
    String(payload?.format?.format_name || "")
      .toLowerCase()
      .split(",")
      .map((value) => value.trim())
      .filter(Boolean),
  );
  if (!rule || ![...formats].some((format) => rule.formats.has(format))) {
    throw invalidAudio();
  }

  const audioStreams = streams.filter((stream) => stream?.codec_type === "audio");
  const unsupportedStreams = streams.filter((stream) => {
    if (stream?.codec_type === "audio") return false;
    return !(stream?.codec_type === "video" && stream?.disposition?.attached_pic === 1);
  });
  if (audioStreams.length !== 1 || unsupportedStreams.length > 0) {
    throw invalidAudio();
  }

  const audioStream = audioStreams[0];
  const codec = String(audioStream.codec_name || "").toLowerCase();
  const codecAllowed = rule.codecs?.has(codec) || rule.codecPattern?.test(codec);
  if (!codecAllowed) throw invalidAudio();

  const durationMs = parseDurationMs(audioStream, payload.format);
  if (durationMs == null || durationMs <= 0 || durationMs > maxDurationMs) {
    throw invalidAudio();
  }

  return { codec, durationMs };
}

async function probeAudioFile(filename, extension, {
  ffprobePath = DEFAULT_FFPROBE_PATH,
  timeoutMs = DEFAULT_TIMEOUT_MS,
  maxDurationMs = DEFAULT_MAX_DURATION_MS,
  processRunner = runProcess,
} = {}) {
  let stdout;
  try {
    ({ stdout } = await processRunner(
      ffprobePath,
      [
        "-v",
        "error",
        "-probesize",
        "5242880",
        "-analyzeduration",
        "5000000",
        "-show_entries",
        "format=format_name,duration:stream=index,codec_type,codec_name,duration:stream_disposition=attached_pic",
        "-of",
        "json",
        path.resolve(filename),
      ],
      { timeoutMs, maxCaptureBytes: MAX_CAPTURE_BYTES },
    ));
  } catch (error) {
    if (error.code === "catalog_tool_missing") {
      throw probeError(
        "upload_probe_unavailable",
        "Проверка аудиофайлов временно недоступна",
        503,
      );
    }
    throw invalidAudio();
  }

  let payload;
  try {
    payload = JSON.parse(stdout);
  } catch (_err) {
    throw invalidAudio();
  }
  return validateProbePayload(payload, extension, maxDurationMs);
}

module.exports = {
  probeAudioFile,
  validateProbePayload,
  DEFAULT_TIMEOUT_MS,
  DEFAULT_MAX_DURATION_MS,
};

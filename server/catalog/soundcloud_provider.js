const { YtDlpAdapter } = require("./ytdlp_adapter");

const DEFAULT_API_BASE = "https://api.soundcloud.com";
const DEFAULT_AUTH_BASE = "https://secure.soundcloud.com";
const DEFAULT_WEB_BASE = "https://soundcloud.com";
const DEFAULT_MOBILE_WEB_BASE = "https://m.soundcloud.com";
const DEFAULT_WEB_API_BASE = "https://api-v2.soundcloud.com";
const MAX_RESULTS = 50;

function requireNonNegativeInt(value, fallback) {
  const parsed = Number.parseInt(String(value ?? ""), 10);
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback;
}

function searchTracksUrl(webApiBase, query, clientId, limit, offset) {
  const url = new URL(`${webApiBase}/search/tracks`);
  url.searchParams.set("q", query);
  url.searchParams.set("client_id", clientId);
  url.searchParams.set("limit", String(limit));
  url.searchParams.set("offset", String(offset));
  url.searchParams.set("linked_partitioning", "1");
  url.searchParams.set("app_locale", "en");
  return url;
}
const MAX_HTML_BYTES = 2 * 1024 * 1024;
const WEB_CLIENT_TTL_MS = 3 * 60 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 15_000;
// Resolving one playback URL costs two upstream HTTP calls. Every listener in a
// room asks for the same track within seconds of each other, so without a cache
// a four-person room paid eight external requests for one track. The window is
// deliberately short: the resolved CDN URL is itself short-lived, so this only
// collapses the burst around a single track change.
const PLAYBACK_CACHE_TTL_MS = 45_000;
const PLAYBACK_CACHE_MAX_ENTRIES = 256;
const WEB_USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
  "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";

function cleanText(value, fallback = "") {
  const cleaned = [...String(value || "")]
    .map((character) => {
      const code = character.codePointAt(0);
      return code < 32 || code === 127 ? " " : character;
    })
    .join("")
    .replace(/\s+/g, " ")
    .trim();
  return cleaned || fallback;
}

function canonicalCatalogId(providerTrackId) {
  return `soundcloud_${String(providerTrackId)}`;
}

function isSoundCloudPermalink(value) {
  try {
    const parsed = new URL(String(value));
    return parsed.protocol === "https:" &&
      !parsed.username &&
      !parsed.password &&
      ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com", "on.soundcloud.com"]
        .includes(parsed.hostname);
  } catch (_err) {
    return false;
  }
}

function isAllowedResolvedMediaUrl(value) {
  try {
    const parsed = new URL(String(value));
    if (parsed.protocol !== "https:" || parsed.username || parsed.password) return false;
    return parsed.hostname === "sndcdn.com" ||
      parsed.hostname.endsWith(".sndcdn.com") ||
      parsed.hostname === "playback.media-streaming.soundcloud.cloud";
  } catch (_err) {
    return false;
  }
}

function isAllowedTranscodingUrl(value) {
  try {
    const parsed = new URL(String(value));
    return parsed.protocol === "https:" &&
      !parsed.username &&
      !parsed.password &&
      parsed.hostname === "api-v2.soundcloud.com";
  } catch (_err) {
    return false;
  }
}

function extractHydration(html) {
  const marker = "window.__sc_hydration";
  const markerIndex = html.indexOf(marker);
  if (markerIndex < 0) return [];
  const equalsIndex = html.indexOf("=", markerIndex + marker.length);
  const scriptEnd = html.indexOf("</script>", equalsIndex + 1);
  if (equalsIndex < 0 || scriptEnd < 0) return [];
  const json = html.slice(equalsIndex + 1, scriptEnd).trim().replace(/;\s*$/, "");
  try {
    const parsed = JSON.parse(json);
    return Array.isArray(parsed) ? parsed : [];
  } catch (_err) {
    return [];
  }
}

function extractNextData(html) {
  const marker = '<script id="__NEXT_DATA__" type="application/json">';
  const markerIndex = html.indexOf(marker);
  if (markerIndex < 0) return null;
  const jsonStart = markerIndex + marker.length;
  const scriptEnd = html.indexOf("</script>", jsonStart);
  if (scriptEnd < 0) return null;
  try {
    const parsed = JSON.parse(html.slice(jsonStart, scriptEnd));
    return parsed && typeof parsed === "object" ? parsed : null;
  } catch (_err) {
    return null;
  }
}

function selectTranscoding(track) {
  const transcodings = Array.isArray(track?.media?.transcodings)
    ? track.media.transcodings
    : [];
  const usable = transcodings.filter((item) => {
    const protocol = String(item?.format?.protocol || "").toLowerCase();
    return isAllowedTranscodingUrl(item?.url) && item?.snipped !== true &&
      protocol !== "cbc-encrypted-hls" && protocol !== "ctr-encrypted-hls";
  });
  const preference = [
    (item) => item.format?.protocol === "progressive" &&
      String(item.format?.mime_type || "").startsWith("audio/mpeg"),
    (item) => item.format?.protocol === "hls" &&
      String(item.preset || "").startsWith("aac_160"),
    (item) => item.format?.protocol === "hls" &&
      String(item.format?.mime_type || "").startsWith("audio/mpeg"),
    (item) => item.format?.protocol === "hls",
  ];
  for (const matches of preference) {
    const selected = usable.find(matches);
    if (selected) return selected;
  }
  return null;
}

function isPreviewOnly(track) {
  if (track?.policy === "SNIP") return true;
  const duration = Number(track?.duration || 0);
  const fullDuration = Number(track?.full_duration || 0);
  if (fullDuration > duration && duration > 0 && duration <= 30_000) return true;
  const transcodings = Array.isArray(track?.media?.transcodings)
    ? track.media.transcodings
    : [];
  return transcodings.length > 0 && transcodings.every((item) => item?.snipped === true);
}

function defaultPublicWebEnabled(env = process.env) {
  const configured = String(env.SOUNDCLOUD_PUBLIC_WEB_ENABLED || "")
    .trim()
    .toLowerCase();
  if (configured) return configured === "true";
  const nodeEnv = String(env.NODE_ENV || "").trim().toLowerCase();
  return nodeEnv !== "production" && nodeEnv !== "test";
}

// True when the operator never set the flag, so whatever public-web state is
// active comes from the environment-sensitive default and deserves a startup
// notice outside local development.
function publicWebFlagUnset(env = process.env) {
  return String(env.SOUNDCLOUD_PUBLIC_WEB_ENABLED || "").trim() === "";
}

// yt-dlp is a Python process, not a cheap retry. It only runs for native
// failures it can plausibly work around: SoundCloud being unreachable,
// unconfigured, rate-limiting/blocking us, or handing back a stream we cannot
// use. Anything else — a bad URL, a preview-only track, a client mistake — is a
// final answer and must not spawn a process.
const YTDLP_RETRYABLE_CODES = new Set([
  "soundcloud_not_configured",
  "soundcloud_web_client_unavailable",
  "soundcloud_unavailable",
  "soundcloud_track_unplayable",
  "soundcloud_invalid_stream",
]);
const YTDLP_RETRYABLE_UPSTREAM_STATUSES = new Set([401, 403, 404, 429]);

function ytDlpFallbackWarranted(nativeError) {
  if (!nativeError) return false;
  const code = String(nativeError.code || "");
  if (YTDLP_RETRYABLE_CODES.has(code)) return true;
  if (code === "soundcloud_upstream_error") {
    const upstream = Number(nativeError.upstreamStatus);
    return YTDLP_RETRYABLE_UPSTREAM_STATUSES.has(upstream) ||
      (Number.isFinite(upstream) && upstream >= 500);
  }
  return false;
}

class SoundCloudProvider {
  constructor({
    clientId = process.env.SOUNDCLOUD_CLIENT_ID,
    clientSecret = process.env.SOUNDCLOUD_CLIENT_SECRET,
    publicWebEnabled = defaultPublicWebEnabled(),
    apiBase = DEFAULT_API_BASE,
    authBase = DEFAULT_AUTH_BASE,
    webBase = DEFAULT_WEB_BASE,
    mobileWebBase = DEFAULT_MOBILE_WEB_BASE,
    webApiBase = DEFAULT_WEB_API_BASE,
    fetchImpl = globalThis.fetch,
    ytDlp = new YtDlpAdapter(),
    playbackCacheTtlMs = PLAYBACK_CACHE_TTL_MS,
  } = {}) {
    this.clientId = String(clientId || "").trim();
    this.clientSecret = String(clientSecret || "").trim();
    this.publicWebEnabled = Boolean(publicWebEnabled);
    this.apiBase = String(apiBase).replace(/\/$/, "");
    this.authBase = String(authBase).replace(/\/$/, "");
    this.webBase = String(webBase).replace(/\/$/, "");
    this.mobileWebBase = String(mobileWebBase).replace(/\/$/, "");
    this.webApiBase = String(webApiBase).replace(/\/$/, "");
    this.fetchImpl = fetchImpl;
    this.ytDlp = ytDlp;
    this.accessToken = null;
    this.accessTokenExpiresAt = 0;
    this.tokenRequest = null;
    this.webClientId = null;
    this.webClientExpiresAt = 0;
    this.webClientRequest = null;
    this.playbackCacheTtlMs = Math.max(0, Number(playbackCacheTtlMs) || 0);
    // trackId -> { expiresAt, playback } for settled results, plus an in-flight
    // map so simultaneous listeners share one upstream resolution instead of
    // racing each other.
    this.playbackCache = new Map();
    this.playbackRequests = new Map();
  }

  get usesOfficialApi() {
    return Boolean(this.clientId && this.clientSecret && this.fetchImpl);
  }

  get isConfigured() {
    return this.searchConfigured || Boolean(this.ytDlp?.isAvailable);
  }

  get searchConfigured() {
    return Boolean(this.fetchImpl && (this.usesOfficialApi || this.publicWebEnabled));
  }

  get ytDlpStatus() {
    return this.ytDlp?.status || { enabled: false, available: false, version: null };
  }

  get mode() {
    if (this.usesOfficialApi) return "official";
    if (this.publicWebEnabled) return "public_web";
    return this.ytDlp?.isAvailable ? "yt_dlp" : "disabled";
  }

  async initialize() {
    if (typeof this.ytDlp?.initialize === "function") {
      await this.ytDlp.initialize();
    }
    return this.ytDlpStatus;
  }

  async search(rawQuery, { limit = 20, offset = 0 } = {}) {
    const query = cleanText(rawQuery);
    if (query.length < 2 || query.length > 120) {
      const error = new Error("Поисковый запрос должен содержать от 2 до 120 символов");
      error.status = 400;
      error.code = "soundcloud_invalid_query";
      throw error;
    }
    const safeLimit = Math.max(1, Math.min(MAX_RESULTS, Number(limit) || 20));
    const safeOffset = requireNonNegativeInt(offset, 0);
    if (this.usesOfficialApi) return this._officialSearch(query, safeLimit, safeOffset);
    this._assertPublicWebEnabled();
    const payload = await this._webJson((webClientId) =>
      searchTracksUrl(this.webApiBase, query, webClientId, safeLimit, safeOffset),
    );
    return this._normalizeCollection(payload);
  }

  async resolveUrl(rawUrl) {
    const permalink = this._normalizePermalink(rawUrl);
    try {
      return await this._nativeResolveUrl(permalink);
    } catch (error) {
      const fallback = await this._ytDlpResolve(permalink, {
        nativeError: error,
      });
      return fallback.track;
    }
  }

  async _nativeResolveUrl(permalink) {
    if (this.usesOfficialApi && !this.publicWebEnabled) {
      const payload = await this._officialJson((() => {
        const url = new URL(`${this.apiBase}/resolve`);
        url.searchParams.set("url", permalink);
        return url;
      })());
      const normalized = this._normalizeTrack(payload);
      if (normalized) return normalized;
      const error = new Error("Ссылка не ведёт на публичный трек SoundCloud");
      error.status = 400;
      error.code = "soundcloud_invalid_track_url";
      throw error;
    }
    this._assertPublicWebEnabled();
    const payload = await this._webJson((webClientId) => {
      const url = new URL(`${this.webApiBase}/resolve`);
      url.searchParams.set("url", permalink);
      url.searchParams.set("client_id", webClientId);
      return url;
    });
    if (isPreviewOnly(payload)) throw this._previewOnlyError();
    const normalized = this._normalizeTrack(payload);
    if (normalized) return normalized;
    const error = new Error("Ссылка не ведёт на публичный трек SoundCloud");
    error.status = 400;
    error.code = "soundcloud_invalid_track_url";
    throw error;
  }

  async playback(providerTrackId, { permalinkUrl = null } = {}) {
    const safeId = String(providerTrackId || "").trim();
    if (!/^\d+$/.test(safeId)) {
      const error = new Error("Некорректный SoundCloud track id");
      error.status = 400;
      error.code = "soundcloud_invalid_track_id";
      throw error;
    }
    const permalink = String(permalinkUrl || "").trim();
    // The cache key includes the permalink because the yt-dlp fallback path
    // depends on it: the same id with and without a permalink can legitimately
    // resolve differently.
    const cacheKey = `${safeId}|${permalink}`;
    const cached = this._cachedPlayback(cacheKey);
    if (cached) return cached;

    const inFlight = this.playbackRequests.get(cacheKey);
    if (inFlight) return inFlight;

    const request = this._resolvePlayback(safeId, permalink)
      .then((playback) => {
        this._cachePlayback(cacheKey, playback);
        return playback;
      })
      .finally(() => {
        if (this.playbackRequests.get(cacheKey) === request) {
          this.playbackRequests.delete(cacheKey);
        }
      });
    this.playbackRequests.set(cacheKey, request);
    return request;
  }

  async _resolvePlayback(safeId, permalink) {
    try {
      return await this._nativePlayback(safeId);
    } catch (error) {
      if (!isSoundCloudPermalink(permalink)) throw error;
      const fallback = await this._ytDlpResolve(permalink, {
        expectedTrackId: safeId,
        nativeError: error,
      });
      return fallback.playback;
    }
  }

  _cachedPlayback(cacheKey) {
    if (this.playbackCacheTtlMs <= 0) return null;
    const entry = this.playbackCache.get(cacheKey);
    if (!entry) return null;
    if (entry.expiresAt <= Date.now()) {
      this.playbackCache.delete(cacheKey);
      return null;
    }
    return entry.playback;
  }

  _cachePlayback(cacheKey, playback) {
    if (this.playbackCacheTtlMs <= 0) return;
    // Map preserves insertion order and every entry shares one TTL, so expiring
    // from the front stops at the first live entry.
    const now = Date.now();
    for (const [key, entry] of this.playbackCache) {
      if (entry.expiresAt > now) break;
      this.playbackCache.delete(key);
    }
    this.playbackCache.delete(cacheKey);
    this.playbackCache.set(cacheKey, {
      playback,
      expiresAt: now + this.playbackCacheTtlMs,
    });
    while (this.playbackCache.size > PLAYBACK_CACHE_MAX_ENTRIES) {
      this.playbackCache.delete(this.playbackCache.keys().next().value);
    }
  }

  async _nativePlayback(safeId) {
    if (this.usesOfficialApi) {
      try {
        return await this._officialPlayback(safeId);
      } catch (error) {
        if (!this.publicWebEnabled ||
          ![401, 403, 404].includes(error.upstreamStatus) &&
          error.code !== "soundcloud_track_unplayable") {
          throw error;
        }
      }
    }
    this._assertPublicWebEnabled();
    let lastError;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await this._publicPlayback(safeId);
      } catch (error) {
        lastError = error;
        if (attempt > 0 || ![401, 403, 404].includes(error.upstreamStatus)) throw error;
        this._invalidateWebClient();
      }
    }
    throw lastError;
  }

  async _ytDlpResolve(permalink, { expectedTrackId = null, nativeError } = {}) {
    if (!this.ytDlp?.isAvailable || !ytDlpFallbackWarranted(nativeError)) {
      throw nativeError;
    }
    let resolved;
    try {
      resolved = await this.ytDlp.resolve(permalink, { expectedTrackId });
    } catch (error) {
      if (!error.cause && nativeError) error.cause = nativeError;
      throw error;
    }
    return {
      track: {
        catalogId: canonicalCatalogId(resolved.providerTrackId),
        provider: "soundcloud",
        providerTrackId: resolved.providerTrackId,
        permalinkUrl: resolved.permalinkUrl,
        title: resolved.title,
        artist: resolved.artist,
        artworkUrl: resolved.artworkUrl,
        durationMs: resolved.durationMs,
        playbackCount: resolved.playbackCount,
        access: "playable",
        downloadable: false,
      },
      playback: resolved.playback,
    };
  }

  async _officialSearch(query, limit, offset = 0) {
    const url = new URL(`${this.apiBase}/tracks`);
    url.searchParams.set("q", query);
    url.searchParams.set("access", "playable");
    url.searchParams.set("limit", String(limit));
    url.searchParams.set("offset", String(offset));
    url.searchParams.set("linked_partitioning", "true");
    try {
      const payload = await this._officialJson(url);
      return this._normalizeCollection(payload);
    } catch (error) {
      if (!this.publicWebEnabled || ![401, 403].includes(error.upstreamStatus)) throw error;
      const payload = await this._webJson((webClientId) =>
        searchTracksUrl(this.webApiBase, query, webClientId, limit, offset),
      );
      return this._normalizeCollection(payload);
    }
  }

  async _officialPlayback(providerTrackId) {
    const payload = await this._officialJson(
      new URL(`${this.apiBase}/tracks/${encodeURIComponent(providerTrackId)}/streams`),
    );
    const candidates = [
      ["hls_aac_160_url", "hls", "aac"],
      ["http_aac_160_url", "progressive", "aac"],
      ["hls_mp3_128_url", "hls", "mp3"],
      ["http_mp3_128_url", "progressive", "mp3"],
      ["hls_opus_64_url", "hls", "opus"],
    ];
    for (const [key, protocol, codec] of candidates) {
      const url = String(payload?.[key] || "").trim();
      if (url.startsWith("https://")) return { url, protocol, codec };
    }
    for (const [key, value] of Object.entries(payload || {})) {
      const url = String(value || "").trim();
      if (key.endsWith("_url") && url.startsWith("https://")) {
        return { url, protocol: key.startsWith("hls_") ? "hls" : "progressive", codec: null };
      }
    }
    throw this._unplayableError();
  }

  async _publicPlayback(providerTrackId) {
    const track = await this._webJson((webClientId) => {
      const url = new URL(`${this.webApiBase}/tracks/${encodeURIComponent(providerTrackId)}`);
      url.searchParams.set("client_id", webClientId);
      return url;
    }, { retryCredentials: false });
    if (isPreviewOnly(track)) throw this._previewOnlyError();
    const transcoding = selectTranscoding(track);
    if (!track?.streamable || !transcoding) throw this._unplayableError();
    const authorization = String(track.track_authorization || "").trim();
    const resolved = await this._webJson((webClientId) => {
      const url = new URL(transcoding.url);
      url.searchParams.set("client_id", webClientId);
      if (authorization) url.searchParams.set("track_authorization", authorization);
      return url;
    }, { retryCredentials: false });
    const mediaUrl = String(resolved?.url || "").trim();
    if (!isAllowedResolvedMediaUrl(mediaUrl)) {
      const error = new Error("SoundCloud вернул недопустимый адрес аудиопотока");
      error.status = 502;
      error.code = "soundcloud_invalid_stream";
      throw error;
    }
    const mime = String(transcoding.format?.mime_type || "").toLowerCase();
    return {
      url: mediaUrl,
      protocol: String(transcoding.format?.protocol || "unknown"),
      codec: mime.includes("mpeg") ? "mp3" : (mime.includes("mp4") ? "aac" : null),
    };
  }

  _normalizeCollection(payload) {
    const collection = Array.isArray(payload) ? payload : payload?.collection;
    if (!Array.isArray(collection)) return [];
    const tracks = collection.map((track) => this._normalizeTrack(track)).filter(Boolean);
    // `linked_partitioning` responses carry a `next_href` cursor when more
    // pages exist. The offset is re-parsed instead of blindly trusted so a
    // malformed cursor can never loop the client back to page one.
    const nextHref = typeof payload?.next_href === "string" ? payload.next_href : "";
    if (nextHref) {
      try {
        const parsedOffset = requireNonNegativeInt(
          new URL(nextHref, this.webApiBase).searchParams.get("offset"),
          NaN,
        );
        if (Number.isFinite(parsedOffset)) tracks.nextOffset = parsedOffset;
      } catch {
        // An unparsable cursor simply ends pagination.
      }
    }
    return tracks;
  }

  _normalizeTrack(track) {
    const providerTrackId = String(track?.id || "").trim();
    const permalinkUrl = String(track?.permalink_url || "").trim();
    const title = cleanText(track?.title);
    if (track?.kind && track.kind !== "track") return null;
    if (!providerTrackId || !title || !isSoundCloudPermalink(permalinkUrl)) return null;
    if (track?.streamable === false || isPreviewOnly(track)) return null;
    if (track?.media && !selectTranscoding(track)) return null;
    return {
      catalogId: canonicalCatalogId(providerTrackId),
      provider: "soundcloud",
      providerTrackId,
      permalinkUrl,
      title,
      artist: cleanText(
        track?.metadata_artist || track?.publisher_metadata?.artist || track?.user?.username,
        "Неизвестный исполнитель",
      ),
      artworkUrl: this._normalizeArtworkUrl(track?.artwork_url || track?.user?.avatar_url),
      durationMs: Number.isFinite(Number(track?.full_duration ?? track?.duration))
        ? Math.max(0, Math.round(Number(track.full_duration ?? track.duration)))
        : null,
      playbackCount: track?.playback_count == null
        ? null
        : (Number.isFinite(Number(track.playback_count))
          ? Math.max(0, Math.round(Number(track.playback_count)))
          : null),
      access: cleanText(track?.access || track?.policy, "playable"),
      downloadable: Boolean(track?.downloadable),
    };
  }

  // Artwork URLs are served to every client and fetched from listener
  // devices, so they follow the same CDN allowlist as stream URLs; anything
  // else would let a track's metadata point listeners at arbitrary hosts.
  _normalizeArtworkUrl(rawUrl) {
    const value = String(rawUrl || "").trim();
    return isAllowedResolvedMediaUrl(value) ? value : null;
  }

  _normalizePermalink(rawUrl) {
    const value = String(rawUrl || "").trim();
    if (!isSoundCloudPermalink(value)) {
      const error = new Error("Введите корректную HTTPS-ссылку на трек SoundCloud");
      error.status = 400;
      error.code = "soundcloud_invalid_url";
      throw error;
    }
    const parsed = new URL(value);
    parsed.hash = "";
    return parsed.toString();
  }

  async _soundCloudPage(initialUrl) {
    let current = initialUrl;
    for (let redirect = 0; redirect <= 4; redirect += 1) {
      let response;
      try {
        response = await this.fetchImpl(current, {
          headers: this._webHeaders("text/html,application/xhtml+xml"),
          redirect: "manual",
          signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
        });
      } catch (error) {
        throw this._networkError(error);
      }
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        if (redirect === 4) throw this._upstreamError(response.status, "Слишком много перенаправлений");
        const location = response.headers?.get?.("location");
        const next = new URL(String(location || ""), current).toString();
        if (!isSoundCloudPermalink(next)) {
          const error = new Error("SoundCloud перенаправил ссылку на недопустимый адрес");
          error.status = 400;
          error.code = "soundcloud_invalid_redirect";
          throw error;
        }
        current = next;
        continue;
      }
      if (!response.ok) throw this._upstreamError(response.status);
      const contentLength = Number(response.headers?.get?.("content-length"));
      if (Number.isFinite(contentLength) && contentLength > MAX_HTML_BYTES) {
        throw this._upstreamError(502, "Страница SoundCloud слишком большая");
      }
      const html = await response.text();
      if (Buffer.byteLength(html, "utf8") > MAX_HTML_BYTES) {
        throw this._upstreamError(502, "Страница SoundCloud слишком большая");
      }
      return { url: current, html };
    }
    throw this._upstreamError(502);
  }

  async _webClient() {
    if (this.webClientId && Date.now() < this.webClientExpiresAt) return this.webClientId;
    this.webClientRequest ??= this._bootstrapWebClient().finally(() => {
      this.webClientRequest = null;
    });
    return this.webClientRequest;
  }

  async _bootstrapWebClient() {
    const bootstrapPages = [
      `${this.mobileWebBase}/search/sounds?q=resonanse`,
      `${this.webBase}/search/sounds?q=resonanse`,
    ];
    let lastError = null;
    for (const url of [...new Set(bootstrapPages)]) {
      try {
        const page = await this._soundCloudPage(url);
        const hydration = extractHydration(page.html);
        const hydratedClientId = this._rememberHydratedClient(hydration);
        if (hydratedClientId) return hydratedClientId;
        const nextData = extractNextData(page.html);
        const mobileClientId = this._rememberWebClientId(nextData?.runtimeConfig?.clientId);
        if (mobileClientId) return mobileClientId;
      } catch (error) {
        lastError = error;
      }
    }
    const error = new Error("SoundCloud сейчас недоступен, попробуйте позже");
    error.status = 503;
    error.code = "soundcloud_web_client_unavailable";
    if (lastError) error.cause = lastError;
    throw error;
  }

  _rememberHydratedClient(hydration) {
    return this._rememberWebClientId(
      hydration.find((item) => item?.hydratable === "apiClient")?.data?.id || "",
    );
  }

  _rememberWebClientId(value) {
    const clientId = String(value || "").trim();
    if (!/^[A-Za-z0-9_-]{20,128}$/.test(clientId)) return null;
    this.webClientId = clientId;
    this.webClientExpiresAt = Date.now() + WEB_CLIENT_TTL_MS;
    return clientId;
  }

  _invalidateWebClient() {
    this.webClientId = null;
    this.webClientExpiresAt = 0;
  }

  async _webJson(buildUrl, { retryCredentials = true } = {}) {
    let lastError;
    const attempts = retryCredentials ? 2 : 1;
    for (let attempt = 0; attempt < attempts; attempt += 1) {
      const webClientId = await this._webClient();
      const url = buildUrl(webClientId);
      let response;
      try {
        response = await this.fetchImpl(url, {
          headers: this._webHeaders("application/json"),
          redirect: "error",
          signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
        });
      } catch (error) {
        throw this._networkError(error);
      }
      if (response.ok) return response.json();
      lastError = this._upstreamError(response.status);
      if (attempt === 0 && [401, 403].includes(response.status)) {
        this._invalidateWebClient();
        continue;
      }
      throw lastError;
    }
    throw lastError;
  }

  _webHeaders(accept) {
    return {
      accept,
      "accept-language": "en-US,en;q=0.9",
      "user-agent": WEB_USER_AGENT,
    };
  }

  async _officialJson(url) {
    if (!this.usesOfficialApi) {
      const error = new Error("SoundCloud API не настроен");
      error.status = 503;
      error.code = "soundcloud_not_configured";
      throw error;
    }
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const token = await this._token();
      const response = await this.fetchImpl(url, {
        headers: {
          accept: "application/json; charset=utf-8",
          Authorization: `OAuth ${token}`,
        },
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
      if (response.ok) return response.json();
      if (attempt === 0 && response.status === 401) {
        this.accessToken = null;
        this.accessTokenExpiresAt = 0;
        continue;
      }
      throw this._upstreamError(response.status);
    }
    throw this._upstreamError(401);
  }

  async _token() {
    if (this.accessToken && Date.now() < this.accessTokenExpiresAt) return this.accessToken;
    this.tokenRequest ??= this._requestToken().finally(() => {
      this.tokenRequest = null;
    });
    return this.tokenRequest;
  }

  async _requestToken() {
    const basic = Buffer.from(`${this.clientId}:${this.clientSecret}`, "utf8").toString("base64");
    const response = await this.fetchImpl(`${this.authBase}/oauth/token`, {
      method: "POST",
      headers: {
        accept: "application/json; charset=utf-8",
        "content-type": "application/x-www-form-urlencoded",
        Authorization: `Basic ${basic}`,
      },
      body: "grant_type=client_credentials",
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    });
    if (!response.ok) {
      const error = new Error(`Не удалось авторизовать SoundCloud API (${response.status})`);
      error.status = 502;
      error.code = "soundcloud_auth_failed";
      throw error;
    }
    const payload = await response.json();
    const token = String(payload?.access_token || "").trim();
    if (!token) {
      const error = new Error("SoundCloud API не вернул access token");
      error.status = 502;
      error.code = "soundcloud_auth_failed";
      throw error;
    }
    const expiresIn = Math.max(120, Number(payload?.expires_in) || 3600);
    this.accessToken = token;
    this.accessTokenExpiresAt = Date.now() + Math.max(60, expiresIn - 60) * 1000;
    return token;
  }

  _assertPublicWebEnabled() {
    if (this.publicWebEnabled && this.fetchImpl) return;
    const error = new Error("Публичный каталог SoundCloud отключён");
    error.status = 503;
    error.code = "soundcloud_not_configured";
    throw error;
  }

  _upstreamError(status, message = null) {
    const error = new Error(message || "SoundCloud сейчас недоступен, попробуйте позже");
    error.status = status === 429 ? 429 : 502;
    error.upstreamStatus = Number(status);
    error.code = "soundcloud_upstream_error";
    return error;
  }

  _networkError(cause) {
    const error = new Error("SoundCloud сейчас недоступен, попробуйте позже");
    error.status = 503;
    error.code = "soundcloud_unavailable";
    error.cause = cause;
    return error;
  }

  _unplayableError() {
    const error = new Error("Трек SoundCloud недоступен для воспроизведения");
    error.status = 409;
    error.code = "soundcloud_track_unplayable";
    return error;
  }


  _previewOnlyError() {
    const error = new Error("SoundCloud предоставляет только короткое превью этого трека");
    error.status = 409;
    error.code = "soundcloud_preview_only";
    return error;
  }
}

module.exports = {
  SoundCloudProvider,
  canonicalCatalogId,
  isSoundCloudPermalink,
  isAllowedResolvedMediaUrl,
  isAllowedTranscodingUrl,
  extractHydration,
  extractNextData,
  selectTranscoding,
  isPreviewOnly,
  defaultPublicWebEnabled,
  publicWebFlagUnset,
  ytDlpFallbackWarranted,
  cleanText,
};

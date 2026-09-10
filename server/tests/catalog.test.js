const fs = require("fs");
const os = require("os");
const path = require("path");

const { CatalogDownloader, isAllowedSoundCloudMediaUrl } = require("../catalog/downloader");
const { CatalogService } = require("../catalog/service");
const { CatalogStorage, assertSeparateRoots } = require("../catalog/storage");
const {
  publicCatalogFailure,
  privateCatalogDiagnostic,
} = require("../catalog/errors");
const {
  SoundCloudProvider,
  extractHydration,
  extractNextData,
  selectTranscoding,
  defaultPublicWebEnabled,
  publicWebFlagUnset,
} = require("../catalog/soundcloud_provider");
const { YtDlpAdapter } = require("../catalog/ytdlp_adapter");

function fakeResponse(payload, { status = 200, headers = {} } = {}) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (name) => headers[String(name).toLowerCase()] ?? null },
    json: async () => payload,
    text: async () => typeof payload === "string" ? payload : JSON.stringify(payload),
  };
}

function hydrationHtml(items) {
  return `<html><script>window.__sc_hydration = ${JSON.stringify(items)};</script></html>`;
}

describe("catalog error boundary", () => {
  test("keeps public errors stable and redacts URLs, secrets and local paths", () => {
    const error = new Error(
      "ffmpeg failed for https://media.example/track?Signature=top-secret " +
      "at C:\\Users\\Max\\catalog\\track.mp3 token=raw-token",
    );
    error.code = "catalog_tool_failed";

    expect(publicCatalogFailure(error)).toEqual({
      code: "catalog_tool_failed",
      message: "Не удалось обработать аудио",
      status: 502,
    });
    const diagnostic = privateCatalogDiagnostic(error);
    expect(diagnostic).toContain("[url]");
    expect(diagnostic).toContain("[local-path]");
    expect(diagnostic).toContain("token=[redacted]");
    expect(diagnostic).not.toContain("top-secret");
    expect(diagnostic).not.toContain("raw-token");
    expect(diagnostic).not.toContain("Users\\Max");
  });

  test("maps yt-dlp failures to stable public errors", () => {
    const error = new Error("yt-dlp failed for https://soundcloud.com/private");
    error.code = "soundcloud_ytdlp_failed";
    error.status = 502;
    expect(publicCatalogFailure(error)).toEqual({
      code: "soundcloud_ytdlp_failed",
      message: "Не удалось получить поток SoundCloud",
      status: 502,
    });
  });

  test("never exposes the private ingestion diagnostic in a public track", async () => {
    const service = new CatalogService({
      db: {
        getCatalogTrack: jest.fn(async () => ({
          catalog_id: "soundcloud_failed",
          provider: "soundcloud",
          provider_track_id: "failed",
          permalink_url: "https://soundcloud.com/artist/failed",
          title: "Failed",
          artist: "Artist",
          storage_state: "failed",
        })),
        getCatalogIngestionJob: jest.fn(async () => ({
          job_id: "failed-job",
          status: "failed",
          attempts: 1,
          last_error_code: "catalog_tool_failed",
          last_error: "Не удалось обработать аудио",
          last_error_diagnostic: "token=private-diagnostic",
        })),
      },
      storage: { storageBytes: () => 0 },
      provider: { isConfigured: true, mode: "public_web" },
      downloader: { maxFileBytes: 1024 },
    });

    const track = await service.getTrack("soundcloud_failed");
    expect(track.ingestion).toEqual({
      id: "failed-job",
      status: "failed",
      attempts: 1,
      errorCode: "catalog_tool_failed",
      error: "Не удалось обработать аудио",
    });
    expect(JSON.stringify(track)).not.toContain("private-diagnostic");
  });
});

function nextDataHtml(payload) {
  return `<html><script id="__NEXT_DATA__" type="application/json">${JSON.stringify(payload)}</script></html>`;
}

describe("SoundCloud catalog provider", () => {
  test("enables public-web by default only for explicit development", () => {
    expect(defaultPublicWebEnabled({ NODE_ENV: "development" })).toBe(true);
    expect(defaultPublicWebEnabled({})).toBe(true);
    expect(defaultPublicWebEnabled({ NODE_ENV: "test" })).toBe(false);
    expect(defaultPublicWebEnabled({ NODE_ENV: "production" })).toBe(false);
    expect(defaultPublicWebEnabled({
      NODE_ENV: "development",
      SOUNDCLOUD_PUBLIC_WEB_ENABLED: "false",
    })).toBe(false);
    expect(defaultPublicWebEnabled({
      NODE_ENV: "production",
      SOUNDCLOUD_PUBLIC_WEB_ENABLED: "true",
    })).toBe(true);
  });

  test("detects an unset public-web flag so the development default can be surfaced", () => {
    expect(publicWebFlagUnset({})).toBe(true);
    expect(publicWebFlagUnset({
      NODE_ENV: "production",
      SOUNDCLOUD_PUBLIC_WEB_ENABLED: "true",
    })).toBe(false);
    expect(publicWebFlagUnset({
      SOUNDCLOUD_PUBLIC_WEB_ENABLED: "false",
    })).toBe(false);
  });

  test("keeps only allowlisted SoundCloud CDN artwork URLs", () => {
    const provider = new SoundCloudProvider({});
    const baseTrack = {
      kind: "track",
      id: 77,
      title: "Track",
      permalink_url: "https://soundcloud.com/a/track",
      duration: 90_000,
    };
    expect(provider._normalizeTrack({
      ...baseTrack,
      artwork_url: "https://tracker.example.com/pixel.jpg?user=1",
    })).toMatchObject({ artworkUrl: null });
    expect(provider._normalizeTrack({
      ...baseTrack,
      user: { avatar_url: "https://t4.example.com/avatar-large.png" },
    })).toMatchObject({ artworkUrl: null });
    expect(provider._normalizeTrack({
      ...baseTrack,
      artwork_url: "https://i1.sndcdn.com/artworks-cover-large.jpg",
    })).toMatchObject({
      artworkUrl: "https://i1.sndcdn.com/artworks-cover-large.jpg",
    });
  });

  test("searches playable tracks and normalizes metadata", async () => {
    const calls = [];
    const provider = new SoundCloudProvider({
      clientId: "client",
      clientSecret: "secret",
      fetchImpl: async (url, options) => {
        calls.push({ url: String(url), options });
        if (String(url).endsWith("/oauth/token")) {
          return fakeResponse({ access_token: "access", expires_in: 3600 });
        }
        return fakeResponse({
          collection: [{
            id: 42,
            title: "  Test   Track ",
            permalink_url: "https://soundcloud.com/artist/test-track",
            metadata_artist: "Artist",
            artwork_url: "https://i1.sndcdn.com/artworks-test.jpg",
            duration: 123456,
            playback_count: 1500000,
            access: "playable",
          }],
        });
      },
    });

    await expect(provider.search("test track", { limit: 9 })).resolves.toEqual([
      expect.objectContaining({
        catalogId: "soundcloud_42",
        providerTrackId: "42",
        title: "Test Track",
        artist: "Artist",
        durationMs: 123456,
        playbackCount: 1500000,
      }),
    ]);
    const search = new URL(calls[1].url);
    expect(search.searchParams.get("q")).toBe("test track");
    expect(search.searchParams.get("access")).toBe("playable");
    expect(calls[1].options.headers.Authorization).toBe("OAuth access");
  });

  test("rejects an unconfigured provider without leaking credentials", async () => {
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: false,
    });
    await expect(provider.search("valid query")).rejects.toMatchObject({
      code: "soundcloud_not_configured",
      status: 503,
    });
  });

  test("extracts public web hydration without evaluating page scripts", () => {
    const html = hydrationHtml([
      { hydratable: "apiClient", data: { id: "a".repeat(32) } },
      { hydratable: "sound", data: { id: 42, kind: "track" } },
    ]);
    expect(extractHydration(html)).toEqual(expect.arrayContaining([
      expect.objectContaining({ hydratable: "apiClient" }),
      expect.objectContaining({ hydratable: "sound" }),
    ]));
    expect(extractHydration("<script>window.__sc_hydration = broken;</script>"))
      .toEqual([]);
    expect(extractNextData(nextDataHtml({ runtimeConfig: { clientId: "x".repeat(32) } })))
      .toMatchObject({ runtimeConfig: { clientId: "x".repeat(32) } });
    expect(extractNextData('<script id="__NEXT_DATA__" type="application/json">broken</script>'))
      .toBeNull();
  });

  test("searches through the public web catalog without developer credentials", async () => {
    const calls = [];
    const webClientId = "w".repeat(32);
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async (url) => {
        calls.push(String(url));
        if (String(url).startsWith("https://m.soundcloud.com/search/sounds")) {
          return fakeResponse(nextDataHtml({
            runtimeConfig: { clientId: webClientId },
          }));
        }
        return fakeResponse({
          collection: [{
            id: 55,
            kind: "track",
            title: "Public Track",
            permalink_url: "https://soundcloud.com/artist/public-track",
            streamable: true,
            policy: "ALLOW",
            duration: 1000,
            user: { username: "Artist" },
            media: {
              transcodings: [{
                url: "https://api-v2.soundcloud.com/media/track/stream/progressive",
                preset: "mp3_0_1",
                snipped: false,
                format: { protocol: "progressive", mime_type: "audio/mpeg" },
              }],
            },
          }],
        });
      },
    });

    await expect(provider.search("public track")).resolves.toEqual([
      expect.objectContaining({ catalogId: "soundcloud_55", title: "Public Track" }),
    ]);
    const searchUrl = new URL(calls[1]);
    expect(searchUrl.hostname).toBe("api-v2.soundcloud.com");
    expect(searchUrl.searchParams.get("client_id")).toBe(webClientId);
  });

  test("web search honors the offset cursor and reports the next page", async () => {
    const calls = [];
    const webClientId = "p".repeat(32);
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async (url) => {
        calls.push(String(url));
        if (String(url).startsWith("https://m.soundcloud.com/search/sounds")) {
          return fakeResponse(nextDataHtml({ runtimeConfig: { clientId: webClientId } }));
        }
        return fakeResponse({
          collection: [{ id: 99, kind: "track", title: "Paged", permalink_url: "https://soundcloud.com/a/paged" }],
          next_href: "https://api-v2.soundcloud.com/search/tracks?q=paged&offset=40&linked_partitioning=1",
        });
      },
    });

    const found = await provider.search("paged", { limit: 20, offset: 20 });
    expect(found[0]).toEqual(expect.objectContaining({ catalogId: "soundcloud_99" }));
    expect(found.nextOffset).toBe(40);
    const searchUrl = new URL(calls[1]);
    expect(searchUrl.searchParams.get("offset")).toBe("20");
  });

  test("falls back to the legacy web bootstrap when the mobile page is unavailable", async () => {
    const webClientId = "f".repeat(32);
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async (url) => {
        if (String(url).startsWith("https://m.soundcloud.com/")) {
          throw new TypeError("fetch failed");
        }
        if (String(url).startsWith("https://soundcloud.com/")) {
          return fakeResponse(hydrationHtml([
            { hydratable: "apiClient", data: { id: webClientId } },
          ]));
        }
        return fakeResponse({ collection: [] });
      },
    });

    await expect(provider.search("fallback query")).resolves.toEqual([]);
  });

  test("maps an unavailable public bootstrap to a safe service error", async () => {
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async () => {
        throw new TypeError("fetch failed");
      },
    });

    await expect(provider.search("offline query")).rejects.toMatchObject({
      code: "soundcloud_web_client_unavailable",
      status: 503,
      message: "SoundCloud сейчас недоступен, попробуйте позже",
    });
  });

  test("resolves a public permalink and gets a fresh signed stream", async () => {
    const webClientId = "p".repeat(32);
    const track = {
      id: 77,
      kind: "track",
      title: "Imported Track",
      permalink_url: "https://soundcloud.com/artist/imported-track",
      streamable: true,
      policy: "ALLOW",
      track_authorization: "track-auth-token",
      duration: 42000,
      user: { username: "Artist" },
      media: {
        transcodings: [{
          url: "https://api-v2.soundcloud.com/media/track/stream/progressive",
          preset: "mp3_0_1",
          snipped: false,
          format: { protocol: "progressive", mime_type: "audio/mpeg" },
        }],
      },
    };
    const calls = [];
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async (url) => {
        calls.push(String(url));
        if (String(url).startsWith("https://m.soundcloud.com/search/sounds")) {
          return fakeResponse(nextDataHtml({
            runtimeConfig: { clientId: webClientId },
          }));
        }
        if (String(url).startsWith("https://api-v2.soundcloud.com/resolve")) {
          return fakeResponse(track);
        }
        if (String(url).startsWith("https://api-v2.soundcloud.com/tracks/77")) {
          return fakeResponse(track);
        }
        return fakeResponse({
          url: "https://cf-media.sndcdn.com/signed-track.mp3?Policy=temporary",
        });
      },
    });

    await expect(provider.resolveUrl(track.permalink_url)).resolves.toMatchObject({
      providerTrackId: "77",
      title: "Imported Track",
    });
    await expect(provider.playback("77")).resolves.toMatchObject({
      protocol: "progressive",
      codec: "mp3",
      url: expect.stringContaining("cf-media.sndcdn.com"),
    });
    const resolverUrl = new URL(calls.at(-1));
    expect(resolverUrl.searchParams.get("client_id")).toBe(webClientId);
    expect(resolverUrl.searchParams.get("track_authorization")).toBe("track-auth-token");
  });

  test("rejects preview-only and attacker-controlled transcodings", async () => {
    expect(selectTranscoding({
      media: {
        transcodings: [{
          url: "https://evil.example/internal",
          snipped: false,
          format: { protocol: "progressive", mime_type: "audio/mpeg" },
        }],
      },
    })).toBeNull();

    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
    });
    provider.webClientId = "z".repeat(32);
    provider.webClientExpiresAt = Date.now() + 60_000;
    provider.fetchImpl = async () => fakeResponse({
      id: 88,
      kind: "track",
      streamable: true,
      policy: "SNIP",
      duration: 30000,
      full_duration: 180000,
      media: { transcodings: [] },
    });
    await expect(provider.playback("88")).rejects.toMatchObject({
      code: "soundcloud_preview_only",
      status: 409,
    });
  });

  test("shares one upstream resolution across listeners of the same track", async () => {
    const webClientId = "c".repeat(32);
    const track = {
      id: 606,
      kind: "track",
      title: "Shared Track",
      permalink_url: "https://soundcloud.com/artist/shared-track",
      streamable: true,
      policy: "ALLOW",
      track_authorization: "auth",
      duration: 60000,
      user: { username: "Artist" },
      media: {
        transcodings: [{
          url: "https://api-v2.soundcloud.com/media/track/stream/progressive",
          preset: "mp3_0_1",
          snipped: false,
          format: { protocol: "progressive", mime_type: "audio/mpeg" },
        }],
      },
    };
    let trackRequests = 0;
    let resolveRequests = 0;
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async (url) => {
        const target = String(url);
        if (target.startsWith("https://m.soundcloud.com/search/sounds")) {
          return fakeResponse(nextDataHtml({
            runtimeConfig: { clientId: webClientId },
          }));
        }
        if (target.startsWith("https://api-v2.soundcloud.com/tracks/606")) {
          trackRequests += 1;
          return fakeResponse(track);
        }
        resolveRequests += 1;
        return fakeResponse({
          url: "https://cf-media.sndcdn.com/shared-track.mp3?Policy=temporary",
        });
      },
    });

    // Four listeners in a room ask at once: one upstream pair, not four.
    const results = await Promise.all([
      provider.playback("606"),
      provider.playback("606"),
      provider.playback("606"),
      provider.playback("606"),
    ]);
    for (const result of results) {
      expect(result.url).toContain("shared-track.mp3");
    }
    expect(trackRequests).toBe(1);
    expect(resolveRequests).toBe(1);

    // A later listener inside the TTL is served from the cache.
    await expect(provider.playback("606")).resolves.toMatchObject({
      protocol: "progressive",
    });
    expect(trackRequests).toBe(1);
    expect(resolveRequests).toBe(1);

    // An expired entry resolves again rather than serving a stale signed URL.
    for (const entry of provider.playbackCache.values()) {
      entry.expiresAt = Date.now() - 1;
    }
    await expect(provider.playback("606")).resolves.toMatchObject({
      protocol: "progressive",
    });
    expect(trackRequests).toBe(2);
    expect(resolveRequests).toBe(2);
  });

  test("rejects non-SoundCloud import URLs before making a request", async () => {
    const fetchImpl = jest.fn();
    const provider = new SoundCloudProvider({ clientId: "", clientSecret: "", fetchImpl });
    await expect(provider.resolveUrl("https://soundcloud.com.evil.test/a/b"))
      .rejects.toMatchObject({ code: "soundcloud_invalid_url", status: 400 });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  test("falls back to yt-dlp for a valid permalink when public-web bootstrap fails", async () => {
    const resolved = {
      providerTrackId: "909",
      permalinkUrl: "https://soundcloud.com/artist/fallback-track",
      title: "Fallback Track",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 120000,
      playbackCount: 99,
      playback: {
        url: "https://cf-media.sndcdn.com/fallback.mp3",
        protocol: "progressive",
        codec: "mp3",
      },
    };
    const ytDlp = {
      isAvailable: true,
      status: { enabled: true, available: true, version: "test" },
      resolve: jest.fn(async () => resolved),
    };
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      fetchImpl: async () => {
        throw new TypeError("fetch failed");
      },
      ytDlp,
    });

    await expect(provider.resolveUrl(resolved.permalinkUrl)).resolves.toMatchObject({
      catalogId: "soundcloud_909",
      providerTrackId: "909",
      title: "Fallback Track",
    });
    expect(ytDlp.resolve).toHaveBeenCalledWith(resolved.permalinkUrl, {
      expectedTrackId: null,
    });
  });

  test("uses the permalink for yt-dlp playback fallback but never bypasses preview-only", async () => {
    const permalinkUrl = "https://soundcloud.com/artist/fallback-playback";
    const ytDlp = {
      isAvailable: true,
      status: { enabled: true, available: true, version: "test" },
      resolve: jest.fn(async () => ({
        providerTrackId: "910",
        permalinkUrl,
        title: "Fallback Playback",
        artist: "Artist",
        artworkUrl: null,
        durationMs: 120000,
        playbackCount: null,
        playback: {
          url: "https://cf-media.sndcdn.com/fallback-playback.mp3",
          protocol: "progressive",
          codec: "mp3",
        },
      })),
    };
    const provider = new SoundCloudProvider({
      clientId: "",
      clientSecret: "",
      publicWebEnabled: true,
      ytDlp,
      fetchImpl: async () => fakeResponse({}, { status: 503 }),
      // The preview-only invariant must be re-checked against the upstream on
      // every call in this test, so the playback cache is switched off here.
      playbackCacheTtlMs: 0,
    });
    provider.webClientId = "y".repeat(32);
    provider.webClientExpiresAt = Date.now() + 60_000;

    await expect(provider.playback("910", { permalinkUrl })).resolves.toMatchObject({
      url: expect.stringContaining("fallback-playback.mp3"),
    });
    expect(ytDlp.resolve).toHaveBeenCalledWith(permalinkUrl, {
      expectedTrackId: "910",
    });

    provider.fetchImpl = async () => fakeResponse({
      id: 910,
      kind: "track",
      streamable: true,
      policy: "SNIP",
      duration: 30000,
      full_duration: 120000,
      media: { transcodings: [] },
    });
    ytDlp.resolve.mockClear();
    await expect(provider.playback("910", { permalinkUrl })).rejects.toMatchObject({
      code: "soundcloud_preview_only",
    });
    expect(ytDlp.resolve).not.toHaveBeenCalled();
  });
});

describe("bounded yt-dlp adapter", () => {
  test("uses fixed metadata-only arguments and normalizes a SoundCloud stream", async () => {
    const calls = [];
    const processRunner = jest.fn(async (executable, args, options) => {
      calls.push({ executable, args, options });
      if (args[0] === "--version") return { stdout: "2026.08.04\n", stderr: "" };
      if (args[0] === "--list-impersonate-targets") {
        return { stdout: "Chrome-136      Macos-15     curl_cffi\n", stderr: "" };
      }
      return {
        stdout: JSON.stringify({
          id: "12345",
          extractor: "soundcloud",
          extractor_key: "Soundcloud",
          webpage_url: "https://soundcloud.com/artist/track",
          title: " Track ",
          uploader: "Artist",
          duration: 123.456,
          view_count: 42,
          thumbnail: "https://i1.sndcdn.com/artworks-test.jpg",
          url: "https://cf-media.sndcdn.com/stream.mp3?Policy=temporary",
          protocol: "https",
          acodec: "mp3",
          ext: "mp3",
        }),
        stderr: "",
      };
    });
    const adapter = new YtDlpAdapter({
      enabled: true,
      impersonate: "chrome",
      processRunner,
    });

    await expect(adapter.initialize()).resolves.toMatchObject({
      available: true,
      version: "2026.08.04",
    });
    await expect(adapter.resolve("https://soundcloud.com/artist/track", {
      expectedTrackId: "12345",
    })).resolves.toMatchObject({
      providerTrackId: "12345",
      title: "Track",
      artist: "Artist",
      durationMs: 123456,
      playback: {
        protocol: "progressive",
        codec: "mp3",
        url: expect.stringContaining("cf-media.sndcdn.com"),
      },
    });
    const args = calls[2].args;
    expect(args).toContain("--ignore-config");
    expect(args).toContain("--no-playlist");
    expect(args).toContain("--skip-download");
    expect(args).toContain("--dump-single-json");
    expect(args).toContain("--impersonate");
    expect(args).toContain("chrome");
    expect(args.at(-2)).toBe("--");
    expect(args.at(-1)).toBe("https://soundcloud.com/artist/track");
    expect(args).not.toContain("--exec");
    expect(args).not.toContain("--cookies");
  });

  test("rejects arbitrary input and non-SoundCloud media returned by the tool", async () => {
    const processRunner = jest.fn(async (_executable, args) => {
      if (args[0] === "--version") return { stdout: "2026.08.04", stderr: "" };
      return {
        stdout: JSON.stringify({
          id: "77",
          extractor: "soundcloud",
          webpage_url: "https://soundcloud.com/artist/track",
          title: "Track",
          url: "https://127.0.0.1/private.mp3",
        }),
        stderr: "",
      };
    });
    const adapter = new YtDlpAdapter({ enabled: true, processRunner });
    await adapter.initialize();

    await expect(adapter.resolve("https://example.com/video"))
      .rejects.toMatchObject({ code: "soundcloud_invalid_url", status: 400 });
    await expect(adapter.resolve("https://soundcloud.com/artist/track"))
      .rejects.toMatchObject({ code: "soundcloud_ytdlp_invalid_result", status: 502 });
    expect(processRunner).toHaveBeenCalledTimes(2);
  });

  test("rejects arbitrary impersonation targets at configuration time", () => {
    expect(() => new YtDlpAdapter({ enabled: true, impersonate: "chrome --exec calc" }))
      .toThrow(/YTDLP_IMPERSONATE/);
  });

  test("reports unavailable when the configured transport is missing", async () => {
    const adapter = new YtDlpAdapter({
      enabled: true,
      impersonate: "chrome",
      processRunner: async (_executable, args) => ({
        stdout: args[0] === "--version" ? "2026.08.04" : "Safari-18 Ios curl_cffi",
        stderr: "",
      }),
    });
    await expect(adapter.initialize()).resolves.toMatchObject({
      enabled: true,
      available: false,
      version: null,
    });
  });
});

describe("catalog downloader boundary", () => {
  test("accepts only HTTPS SoundCloud CDN media", () => {
    expect(isAllowedSoundCloudMediaUrl("https://cf-media.sndcdn.com/example.m3u8")).toBe(true);
    expect(isAllowedSoundCloudMediaUrl("http://cf-media.sndcdn.com/example.m3u8")).toBe(false);
    expect(isAllowedSoundCloudMediaUrl("https://127.0.0.1/private.mp3")).toBe(false);
    expect(isAllowedSoundCloudMediaUrl("file:///etc/passwd")).toBe(false);
  });

  test("passes fixed ffmpeg arguments and probes the resulting MP3", async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-downloader-test-"));
    const output = path.join(root, "track.mp3");
    const invocations = [];
    const runner = async (executable, args) => {
      invocations.push({ executable, args });
      if (executable === "ffmpeg") {
        fs.writeFileSync(output, Buffer.from("ID3-test-audio"));
        return { stdout: "", stderr: "" };
      }
      return {
        stdout: JSON.stringify({
          streams: [{ codec_name: "mp3", bit_rate: "320000", duration: "12.5" }],
        }),
        stderr: "",
      };
    };
    const downloader = new CatalogDownloader({
      ffmpegPath: "ffmpeg",
      ffprobePath: "ffprobe",
      processRunner: runner,
    });
    await expect(downloader.download({
      sourceUrl: "https://cf-media.sndcdn.com/track.m3u8",
      title: "Track",
      artist: "Artist",
      expectedOutputPath: output,
    })).resolves.toMatchObject({ codec: "mp3", bitrate: 320000, durationMs: 12500 });
    expect(invocations[0].args).toContain("320k");
    expect(invocations[0].args).toContain("libmp3lame");
    expect(invocations[0].args).not.toContain("-f lavfi");
    fs.rmSync(root, { recursive: true, force: true });
  });

  test("restricts the ffmpeg network input protocol whitelist and files the cover input separately", async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-whitelist-test-"));
    const output = path.join(root, "track.mp3");
    const invocations = [];
    const runner = async (executable, args) => {
      invocations.push({ executable, args });
      if (executable === "ffmpeg") {
        fs.writeFileSync(output, Buffer.from("ID3-test-audio"));
        return { stdout: "", stderr: "" };
      }
      return {
        stdout: JSON.stringify({
          streams: [{ codec_name: "mp3", bit_rate: "320000", duration: "12.5" }],
        }),
        stderr: "",
      };
    };
    const downloader = new CatalogDownloader({
      ffmpegPath: "ffmpeg",
      ffprobePath: "ffprobe",
      processRunner: runner,
      fetchImpl: async () => ({
        ok: true,
        status: 200,
        headers: { get: (name) => (String(name).toLowerCase() === "content-length" ? "3" : null) },
        arrayBuffer: async () => new Uint8Array([0xff, 0xd8, 0xff]).buffer,
      }),
    });
    const sourceUrl = "https://cf-media.sndcdn.com/track.m3u8";
    await expect(downloader.download({
      sourceUrl,
      artworkUrl: "https://i.sndcdn.com/covers-large.jpg",
      title: "Track",
      artist: "Artist",
      expectedOutputPath: output,
    })).resolves.toMatchObject({ codec: "mp3", bitrate: 320000, durationMs: 12500 });

    const args = invocations[0].args;
    const whitelists = [];
    for (let index = 0; index < args.length; index += 1) {
      if (args[index] === "-protocol_whitelist") {
        whitelists.push({ value: args[index + 1], input: args[index + 3] });
      }
    }
    // Combined "file,..." whitelist for the network input would let an HTTPS
    // redirect resolve onto local file:// content.
    expect(whitelists).toEqual([
      { value: "http,https,tcp,tls,crypto", input: sourceUrl },
      { value: "file", input: `${output}.cover.jpg` },
    ]);
    fs.rmSync(root, { recursive: true, force: true });
  });

  test("rejects a valid but truncated MP3 instead of publishing it", async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-truncated-test-"));
    const output = path.join(root, "track.mp3");
    const downloader = new CatalogDownloader({
      ffmpegPath: "ffmpeg",
      ffprobePath: "ffprobe",
      processRunner: async (executable) => {
        if (executable === "ffmpeg") {
          fs.writeFileSync(output, Buffer.from("ID3-truncated-audio"));
          return { stdout: "", stderr: "" };
        }
        return {
          stdout: JSON.stringify({
            streams: [{ codec_name: "mp3", bit_rate: "320000", duration: "30" }],
          }),
          stderr: "",
        };
      },
    });
    await expect(downloader.download({
      sourceUrl: "https://cf-media.sndcdn.com/track.mp3",
      title: "Track",
      artist: "Artist",
      expectedDurationMs: 180000,
      expectedOutputPath: output,
    })).rejects.toMatchObject({ code: "catalog_output_truncated" });
    fs.rmSync(root, { recursive: true, force: true });
  });
});

describe("persistent catalog storage", () => {
  test("surfaces the development public-web default at startup", async () => {
    const logs = [];
    const service = new CatalogService({
      db: { recoverCatalogIngestions: jest.fn(async () => {}) },
      provider: {
        isConfigured: true,
        mode: "public_web",
        publicWebEnabled: true,
        initialize: jest.fn(async () => {}),
      },
      storage: { storageBytes: () => 0, initialize: () => {}, cleanupStaging: () => 0 },
      downloader: { checkTools: jest.fn(async () => ({ available: true, missing: [] })) },
      log: (...parts) => logs.push(parts.join(" ")),
    });
    const originalEnv = process.env.SOUNDCLOUD_PUBLIC_WEB_ENABLED;
    delete process.env.SOUNDCLOUD_PUBLIC_WEB_ENABLED;
    try {
      await service.initialize({ startWorker: false });
    } finally {
      if (originalEnv === undefined) delete process.env.SOUNDCLOUD_PUBLIC_WEB_ENABLED;
      else process.env.SOUNDCLOUD_PUBLIC_WEB_ENABLED = originalEnv;
    }
    expect(logs.join("\n")).toContain("CATALOG public-web development default active");
  });

  test("imports a permalink into the existing ingestion queue", async () => {
    const discovered = {
      catalogId: "soundcloud_101",
      provider: "soundcloud",
      providerTrackId: "101",
      permalinkUrl: "https://soundcloud.com/a/imported",
      title: "Imported",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 1000,
      playbackCount: 4321,
    };
    const row = {
      catalog_id: discovered.catalogId,
      provider: discovered.provider,
      provider_track_id: discovered.providerTrackId,
      permalink_url: discovered.permalinkUrl,
      title: discovered.title,
      artist: discovered.artist,
      playback_count: discovered.playbackCount,
      storage_state: "queued",
    };
    const db = {
      upsertCatalogTrack: jest.fn(async () => row),
      addUserCatalogTrack: jest.fn(async () => {}),
      queueCatalogIngestion: jest.fn(async () => ({ status: "queued" })),
      getCatalogTrack: jest.fn(async () => row),
      getCatalogIngestionJob: jest.fn(async () => ({ status: "queued" })),
    };
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl: jest.fn(async () => discovered),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;
    service.toolStatus = { available: false, missing: ["test"] };

    await expect(service.importUrl(discovered.permalinkUrl, "user_1"))
      .resolves.toMatchObject({ id: "soundcloud_101", storageState: "queued" });
    expect(db.upsertCatalogTrack).toHaveBeenCalledWith(discovered);
    expect(db.addUserCatalogTrack).toHaveBeenCalledWith("user_1", "soundcloud_101");
    expect(db.queueCatalogIngestion).toHaveBeenCalledWith("soundcloud_101", "user_1");
  });

  test("keeps untouched search results transient until play is requested", async () => {
    const discovered = {
      catalogId: "soundcloud_202",
      provider: "soundcloud",
      providerTrackId: "202",
      permalinkUrl: "https://soundcloud.com/a/transient",
      title: "Transient",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 1000,
      playbackCount: 4321,
    };
    const row = {
      catalog_id: discovered.catalogId,
      provider: discovered.provider,
      provider_track_id: discovered.providerTrackId,
      permalink_url: discovered.permalinkUrl,
      title: discovered.title,
      artist: discovered.artist,
      playback_count: discovered.playbackCount,
      storage_state: "remote",
    };
    const db = {
      getCatalogTrack: jest.fn(async () => null),
      upsertCatalogTrack: jest.fn(async () => row),
      addUserCatalogTrack: jest.fn(async () => {}),
      queueCatalogIngestion: jest.fn(async () => ({})),
    };
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        search: jest.fn(async () => [discovered]),
        playback: jest.fn(async () => ({
          url: "https://cf-media.sndcdn.com/track.mp3",
          protocol: "progressive",
          codec: "mp3",
        })),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;
    service.toolStatus = { available: false, missing: ["test"] };

    await expect(service.search("transient")).resolves.toEqual([
      expect.objectContaining({
        id: "soundcloud_202",
        storageState: "remote",
        playbackCount: 4321,
      }),
    ]);
    expect(db.upsertCatalogTrack).not.toHaveBeenCalled();
    const req = { protocol: "http", get: () => "localhost" };
    await expect(service.play("soundcloud_202", "user_1", req)).resolves.toMatchObject({
      playback: { mode: "remote" },
    });
    expect(service.provider.playback).toHaveBeenCalledWith("202", {
      permalinkUrl: discovered.permalinkUrl,
    });
    expect(db.upsertCatalogTrack).toHaveBeenCalledWith(discovered);
  });

  test("streams a discovery when the offline copy cannot be queued", async () => {
    const discovered = {
      catalogId: "soundcloud_303",
      provider: "soundcloud",
      providerTrackId: "303",
      permalinkUrl: "https://soundcloud.com/a/full-disk",
      title: "Full Disk",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 1000,
      playbackCount: 7,
    };
    const row = {
      catalog_id: discovered.catalogId,
      provider: discovered.provider,
      provider_track_id: discovered.providerTrackId,
      permalink_url: discovered.permalinkUrl,
      title: discovered.title,
      artist: discovered.artist,
      storage_state: "remote",
    };
    const db = {
      getCatalogTrack: jest.fn(async () => null),
      upsertCatalogTrack: jest.fn(async () => row),
      claimCatalogTrack: jest.fn(async () => {
        const error = new Error("Хранилище музыкального каталога заполнено");
        error.code = "catalog_storage_full";
        error.status = 507;
        throw error;
      }),
      getCatalogIngestionJob: jest.fn(async () => null),
    };
    const logs = [];
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        search: jest.fn(async () => [discovered]),
        playback: jest.fn(async () => ({
          url: "https://cf-media.sndcdn.com/full-disk.mp3",
          protocol: "progressive",
          codec: "mp3",
        })),
      },
      storage: { storageBytes: () => 0, availableBytes: () => 0 },
      log: (...parts) => logs.push(parts.join(" ")),
    });
    service.providerConfigured = true;
    service.toolStatus = { available: false, missing: ["test"] };

    await service.search("full disk");
    const req = { protocol: "http", get: () => "localhost" };

    await expect(service.play("soundcloud_303", "user_1", req)).resolves
      .toMatchObject({
        track: { storageState: "remote" },
        playback: { mode: "remote", url: "https://cf-media.sndcdn.com/full-disk.mp3" },
      });
    expect(service.provider.playback).toHaveBeenCalledWith("303", {
      permalinkUrl: discovered.permalinkUrl,
    });
    expect(logs.join("\n")).toContain("CATALOG offline copy skipped");
  });

  test("still refuses playback when claiming fails for a non-capacity reason", async () => {
    const row = {
      catalog_id: "soundcloud_404",
      provider: "soundcloud",
      provider_track_id: "404",
      permalink_url: "https://soundcloud.com/a/broken",
      title: "Broken",
      artist: "Artist",
      storage_state: "remote",
    };
    const db = {
      getCatalogTrack: jest.fn(async () => row),
      claimCatalogTrack: jest.fn(async () => {
        throw new Error("database unavailable");
      }),
      getCatalogIngestionJob: jest.fn(async () => null),
    };
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        playback: jest.fn(),
      },
      storage: { storageBytes: () => 0, availableBytes: () => 10 ** 12 },
    });
    service.providerConfigured = true;

    await expect(service.play("soundcloud_404", "user_1", {}))
      .rejects.toThrow("database unavailable");
    expect(service.provider.playback).not.toHaveBeenCalled();
  });

  test("re-resolves a search result whose discovery entry expired", async () => {
    const discovered = {
      catalogId: "soundcloud_505",
      provider: "soundcloud",
      providerTrackId: "505",
      permalinkUrl: "https://soundcloud.com/a/expired",
      title: "Expired",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 1000,
      playbackCount: 1,
    };
    const row = {
      catalog_id: discovered.catalogId,
      provider: discovered.provider,
      provider_track_id: discovered.providerTrackId,
      permalink_url: discovered.permalinkUrl,
      title: discovered.title,
      artist: discovered.artist,
      storage_state: "remote",
    };
    const db = {
      getCatalogTrack: jest.fn(async () => null),
      upsertCatalogTrack: jest.fn(async () => row),
      claimCatalogTrack: jest.fn(async () => ({ added: true })),
      getCatalogIngestionJob: jest.fn(async () => null),
    };
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl: jest.fn(async () => discovered),
        playback: jest.fn(async () => ({
          url: "https://cf-media.sndcdn.com/expired.mp3",
          protocol: "progressive",
          codec: "mp3",
        })),
      },
      storage: { storageBytes: () => 0, availableBytes: () => 10 ** 12 },
    });
    service.providerConfigured = true;
    service.toolStatus = { available: false, missing: ["test"] };

    // No prior search in this process: the discovery cache is empty.
    await expect(
      service.play("soundcloud_505", "user_1", {}, {
        sourceUrl: discovered.permalinkUrl,
      }),
    ).resolves.toMatchObject({ playback: { mode: "remote" } });
    expect(service.provider.resolveUrl)
      .toHaveBeenCalledWith(discovered.permalinkUrl);
    expect(db.upsertCatalogTrack).toHaveBeenCalledWith(discovered);
  });

  test("refuses a permalink that resolves to a different catalog id", async () => {
    const service = new CatalogService({
      db: { getCatalogTrack: jest.fn(async () => null) },
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl: jest.fn(async () => ({
          catalogId: "soundcloud_999",
          providerTrackId: "999",
          permalinkUrl: "https://soundcloud.com/a/other",
        })),
        playback: jest.fn(),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;

    await expect(
      service.play("soundcloud_505", "user_1", {}, {
        sourceUrl: "https://soundcloud.com/a/other",
      }),
    ).resolves.toBeNull();
    expect(service.provider.playback).not.toHaveBeenCalled();
  });

  test("ignores a sourceUrl outside the SoundCloud allowlist", async () => {
    const service = new CatalogService({
      db: { getCatalogTrack: jest.fn(async () => null) },
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl: jest.fn(),
        playback: jest.fn(),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;

    await expect(
      service.play("soundcloud_505", "user_1", {}, {
        sourceUrl: "https://evil.example.com/a/track",
      }),
    ).resolves.toBeNull();
    expect(service.provider.resolveUrl).not.toHaveBeenCalled();
  });

  test("caches a failed recovery for the TTL", async () => {
    const service = new CatalogService({
      db: { getCatalogTrack: jest.fn(async () => null) },
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl: jest.fn(async () => ({
          catalogId: "soundcloud_999",
          providerTrackId: "999",
          permalinkUrl: "https://soundcloud.com/a/other",
        })),
        playback: jest.fn(),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;

    await expect(
      service.play("soundcloud_505", "user_1", {}, {
        sourceUrl: "https://soundcloud.com/a/other",
      }),
    ).resolves.toBeNull();
    await expect(
      service.play("soundcloud_505", "user_2", {}, {
        sourceUrl: "https://soundcloud.com/a/other",
      }),
    ).resolves.toBeNull();
    expect(service.provider.resolveUrl).toHaveBeenCalledTimes(1);
  });

  test("rejects recovery attempts beyond the per-user budget", async () => {
    const resolveUrl = jest.fn(async (_permalink) => null);
    const db = { getCatalogTrack: jest.fn(async () => null) };
    const service = new CatalogService({
      db,
      provider: {
        isConfigured: true,
        mode: "public_web",
        resolveUrl,
        playback: jest.fn(),
      },
      storage: { storageBytes: () => 0 },
    });
    service.providerConfigured = true;

    for (let attempt = 0; attempt < 6; attempt += 1) {
      await expect(
        service.play(`soundcloud_missing_${attempt}`, "user_budget", {}, {
          sourceUrl: `https://soundcloud.com/a/missing-${attempt}`,
        }),
      )[attempt < 5 ? "resolves" : "rejects"].toStrictEqual(
        attempt < 5 ? null : expect.objectContaining({
          code: "CATALOG_RECOVERY_LIMIT",
        }),
      );
    }
    expect(resolveUrl).toHaveBeenCalledTimes(5);
  });

  test("expires the negative recovery cache after the TTL", async () => {
    jest.useFakeTimers();
    try {
      jest.setSystemTime(1_700_000_000_000);
      const resolveUrl = jest.fn(async () => null);
      const service = new CatalogService({
        db: { getCatalogTrack: jest.fn(async () => null) },
        provider: {
          isConfigured: true,
          mode: "public_web",
          resolveUrl,
          playback: jest.fn(),
        },
        storage: { storageBytes: () => 0 },
      });
      service.providerConfigured = true;

      await expect(
        service.play("soundcloud_505", "user_ttl", {}, {
          sourceUrl: "https://soundcloud.com/a/expired",
        }),
      ).resolves.toBeNull();
      jest.setSystemTime(1_700_000_000_000 + 61_000);
      await expect(
        service.play("soundcloud_505", "user_ttl", {}, {
          sourceUrl: "https://soundcloud.com/a/expired",
        }),
      ).resolves.toBeNull();
      expect(resolveUrl).toHaveBeenCalledTimes(2);
    } finally {
      jest.useRealTimers();
    }
  });

  test("contains worker failures and schedules a bounded retry", async () => {
    jest.useFakeTimers();
    const logs = [];
    const service = new CatalogService({
      db: {
        listQueuedCatalogIngestions: jest.fn(async () => {
          throw new Error("database unavailable");
        }),
      },
      provider: { isConfigured: true, mode: "public_web" },
      storage: { storageBytes: () => 0 },
      log: (...parts) => logs.push(parts.join(" ")),
    });
    service.providerConfigured = true;
    service.toolStatus = { available: true, missing: [] };
    service.wakeWorker();
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
    expect(logs.join("\n")).toContain("CATALOG worker error");
    expect(service.workerRetryTimer).not.toBeNull();
    await service.shutdown();
    jest.useRealTimers();
  });

  test("reserves the maximum output before starting a catalog download", async () => {
    const downloader = {
      maxFileBytes: 10,
      download: jest.fn(),
    };
    const db = {
      markCatalogIngestionRunning: jest.fn(async () => true),
      markCatalogIngestionFailed: jest.fn(async () => {}),
      requeueCatalogIngestion: jest.fn(async () => {}),
    };
    const storage = {
      storageBytes: () => 90,
      availableBytes: () => 10_000,
      stagingMp3Path: () => "catalog-reservation-test.mp3",
      removeStaging: jest.fn(async () => {}),
      removeStoredFile: jest.fn(async () => {}),
    };
    const provider = {
      isConfigured: true,
      mode: "public_web",
      playback: jest.fn(),
    };
    const service = new CatalogService({ db, downloader, storage, provider });
    service.maxStorageBytes = 100;
    service.maxDownloadReservationBytes = 20;
    service.minFreeBytes = 0;

    await service._processJob({
      job_id: "reservation-job",
      catalog_id: "soundcloud_reservation",
      provider_track_id: "reservation",
      title: "Reservation",
      artist: "Artist",
      duration_ms: 1000,
    });

    expect(provider.playback).not.toHaveBeenCalled();
    expect(downloader.download).not.toHaveBeenCalled();
    expect(db.markCatalogIngestionFailed).toHaveBeenCalledWith(
      "soundcloud_reservation",
      expect.objectContaining({
        code: "catalog_storage_full",
        message: "Хранилище музыкального каталога заполнено",
      }),
    );
    expect(service.activeStorageReservationBytes).toBe(0);
  });

  test("removes an unreferenced stored asset from the user library", async () => {
    const filename = `${"c".repeat(64)}.mp3`;
    const db = {
      removeUserCatalogTrack: jest.fn(async () => ({
        removed: true,
        catalogDeleted: true,
        filename,
      })),
    };
    const storage = {
      storageBytes: () => 0,
      removeStoredFile: jest.fn(async () => {}),
    };
    const service = new CatalogService({
      db,
      storage,
      provider: { isConfigured: true, mode: "public_web" },
      downloader: { maxFileBytes: 1024 },
    });

    await expect(service.remove("soundcloud_remove", "user_remove"))
      .resolves.toBe(true);
    expect(db.removeUserCatalogTrack).toHaveBeenCalledWith(
      "user_remove",
      "soundcloud_remove",
    );
    expect(storage.removeStoredFile).toHaveBeenCalledWith(filename);
  });

  test("removes orphaned catalog files returned by transactional account erasure", async () => {
    const filenames = [`${"d".repeat(64)}.mp3`, `${"e".repeat(64)}.mp3`];
    const db = {
      deleteUserAccount: jest.fn(async () => ({ deleted: true, filenames })),
    };
    const storage = {
      storageBytes: () => 0,
      removeStoredFile: jest.fn(async () => {}),
    };
    const service = new CatalogService({
      db,
      storage,
      provider: { isConfigured: true, mode: "public_web" },
      downloader: { maxFileBytes: 1024 },
    });

    await expect(service.deleteUserData("user_delete")).resolves.toBe(true);
    expect(db.deleteUserAccount).toHaveBeenCalledWith("user_delete");
    expect(storage.removeStoredFile.mock.calls).toEqual(
      filenames.map((filename) => [filename]),
    );
  });

  test("removes a just-published asset when its catalog row was concurrently deleted", async () => {
    const filename = `${"f".repeat(64)}.mp3`;
    const db = {
      markCatalogIngestionRunning: jest.fn(async () => true),
      getCatalogTrack: jest.fn(async () => ({ artwork_url: null, duration_ms: 1000 })),
      markCatalogIngestionStored: jest.fn(async () => false),
      markCatalogIngestionFailed: jest.fn(async () => {}),
    };
    const storage = {
      storageBytes: () => 0,
      availableBytes: () => Number.MAX_SAFE_INTEGER,
      stagingMp3Path: () => "deleted-during-publish.mp3",
      publish: jest.fn(async () => ({ filename, sizeBytes: 512, created: true })),
      removeStaging: jest.fn(async () => {}),
      removeStoredFile: jest.fn(async () => {}),
    };
    const service = new CatalogService({
      db,
      storage,
      provider: {
        isConfigured: true,
        mode: "public_web",
        playback: jest.fn(async () => ({ url: "https://media.example/track.mp3" })),
      },
      downloader: {
        maxFileBytes: 1024,
        download: jest.fn(async () => ({
          sizeBytes: 512,
          codec: "mp3",
          bitrate: 320000,
        })),
      },
    });
    service.minFreeBytes = 0;

    await service._processJob({
      job_id: "deleted-job",
      catalog_id: "soundcloud_deleted_during_publish",
      provider_track_id: "deleted-during-publish",
      title: "Deleted",
      artist: "Artist",
      duration_ms: 1000,
    });

    expect(storage.removeStoredFile).toHaveBeenCalledWith(filename);
    expect(db.markCatalogIngestionFailed).not.toHaveBeenCalled();
  });

  test("rejects roots overlapping room uploads", () => {
    expect(() => assertSeparateRoots("C:/resonanse/uploads/catalog", "C:/resonanse/uploads"))
      .toThrow(/must be separate/);
  });

  test("rejects a staging directory that could erase stored media", () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-staging-root-test-"));
    expect(() => new CatalogStorage({ rootDir: root, stagingDir: root }))
      .toThrow(/staging directory/);
    fs.rmSync(root, { recursive: true, force: true });
  });

  test("signs media URLs and rejects tampered filenames", async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-service-test-"));
    const uploads = fs.mkdtempSync(path.join(os.tmpdir(), "room-uploads-test-"));
    const storage = new CatalogStorage({ rootDir: root, uploadsDir: uploads });
    storage.initialize();
    const filename = `${"a".repeat(64)}.mp3`;
    fs.writeFileSync(storage.resolveStoredFile(filename), Buffer.from("ID3-test"));
    const row = {
      catalog_id: "soundcloud_42",
      provider: "soundcloud",
      provider_track_id: "42",
      permalink_url: "https://soundcloud.com/a/b",
      title: "Track",
      artist: "Artist",
      storage_state: "stored",
      stored_filename: filename,
    };
    const service = new CatalogService({
      db: {
        getCatalogTrack: async (id) => id === row.catalog_id ? row : null,
      },
      uploadsDir: uploads,
      storage,
      mediaSecret: "fixed-test-secret",
    });
    const req = {
      headers: { host: "attacker.example" },
      socket: {
        encrypted: false,
        localAddress: "::ffff:127.0.0.1",
        localPort: 4444,
      },
      get: () => "attacker.example",
    };
    const url = new URL(service.createMediaUrl(req, row));
    expect(url.origin).toBe("http://127.0.0.1:4444");
    expect(await service.isManagedMediaUrl(url.toString())).toBe(true);
    url.pathname = url.pathname.replace(filename, `${"b".repeat(64)}.mp3`);
    expect(await service.isManagedMediaUrl(url.toString())).toBe(false);
    fs.rmSync(root, { recursive: true, force: true });
    fs.rmSync(uploads, { recursive: true, force: true });
  });

  test("reports whether publish created a new physical asset", async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-dedupe-test-"));
    const staging = path.join(root, ".staging");
    const storage = new CatalogStorage({ rootDir: root, stagingDir: staging });
    storage.initialize();
    const firstPath = storage.stagingMp3Path("first");
    const secondPath = storage.stagingMp3Path("second");
    fs.writeFileSync(firstPath, Buffer.from("same-mp3-content"));
    fs.writeFileSync(secondPath, Buffer.from("same-mp3-content"));

    const first = await storage.publish(firstPath);
    const second = await storage.publish(secondPath);

    expect(first.filename).toBe(second.filename);
    expect(first.created).toBe(true);
    expect(second.created).toBe(false);
    expect(fs.existsSync(secondPath)).toBe(false);
    fs.rmSync(root, { recursive: true, force: true });
  });

  test("removes only unreferenced content-addressed catalog files", () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "catalog-gc-test-"));
    const storage = new CatalogStorage({ rootDir: root });
    storage.initialize();
    const referenced = `${"a".repeat(64)}.mp3`;
    const orphaned = `${"b".repeat(64)}.mp3`;
    fs.writeFileSync(storage.resolveStoredFile(referenced), Buffer.from("kept"));
    fs.writeFileSync(storage.resolveStoredFile(orphaned), Buffer.from("removed"));

    expect(storage.cleanupUnreferencedStoredFiles([referenced])).toBe(1);
    expect(fs.existsSync(storage.resolveStoredFile(referenced))).toBe(true);
    expect(fs.existsSync(storage.resolveStoredFile(orphaned))).toBe(false);
    expect(storage.availableBytes()).toBeGreaterThan(0);
    fs.rmSync(root, { recursive: true, force: true });
  });
});

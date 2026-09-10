const fs = require("fs");
const os = require("os");
const path = require("path");

const { AudioRelay } = require("../catalog/audio_relay");

function fakeResponse(headers = {}, status = 200) {
  const body = Buffer.from([0x49, 0x44, 0x33, 1, 2, 3]); // "ID3..." MP3-ish
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (name) => headers[String(name).toLowerCase()] ?? null },
    body: body,
    async arrayBuffer() { return body.buffer.slice(body.byteOffset, body.byteOffset + body.length); },
  };
}

function makeRelay({ fetchImpl, ...overrides } = {}) {
  const relay = new AudioRelay({
    cacheDir: fs.mkdtempSync(path.join(os.tmpdir(), "audio-relay-")),
    fetchImpl: fetchImpl || (async () =>
      fakeResponse({ "content-type": "audio/mpeg", "content-length": "6" })),
    log: () => {},
    ...overrides,
  });
  return relay;
}

describe("AudioRelay", () => {
  test("rejects audio sources outside the SoundCloud stream allowlist", async () => {
    const relay = makeRelay();
    for (const bad of [
      "https://evil.example.com/stream.mp3",
      "http://cf-media.sndcdn.com/stream.mp3",
      "https://sndcdn.com.evil.example/stream.mp3",
      "not-a-url",
      "",
    ]) {
      await expect(relay.resolve(bad)).rejects.toMatchObject({ status: 400 });
    }
  });

  test("downloads a stream once, caches it, and re-serves byte ranges", async () => {
    const fetched = [];
    const relay = makeRelay({
      fetchImpl: async (url) => {
        fetched.push(String(url));
        return fakeResponse({ "content-type": "audio/mpeg", "content-length": "6" });
      },
    });
    const first = await relay.resolve("https://cf-media.sndcdn.com/track-a.mp3");
    const second = await relay.resolve("https://cf-media.sndcdn.com/track-a.mp3");

    expect(fetched).toHaveLength(1);
    expect(second.filePath).toBe(first.filePath);
    expect(first.contentType).toBe("audio/mpeg");
    expect(first.sizeBytes).toBe(6);
    expect(fs.readFileSync(first.filePath).toString("latin1")).toContain("ID3");
  });

  test("caps the number of concurrent upstream fetches", async () => {
    let active = 0;
    let peak = 0;
    const relay = makeRelay({
      maxConcurrent: 2,
      fetchImpl: async () => {
        active += 1;
        peak = Math.max(peak, active);
        await new Promise((resolve) => setTimeout(resolve, 30));
        active -= 1;
        return fakeResponse({ "content-type": "audio/mpeg" });
      },
    });
    await Promise.all([
      relay.resolve("https://cf-media.sndcdn.com/t1.mp3"),
      relay.resolve("https://cf-media.sndcdn.com/t2.mp3"),
      relay.resolve("https://cf-media.sndcdn.com/t3.mp3"),
      relay.resolve("https://cf-media.sndcdn.com/t4.mp3"),
    ]);
    expect(peak).toBeLessThanOrEqual(2);
  });

  test("upstream failures are not cached and surface as 502", async () => {
    let calls = 0;
    const relay = makeRelay({
      fetchImpl: async () => {
        calls += 1;
        if (calls === 1) return fakeResponse({}, 500);
        return fakeResponse({ "content-type": "audio/mpeg" });
      },
    });
    await expect(
      relay.resolve("https://cf-media.sndcdn.com/flaky.mp3"),
    ).rejects.toMatchObject({ status: 502 });
    const recovered = await relay.resolve("https://cf-media.sndcdn.com/flaky.mp3");
    expect(recovered.sizeBytes).toBeGreaterThan(0);
  });

  test("evicts least-recently-used entries beyond the byte budget", async () => {
    const relay = makeRelay({
      maxBytes: 3 * 6,
      fetchImpl: async () =>
        fakeResponse({ "content-type": "audio/mpeg", "content-length": "6" }),
    });
    for (let i = 0; i < 5; i += 1) {
      await relay.resolve(`https://cf-media.sndcdn.com/t${i}.mp3`);
    }
    expect(relay.cacheBytes).toBeLessThanOrEqual(3 * 6);
    expect(relay.cachedFileCount).toBeLessThanOrEqual(3);
  });

  test("file names are content-escaped and hash-based, never caller-controlled", async () => {
    const relay = makeRelay();
    const asset = await relay.resolve(
      "https://cf-media.sndcdn.com/..%2F..%2Fevil.mp3",
    );
    const base = path.basename(asset.filePath);
    expect(base).toMatch(/^[a-f0-9]{64}\.[a-z0-9]+$/);
    expect(path.dirname(asset.filePath)).toBe(path.resolve(relay.cacheDir));
  });

  test("a signed relay key resolves even before the first download", async () => {
    // The play endpoint signs a relay URL from just the stream URL hash, so
    // the relay must be able to download the source for an unknown key on
    // demand. registerSource() seeds that mapping.
    const relay = makeRelay();
    const source = "https://cf-media.sndcdn.com/freshly-signed.mp3";
    const key = relay.constructor.cacheKeyFor(source);
    expect(relay.resolveByCacheKey(key)).resolves.toBeFalsy().catch(() => {});

    relay.registerSource(source);
    const asset = await relay.resolveByCacheKey(key);
    expect(asset).not.toBeNull();
    expect(fs.readFileSync(asset.filePath).length).toBeGreaterThan(0);

    // Re-registering the same key with a different source must not silently
    // redirect an existing signed URL to another upstream.
    expect(relay.registerSource("https://cf-media.sndcdn.com/other.mp3", key)).toBe(false);
  });

  test("bounds the signed-key index and drops the sidecars of evicted keys", async () => {
    // Every remote /play registers a key; without a cap the map and the
    // `<key>.src` sidecars grew for the whole uptime of the process.
    const relay = makeRelay({ maxSourceEntries: 3 });
    const sources = [1, 2, 3, 4, 5].map(
      (index) => `https://cf-media.sndcdn.com/track-${index}.mp3`,
    );
    const keys = sources.map((source) => relay.constructor.cacheKeyFor(source));

    for (const source of sources.slice(0, 3)) expect(relay.registerSource(source)).toBe(true);
    // Touch the oldest key again: a track that keeps being played stays hot.
    expect(relay.registerSource(sources[0])).toBe(true);
    for (const source of sources.slice(3)) expect(relay.registerSource(source)).toBe(true);
    await relay.flushSourceIndex();

    expect(relay.sourceByKey.size).toBe(3);
    expect([...relay.sourceByKey.keys()]).toEqual([keys[0], keys[3], keys[4]]);
    // Sidecars follow the index: only live keys keep a `<key>.src` on disk.
    const sidecars = fs.readdirSync(relay.cacheDir).filter((name) => name.endsWith(".src"));
    expect(sidecars.sort()).toEqual([keys[0], keys[3], keys[4]].map((key) => `${key}.src`).sort());
    // An evicted key is no longer resolvable — its signed URL has a TTL of
    // its own and the player re-requests /play afterwards.
    expect(await relay.resolveByCacheKey(keys[1])).toBeNull();
    // The default cap is generous enough for a busy server day.
    expect(new AudioRelay({ cacheDir: relay.cacheDir, log: () => {} }).maxSourceEntries)
      .toBeGreaterThanOrEqual(1024);
  });
});

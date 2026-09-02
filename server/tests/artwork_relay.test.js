const fs = require("fs");
const os = require("os");
const path = require("path");

const { ArtworkRelay } = require("../catalog/artwork_relay");

function fakeResponse(payload, { status = 200, headers = {} } = {}) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (name) => headers[String(name).toLowerCase()] ?? null },
    arrayBuffer: async () => payload,
  };
}

function makeRelay({ fetchImpl, ...overrides } = {}) {
  const relay = new ArtworkRelay({
    cacheDir: fs.mkdtempSync(path.join(os.tmpdir(), "artwork-relay-")),
    fetchImpl: fetchImpl || (async () => fakeResponse(new Uint8Array([1, 2, 3]).buffer)),
    log: () => {},
    ...overrides,
  });
  relay.initialize();
  return relay;
}

describe("ArtworkRelay", () => {
  test("rejects non-sndcdn artwork sources", async () => {
    const relay = makeRelay();
    for (const bad of [
      "http://i1.sndcdn.com/artworks-000-large.jpg", // not https
      "https://evil.example.com/cover.jpg",
      "https://sndcdn.com.evil.example/cover.jpg", // suffix spoof
      "https://user:pass@i1.sndcdn.com/cover.jpg",
      "not a url",
      "",
      null,
    ]) {
      await expect(relay.resolve(bad)).rejects.toMatchObject({ status: 400 });
    }
  });

  test("downloads, caches and serves an artwork by content hash", async () => {
    const bytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
    const fetchedUrls = [];
    const relay = makeRelay({
      fetchImpl: async (url) => {
        fetchedUrls.push(String(url));
        return fakeResponse(bytes.buffer, {
          headers: { "content-type": "image/jpeg", "content-length": String(bytes.length) },
        });
      },
    });

    const first = await relay.resolve("https://i1.sndcdn.com/artworks-abc-t500x500.jpg");
    const second = await relay.resolve("https://i1.sndcdn.com/artworks-abc-t500x500.jpg");

    expect(fetchedUrls).toHaveLength(1); // second hit came from the cache
    expect(fs.readFileSync(first.filePath).equals(Buffer.from(bytes))).toBe(true);
    expect(second.filePath).toBe(first.filePath);
    expect(first.contentType).toBe("image/jpeg");
  });

  test("rejects oversized and non-image upstream answers", async () => {
    const big = new Uint8Array(9 * 1024 * 1024);
    const relay = makeRelay({
      fetchImpl: async () => fakeResponse(big.buffer, {
        headers: { "content-type": "image/jpeg" },
      }),
    });
    await expect(
      relay.resolve("https://i1.sndcdn.com/artworks-big-t500x500.jpg"),
    ).rejects.toMatchObject({ code: "catalog_artwork_invalid" });

    const wrongType = makeRelay({
      fetchImpl: async () => fakeResponse(new Uint8Array([1]).buffer, {
        headers: { "content-type": "text/html" },
      }),
    });
    await expect(
      wrongType.resolve("https://i1.sndcdn.com/artworks-htm-t500x500.jpg"),
    ).rejects.toMatchObject({ code: "catalog_artwork_invalid" });
  });

  test("treats upstream failures as transient 502s, not cached results", async () => {
    let calls = 0;
    const relay = makeRelay({
      fetchImpl: async () => {
        calls += 1;
        if (calls === 1) return fakeResponse(new Uint8Array([0]).buffer, { status: 500 });
        return fakeResponse(new Uint8Array([9, 9]).buffer, {
          headers: { "content-type": "image/jpeg" },
        });
      },
    });
    await expect(
      relay.resolve("https://i1.sndcdn.com/artworks-flaky-t500x500.jpg"),
    ).rejects.toMatchObject({ status: 502 });
    const recovered = await relay.resolve(
      "https://i1.sndcdn.com/artworks-flaky-t500x500.jpg",
    );
    expect(fs.readFileSync(recovered.filePath).equals(Buffer.from([9, 9]))).toBe(true);
  });

  test("evicts the oldest entries when the cache budget is exceeded", async () => {
    let counter = 0;
    const bytes = (n) => new Uint8Array(2048).fill(n);
    const relay = makeRelay({
      maxBytes: 4 * 2048,
      fetchImpl: async () => {
        counter += 1;
        return fakeResponse(bytes(counter).buffer, {
          headers: { "content-type": "image/jpeg" },
        });
      },
    });
    for (let i = 0; i < 6; i += 1) {
      await relay.resolve(`https://i1.sndcdn.com/artworks-${i}-t500x500.jpg`);
    }
    // Budget 4 * 2048: only the newest entries survive.
    expect(relay.cacheBytes).toBeLessThanOrEqual(4 * 2048);
    expect(relay.cachedFileCount).toBeLessThanOrEqual(4);
  });

  test("normalises a track artwork URL to the t500x500 variant", () => {
    expect(
      ArtworkRelay.normaliseSourceUrl("https://i1.sndcdn.com/artworks-abc-t50x50.jpg"),
    ).toBe("https://i1.sndcdn.com/artworks-abc-t500x500.jpg");
    expect(
      ArtworkRelay.normaliseSourceUrl("https://i1.sndcdn.com/artworks-abc.jpg"),
    ).toBe("https://i1.sndcdn.com/artworks-abc.jpg");
    expect(ArtworkRelay.normaliseSourceUrl("https://evil.example.com/a.jpg")).toBe(null);
  });
});

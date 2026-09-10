const {
  log,
  redactLogDetails,
  withLogContext,
} = require("../structured_logger");

describe("structured logger", () => {
  test("redacts stable identifiers, bearer secrets and local paths", () => {
    const redacted = redactLogDetails(
      "user=user_123 room=room_456 file=private.mp3 " +
        "Bearer secret.token.value C:\\Users\\Max\\private.db " +
        "url=https://example.test/media?token=secret",
    );

    expect(redacted).toContain("user=[redacted]");
    expect(redacted).toContain("room=[redacted]");
    expect(redacted).toContain("file=[redacted]");
    expect(redacted).toContain("Bearer [redacted]");
    expect(redacted).toContain("token=[redacted]");
    expect(redacted).toContain("[path]");
    expect(redacted).not.toContain("user_123");
    expect(redacted).not.toContain("secret.token.value");
  });

  test("redacts media capabilities carried in the request path", () => {
    // Access logs record req.path, so a capability living in a path segment is
    // just as replayable as one in the query string.
    const roomMedia = redactLogDetails(
      "method=GET path=/media/rTok3nAbc123/track.wav status=200",
    );
    expect(roomMedia).toContain("path=/media/[redacted]/track.wav");
    expect(roomMedia).not.toContain("rTok3nAbc123");

    const catalogMedia = redactLogDetails(
      "method=GET path=/catalog/media/1787900000/9f8e7d6c5b4a/soundcloud_909/t.mp3 status=206",
    );
    expect(catalogMedia).toContain("/catalog/media/[redacted]/[redacted]/");
    expect(catalogMedia).not.toContain("9f8e7d6c5b4a");
    expect(catalogMedia).not.toContain("1787900000");

    // Signed relay URLs (/catalog/audio/<expires>/<signature>/<cacheKey>) are
    // the same kind of replayable capability as /catalog/media ones.
    const catalogAudio = redactLogDetails(
      "method=GET path=/catalog/audio/1787900000/a1b2c3d4e5f6a7b8/sc%3A12345 status=206",
    );
    expect(catalogAudio).toContain("path=/catalog/audio/[redacted]/[redacted]/sc%3A12345");
    expect(catalogAudio).not.toContain("a1b2c3d4e5f6a7b8");
    expect(catalogAudio).not.toContain("1787900000");
    expect(catalogAudio).toContain("status=206");
  });

  test("emits one JSON record with level and correlation id", () => {
    const output = jest.spyOn(console, "log").mockImplementation(() => {});
    try {
      withLogContext({ requestId: "request-test" }, () => {
        log("ERROR auth login", "user=user_123 reason=invalid");
      });

      expect(output).toHaveBeenCalledTimes(1);
      const record = JSON.parse(output.mock.calls[0][0]);
      expect(record).toMatchObject({
        level: "error",
        event: "ERROR auth login",
        requestId: "request-test",
        details: "user=[redacted] reason=invalid",
      });
      expect(record.timestamp).toEqual(expect.any(String));
    } finally {
      output.mockRestore();
    }
  });
});

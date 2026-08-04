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

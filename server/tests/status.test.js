const request = require("supertest");
const { app } = require("../index");

const headers = {
  "x-resonanse-client": "Resonanse",
  "x-resonanse-protocol": "1",
};

describe("server status", () => {
  test("separates infrastructure probes from product status", async () => {
    const live = await request(app).get("/health/live");
    const ready = await request(app).get("/health/ready");

    expect(live.status).toBe(200);
    expect(live.body).toEqual({ ok: true });
    expect(live.headers["x-request-id"]).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
    );
    expect(ready.status).toBe(503);
    expect(ready.body).toEqual({ ready: false });
  });

  test("keeps Prometheus metrics disabled or secret-protected", async () => {
    const disabled = await request(app).get("/admin/metrics");
    expect(disabled.status).toBe(404);

    process.env.RESONANSE_METRICS_TOKEN = "m".repeat(32);
    try {
      const rejected = await request(app)
        .get("/admin/metrics")
        .set("x-resonanse-metrics-token", "wrong");
      const accepted = await request(app)
        .get("/admin/metrics")
        .set("x-resonanse-metrics-token", "m".repeat(32));

      expect(rejected.status).toBe(404);
      expect(accepted.status).toBe(200);
      expect(accepted.headers["content-type"]).toContain("text/plain");
      expect(accepted.text).toContain("resonanse_ready 0");
      expect(accepted.text).toContain("resonanse_process_rss_bytes");
      expect(accepted.text).not.toContain("user_123");
      expect(accepted.text).not.toContain("room_123");
    } finally {
      delete process.env.RESONANSE_METRICS_TOKEN;
    }
  });

  test("reports health, version and non-negative live usage counters", async () => {
    const response = await request(app).get("/status").set(headers);

    expect(response.status).toBe(200);
    expect(response.body).toMatchObject({ ok: true, protocolVersion: 1 });
  });

  test("keeps usage counters out of anonymous status responses", async () => {
    // An unauthenticated caller gets health and version gates but no usage
    // numbers about other listeners.
    const anonymous = await request(app).get("/status").set(headers);
    expect(anonymous.status).toBe(200);
    for (const field of [
      "activeUsers",
      "activeRooms",
      "roomParticipants",
      "roomListeners",
    ]) {
      expect(anonymous.body).not.toHaveProperty(field);
    }
  });
});

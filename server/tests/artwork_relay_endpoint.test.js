const request = require("supertest");
const { app } = require("../index");
const db = require("../database");

const headers = {
  "x-resonanse-client": "Resonanse",
  "x-resonanse-protocol": "1",
};

function uniqueUsername(prefix = "user") {
  return `${prefix}_${Date.now().toString(36)}_${Math.random()
    .toString(36)
    .slice(2, 7)}`;
}

async function signUp() {
  const response = await request(app).post("/auth/signup").set(headers).send({
    username: uniqueUsername(),
    nickname: "Слушатель",
    password: "correct horse battery staple",
    policyAccepted: true,
    acceptedPolicyVersion: "2026-08-03",
  });
  expect(response.status).toBe(201);
  return response.body.token;
}

describe("catalog artwork relay endpoint", () => {
  let token;

  beforeAll(async () => {
    await db.initDatabase();
    token = await signUp();
  });
  afterAll(() => db.closeDatabase());

  test("rejects unauthenticated access", async () => {
    const response = await request(app)
      .get("/catalog/artwork?url=https%3A%2F%2Fi1.sndcdn.com%2Fa-t500x500.jpg")
      .set(headers);
    expect(response.status).toBe(401);
  });

  test("rejects artwork sources outside the SoundCloud CDN allowlist", async () => {
    const response = await request(app)
      .get("/catalog/artwork?url=https%3A%2F%2Fevil.example.com%2Fa.jpg")
      .set(headers)
      .set("Authorization", `Bearer ${token}`);
    expect(response.status).toBe(400);
    expect(response.body.code).toBe("catalog_artwork_rejected");
  });

  test("relays an upstream artwork and keeps failures inside the catalog error boundary", async () => {
    const response = await request(app)
      .get("/catalog/artwork?url=https%3A%2F%2Fi1.sndcdn.com%2Fresonanse-hermetic-t500x500.jpg")
      .set(headers)
      .set("Authorization", `Bearer ${token}`);
    // CI has no controlled upstream: both outcomes are valid, but neither may
    // leak a stack trace, an upstream URL or a raw third-party body.
    if (response.status === 200) {
      expect(response.headers["cache-control"]).toContain("private");
      expect(Number(response.headers["content-length"])).toBeGreaterThan(0);
    } else {
      expect(response.status).toBe(502);
      expect(response.body.code).toBe("catalog_artwork_unavailable");
    }
  });
});

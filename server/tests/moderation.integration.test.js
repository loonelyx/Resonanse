const request = require("supertest");

process.env.RESONANSE_MODERATION_TOKEN = "moderation-test-secret";

const { app } = require("../index");
const db = require("../database");

const protocolHeaders = {
  "x-resonanse-client": "Resonanse",
  "x-resonanse-protocol": "1",
};

function uniqueUsername(prefix) {
  return `${prefix}_${Date.now().toString(36)}_${Math.random()
    .toString(36)
    .slice(2, 8)}`;
}

async function signUp(prefix) {
  const username = uniqueUsername(prefix);
  const response = await request(app)
    .post("/auth/signup")
    .set(protocolHeaders)
    .send({
      username,
      nickname: prefix,
      password: "correct horse battery staple",
      ownershipKey: prefix.slice(0, 1).repeat(43),
      policyAccepted: true,
      acceptedPolicyVersion: "2026-08-03",
    });
  expect(response.status).toBe(201);
  return {
    userId: response.body.userId,
    token: response.body.token,
    authorization: `Bearer ${response.body.token}`,
  };
}

describe("privacy export, blocking and abuse moderation", () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test("supports user safety controls and operator review lifecycle", async () => {
    const reporter = await signUp("reporter");
    const target = await signUp("target");

    const room = await request(app)
      .post("/rooms")
      .set(protocolHeaders)
      .set("Authorization", reporter.authorization)
      .send({ name: "Moderation room", isPrivate: false });
    expect(room.status).toBe(201);
    const messageId = await db.saveChatMessage(
      room.body.roomId,
      target.userId,
      "target",
      "Target",
      "reported evidence",
      new Date().toISOString(),
    );

    const blocked = await request(app)
      .put(`/moderation/blocks/${encodeURIComponent(target.userId)}`)
      .set(protocolHeaders)
      .set("Authorization", reporter.authorization)
      .send({});
    expect(blocked.status).toBe(204);
    expect(await db.getChatHistory(room.body.roomId, 100, reporter.userId))
      .toHaveLength(0);

    const blockList = await request(app)
      .get("/moderation/blocks")
      .set(protocolHeaders)
      .set("Authorization", reporter.authorization);
    expect(blockList.status).toBe(200);
    expect(blockList.body.blockedUsers).toEqual([
      expect.objectContaining({ user_id: target.userId }),
    ]);

    const report = await request(app)
      .post("/moderation/reports")
      .set(protocolHeaders)
      .set("Authorization", reporter.authorization)
      .send({
        reportedUserId: target.userId,
        roomId: room.body.roomId,
        messageId,
        category: "harassment",
      });
    expect(report.status).toBe(201);

    const hiddenAdmin = await request(app).get("/admin/moderation/reports");
    expect(hiddenAdmin.status).toBe(404);
    const reports = await request(app)
      .get("/admin/moderation/reports?status=open")
      .set("x-resonanse-moderation-token", "moderation-test-secret");
    expect(reports.status).toBe(200);
    expect(reports.body.reports).toEqual([
      expect.objectContaining({
        report_id: report.body.reportId,
        reported_user_id: target.userId,
        evidence_text: "reported evidence",
      }),
    ]);

    const resolved = await request(app)
      .patch(`/admin/moderation/reports/${report.body.reportId}`)
      .set("x-resonanse-moderation-token", "moderation-test-secret")
      .send({ status: "actioned", resolutionNote: "Temporary suspension" });
    expect(resolved.status).toBe(204);

    const suspension = await request(app)
      .put(`/admin/moderation/users/${encodeURIComponent(target.userId)}/suspension`)
      .set("x-resonanse-moderation-token", "moderation-test-secret")
      .send({ durationHours: 1, reason: "harassment" });
    expect(suspension.status).toBe(200);
    const suspendedProfile = await request(app)
      .get("/profile")
      .set(protocolHeaders)
      .set("Authorization", target.authorization);
    expect(suspendedProfile.status).toBe(403);
    expect(suspendedProfile.body.code).toBe("account_suspended");

    const unsuspended = await request(app)
      .delete(`/admin/moderation/users/${encodeURIComponent(target.userId)}/suspension`)
      .set("x-resonanse-moderation-token", "moderation-test-secret");
    expect(unsuspended.status).toBe(204);

    const exported = await request(app)
      .get("/account/export")
      .set(protocolHeaders)
      .set("Authorization", reporter.authorization);
    expect(exported.status).toBe(200);
    expect(exported.headers["content-disposition"]).toContain("attachment");
    expect(exported.body.data.profile).not.toHaveProperty("token_secret");
    expect(exported.body.data.profile).not.toHaveProperty("password_hash");
    expect(exported.body.data.blocks).toEqual([
      expect.objectContaining({ user_id: target.userId }),
    ]);
    expect(exported.body.data.reports).toEqual([
      expect.objectContaining({ report_id: report.body.reportId }),
    ]);

    await db.deleteUserAccount(target.userId);
    const redacted = await db.listAbuseReports({ limit: 10 });
    expect(redacted).toEqual([
      expect.objectContaining({
        report_id: report.body.reportId,
        reported_user_id: null,
        comment: null,
        evidence_text: null,
      }),
    ]);
  });

  test("rejects a report about a room the reporter was never part of", async () => {
    const insider = await signUp("insider");
    const outsider = await signUp("outsider");
    const bystander = await signUp("bystander");

    const room = await request(app)
      .post("/rooms")
      .set(protocolHeaders)
      .set("Authorization", insider.authorization)
      .send({ name: "Private conversation", isPrivate: false });
    expect(room.status).toBe(201);
    const messageId = await db.saveChatMessage(
      room.body.roomId,
      insider.userId,
      "insider",
      "Insider",
      "message the outsider never saw",
      new Date().toISOString(),
    );

    // Without a membership check the distinct error codes let any account probe
    // who authored an arbitrary message id, and bypass its own report quota.
    const byMessage = await request(app)
      .post("/moderation/reports")
      .set(protocolHeaders)
      .set("Authorization", outsider.authorization)
      .send({ messageId, category: "harassment" });
    expect(byMessage.status).toBe(404);
    expect(byMessage.body.code).toBe("report_context_not_found");

    const mismatched = await request(app)
      .post("/moderation/reports")
      .set(protocolHeaders)
      .set("Authorization", outsider.authorization)
      .send({
        reportedUserId: bystander.userId,
        messageId,
        category: "harassment",
      });
    // Same answer as the unknown-message case: no authorship oracle.
    expect(mismatched.status).toBe(404);
    expect(mismatched.body.code).toBe("report_context_not_found");

    const byRoom = await request(app)
      .post("/moderation/reports")
      .set(protocolHeaders)
      .set("Authorization", outsider.authorization)
      .send({ roomId: room.body.roomId, category: "spam" });
    expect(byRoom.status).toBe(404);

    // The participant keeps full access to the same report.
    const allowed = await request(app)
      .post("/moderation/reports")
      .set(protocolHeaders)
      .set("Authorization", insider.authorization)
      .send({ roomId: room.body.roomId, category: "spam" });
    expect(allowed.status).toBe(201);
  });
});

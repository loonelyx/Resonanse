const db = require("../database");

function rawGet(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.db.get(sql, params, (error, row) => {
      if (error) reject(error);
      else resolve(row || null);
    });
  });
}

function rawAll(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.db.all(sql, params, (error, rows) => {
      if (error) reject(error);
      else resolve(rows || []);
    });
  });
}

function rawRun(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.db.run(sql, params, (error) => (error ? reject(error) : resolve()));
  });
}

describe("catalog database queue", () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test("deduplicates concurrent ingestion requests and recovers processing jobs", async () => {
    const userId = "user_catalog_database_test";
    await db.createPasswordUser({
      userId,
      tokenSecret: "token-secret",
      ownershipHash: "ownership-hash",
      passwordHash: "password-hash",
      username: "catalog_database_test",
      nickname: "Catalog",
    });
    const track = await db.upsertCatalogTrack({
      catalogId: "soundcloud_987654321",
      provider: "soundcloud",
      providerTrackId: "987654321",
      permalinkUrl: "https://soundcloud.com/artist/track",
      title: "Track",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 120000,
      playbackCount: 123456,
    });
    expect(track.playback_count).toBe(123456);

    const refreshedTrack = await db.upsertCatalogTrack({
      catalogId: "soundcloud_987654321",
      provider: "soundcloud",
      providerTrackId: "987654321",
      permalinkUrl: "https://soundcloud.com/artist/track",
      title: "Track",
      artist: "Artist",
      artworkUrl: null,
      durationMs: 120000,
      playbackCount: 234567,
    });
    expect(refreshedTrack.playback_count).toBe(234567);

    const [first, second] = await Promise.all([
      db.queueCatalogIngestion(track.catalog_id, userId),
      db.queueCatalogIngestion(track.catalog_id, userId),
    ]);
    expect(second.job_id).toBe(first.job_id);
    expect(await db.markCatalogIngestionRunning(track.catalog_id)).toBe(true);
    expect((await db.getCatalogIngestionJob(track.catalog_id)).status).toBe("processing");
    expect((await db.getCatalogTrack(track.catalog_id)).storage_state).toBe("processing");

    const duplicateWhileProcessing = await db.queueCatalogIngestion(track.catalog_id, userId);
    expect(duplicateWhileProcessing.status).toBe("processing");
    expect((await db.getCatalogIngestionJob(track.catalog_id)).status).toBe("processing");
    expect((await db.getCatalogTrack(track.catalog_id)).storage_state).toBe("processing");

    await db.requeueCatalogIngestion(track.catalog_id);
    expect((await db.getCatalogIngestionJob(track.catalog_id)).status).toBe("queued");
    expect((await db.getCatalogTrack(track.catalog_id)).storage_state).toBe("queued");
    expect(await db.markCatalogIngestionRunning(track.catalog_id)).toBe(true);

    await db.recoverCatalogIngestions();
    expect((await db.getCatalogIngestionJob(track.catalog_id)).status).toBe("queued");
    expect((await db.getCatalogTrack(track.catalog_id)).storage_state).toBe("queued");

    const rawFailure = new Error(
      "ffmpeg https://media.example/audio?Signature=secret " +
      "C:\\Users\\Max\\catalog\\staging.mp3 token=private-token",
    );
    rawFailure.code = "catalog_tool_failed";
    await db.markCatalogIngestionFailed(track.catalog_id, rawFailure);
    const failedJob = await db.getCatalogIngestionJob(track.catalog_id);
    expect(failedJob).toMatchObject({
      status: "failed",
      last_error_code: "catalog_tool_failed",
      last_error: "Не удалось обработать аудио",
    });
    expect(failedJob.last_error_diagnostic).toContain("[url]");
    expect(failedJob.last_error_diagnostic).toContain("[local-path]");
    expect(failedJob.last_error_diagnostic).not.toContain("secret");
    expect(failedJob.last_error_diagnostic).not.toContain("private-token");
    expect(await db.getCatalogTrack(track.catalog_id)).toMatchObject({
      storage_state: "failed",
      last_error_code: "catalog_tool_failed",
      last_error: "Не удалось обработать аудио",
    });
  });

  test("serializes catalog transactions on the shared sqlite connection", async () => {
    const tracks = await Promise.all(["101", "102"].map((id) =>
      db.upsertCatalogTrack({
        catalogId: `soundcloud_${id}`,
        provider: "soundcloud",
        providerTrackId: id,
        permalinkUrl: `https://soundcloud.com/artist/track-${id}`,
        title: `Track ${id}`,
        artist: "Artist",
        artworkUrl: null,
        durationMs: 120000,
      })));

    await expect(Promise.all(tracks.map((track, index) =>
      db.markCatalogIngestionFailed(track.catalog_id, `failure-${index}`),
    ))).resolves.toHaveLength(2);
    await expect(Promise.all(tracks.map((track) =>
      db.getCatalogTrack(track.catalog_id),
    ))).resolves.toEqual([
      expect.objectContaining({ storage_state: "failed" }),
      expect.objectContaining({ storage_state: "failed" }),
    ]);
  });

  test("atomically enforces per-user catalog and active-job quotas", async () => {
    const suffix = `${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    const userId = `user_catalog_quota_${suffix}`;
    await db.createPasswordUser({
      userId,
      tokenSecret: "quota-token-secret",
      ownershipHash: "quota-ownership-hash",
      passwordHash: "quota-password-hash",
      username: `catalog_quota_${suffix}`.slice(0, 32),
      nickname: "Quota",
    });
    const tracks = await Promise.all(["a", "b", "c"].map((id) =>
      db.upsertCatalogTrack({
        catalogId: `soundcloud_quota_${suffix}_${id}`,
        provider: "soundcloud",
        providerTrackId: `quota_${suffix}_${id}`,
        permalinkUrl: `https://soundcloud.com/artist/quota-${suffix}-${id}`,
        title: `Quota ${id}`,
        artist: "Artist",
        artworkUrl: null,
        durationMs: 60_000,
      })));
    const options = {
      userId,
      queueIngestion: false,
      maxTracks: 1,
      maxLogicalBytes: 100 * 1024 * 1024,
      maxTrackBytes: 20 * 1024 * 1024,
      maxActiveJobsPerUser: 1,
      maxActiveJobsTotal: 100,
    };

    const claims = await Promise.allSettled(tracks.slice(0, 2).map((track) =>
      db.claimCatalogTrack({ ...options, catalogId: track.catalog_id })));
    expect(claims.filter((result) => result.status === "fulfilled")).toHaveLength(1);
    expect(claims.filter((result) => result.status === "rejected")[0].reason)
      .toMatchObject({ code: "CATALOG_USER_TRACK_LIMIT", status: 409 });
    expect(await db.getUserCatalogTracks(userId)).toHaveLength(1);

    const jobUserId = `user_catalog_jobs_${suffix}`;
    await db.createPasswordUser({
      userId: jobUserId,
      tokenSecret: "job-token-secret",
      ownershipHash: "job-ownership-hash",
      passwordHash: "job-password-hash",
      username: `catalog_jobs_${suffix}`.slice(0, 32),
      nickname: "Jobs",
    });
    const jobOptions = {
      ...options,
      userId: jobUserId,
      queueIngestion: true,
      maxTracks: 10,
    };
    await db.claimCatalogTrack({
      ...jobOptions,
      catalogId: tracks[0].catalog_id,
    });
    await expect(db.claimCatalogTrack({
      ...jobOptions,
      catalogId: tracks[2].catalog_id,
    })).rejects.toMatchObject({ code: "CATALOG_USER_JOB_LIMIT", status: 429 });
    expect(await db.getUserCatalogTracks(jobUserId)).toHaveLength(1);
  });

  test("garbage-collects a catalog track only after its last user removes it", async () => {
    const suffix = `${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    const users = await Promise.all(["a", "b"].map(async (marker) => {
      const userId = `user_catalog_remove_${suffix}_${marker}`;
      await db.createPasswordUser({
        userId,
        tokenSecret: `remove-token-${marker}`,
        ownershipHash: `remove-owner-${marker}`,
        passwordHash: `remove-password-${marker}`,
        username: `remove_${suffix}_${marker}`.slice(0, 32),
        nickname: `Remove ${marker}`,
      });
      return userId;
    }));
    const track = await db.upsertCatalogTrack({
      catalogId: `soundcloud_remove_${suffix}`,
      provider: "soundcloud",
      providerTrackId: `remove_${suffix}`,
      permalinkUrl: `https://soundcloud.com/artist/remove-${suffix}`,
      title: "Remove",
      artist: "Artist",
      durationMs: 1000,
    });
    const filename = `${"a".repeat(64)}.mp3`;
    await db.markCatalogIngestionStored(track.catalog_id, {
      filename,
      sizeBytes: 1024,
      codec: "mp3",
      bitrate: 320000,
    });
    const claimOptions = {
      catalogId: track.catalog_id,
      queueIngestion: false,
      maxTracks: 10,
      maxLogicalBytes: 10 * 1024 * 1024,
      maxTrackBytes: 1024 * 1024,
      maxActiveJobsPerUser: 1,
      maxActiveJobsTotal: 100,
    };
    await Promise.all(users.map((userId) =>
      db.claimCatalogTrack({ ...claimOptions, userId })));

    await expect(db.removeUserCatalogTrack(users[0], track.catalog_id)).resolves
      .toMatchObject({ removed: true, catalogDeleted: false, filename: null });
    expect(await db.getCatalogTrack(track.catalog_id)).not.toBeNull();

    await expect(db.removeUserCatalogTrack(users[1], track.catalog_id)).resolves
      .toMatchObject({ removed: true, catalogDeleted: true, filename });
    expect(await db.getCatalogTrack(track.catalog_id)).toBeNull();
  });

  test("atomically erases account attribution while preserving shared catalog data", async () => {
    const suffix = `${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    const deletedUserId = `user_delete_${suffix}`;
    const survivorUserId = `user_survivor_${suffix}`;
    await Promise.all([
      db.createPasswordUser({
        userId: deletedUserId,
        tokenSecret: "delete-token",
        ownershipHash: "delete-owner",
        passwordHash: "delete-password",
        username: `delete_${suffix}`.slice(0, 32),
        nickname: "Delete Me",
      }),
      db.createPasswordUser({
        userId: survivorUserId,
        tokenSecret: "survivor-token",
        ownershipHash: "survivor-owner",
        passwordHash: "survivor-password",
        username: `survivor_${suffix}`.slice(0, 32),
        nickname: "Survivor",
      }),
    ]);

    const roomId = `room_survivor_${suffix}`;
    await db.createRoom({
      roomId,
      name: "Survivor room",
      ownerId: survivorUserId,
      isPrivate: false,
      passwordHash: null,
      maxActiveRooms: 1000,
    });
    await db.addParticipant(roomId, deletedUserId, "deleted_name", "Deleted Nick");
    await db.saveChatMessage(
      roomId,
      deletedUserId,
      "deleted_name",
      "Deleted Nick",
      "message to erase",
      new Date().toISOString(),
    );
    await rawRun(
      `INSERT INTO rooms (
         room_id, name, owner_id, is_private, leader_id,
         created_at, updated_at, is_active
       ) VALUES (?, ?, ?, 0, ?, ?, ?, 0)`,
      [
        `room_owned_${suffix}`,
        "Historical owned room",
        deletedUserId,
        deletedUserId,
        new Date().toISOString(),
        new Date().toISOString(),
      ],
    );

    const sharedTrack = await db.upsertCatalogTrack({
      catalogId: `soundcloud_shared_delete_${suffix}`,
      provider: "soundcloud",
      providerTrackId: `shared_delete_${suffix}`,
      permalinkUrl: `https://soundcloud.com/artist/shared-delete-${suffix}`,
      title: "Shared",
      artist: "Artist",
      durationMs: 1000,
    });
    const orphanTrack = await db.upsertCatalogTrack({
      catalogId: `soundcloud_orphan_delete_${suffix}`,
      provider: "soundcloud",
      providerTrackId: `orphan_delete_${suffix}`,
      permalinkUrl: `https://soundcloud.com/artist/orphan-delete-${suffix}`,
      title: "Orphan",
      artist: "Artist",
      durationMs: 1000,
    });
    const claimOptions = {
      maxTracks: 10,
      maxLogicalBytes: 10 * 1024 * 1024,
      maxTrackBytes: 1024 * 1024,
      maxActiveJobsPerUser: 10,
      maxActiveJobsTotal: 100,
    };
    await db.claimCatalogTrack({
      ...claimOptions,
      userId: deletedUserId,
      catalogId: sharedTrack.catalog_id,
      queueIngestion: true,
    });
    await db.claimCatalogTrack({
      ...claimOptions,
      userId: survivorUserId,
      catalogId: sharedTrack.catalog_id,
      queueIngestion: false,
    });
    const orphanFilename = `${"d".repeat(64)}.mp3`;
    await db.markCatalogIngestionStored(orphanTrack.catalog_id, {
      filename: orphanFilename,
      sizeBytes: 1024,
      codec: "mp3",
      bitrate: 320000,
    });
    await db.claimCatalogTrack({
      ...claimOptions,
      userId: deletedUserId,
      catalogId: orphanTrack.catalog_id,
      queueIngestion: false,
    });

    await expect(db.deleteUserAccount(deletedUserId)).resolves.toEqual({
      deleted: true,
      filenames: [orphanFilename],
      deletedCatalogIds: [orphanTrack.catalog_id],
    });

    expect(await db.getUserAuth(deletedUserId)).toBeNull();
    expect(await rawGet("SELECT 1 AS present FROM chat_messages WHERE user_id = ?", [deletedUserId]))
      .toBeNull();
    expect(await rawGet("SELECT 1 AS present FROM room_participants WHERE user_id = ?", [deletedUserId]))
      .toBeNull();
    expect(await rawGet("SELECT 1 AS present FROM active_user_rooms WHERE user_id = ?", [deletedUserId]))
      .toBeNull();
    expect(await rawGet("SELECT 1 AS present FROM rooms WHERE owner_id = ?", [deletedUserId]))
      .toBeNull();
    expect(await rawGet("SELECT 1 AS present FROM user_catalog_tracks WHERE user_id = ?", [deletedUserId]))
      .toBeNull();
    expect(await db.getCatalogTrack(orphanTrack.catalog_id)).toBeNull();
    expect(await db.getCatalogTrack(sharedTrack.catalog_id)).not.toBeNull();
    expect(await db.getUserCatalogTracks(survivorUserId)).toEqual([
      expect.objectContaining({ catalog_id: sharedTrack.catalog_id }),
    ]);
    expect(await db.getCatalogIngestionJob(sharedTrack.catalog_id)).toMatchObject({
      requested_by: null,
    });
    expect(await rawAll("PRAGMA foreign_key_check")).toEqual([]);
    await expect(db.deleteUserAccount(deletedUserId)).resolves.toEqual({
      deleted: false,
      filenames: [],
      deletedCatalogIds: [],
    });
  });
});

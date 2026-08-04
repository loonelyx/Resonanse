const authAbuse = require('../auth_abuse');
const db = require('../database');

describe('persistent authentication abuse controls', () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test('fails production config closed and does not support public signup', () => {
    expect(() => authAbuse.validateAuthAbuseConfig(
      authAbuse.resolveAuthAbuseConfig({ NODE_ENV: 'production' }),
    )).toThrow('RESONANSE_AUTH_ABUSE_SECRET');

    expect(() => authAbuse.validateAuthAbuseConfig(
      authAbuse.resolveAuthAbuseConfig({
        NODE_ENV: 'production',
        RESONANSE_AUTH_ABUSE_SECRET: 's'.repeat(32),
        RESONANSE_SIGNUP_MODE: 'public',
      }),
    )).toThrow('Public production signup is unsupported');

    expect(authAbuse.validateAuthAbuseConfig(
      authAbuse.resolveAuthAbuseConfig({
        NODE_ENV: 'production',
        RESONANSE_AUTH_ABUSE_SECRET: 's'.repeat(32),
        RESONANSE_SIGNUP_MODE: 'disabled',
      }),
    )).toMatchObject({ signupMode: 'disabled' });
  });

  test('requires strong one-time invite configuration', () => {
    expect(() => authAbuse.validateAuthAbuseConfig(
      authAbuse.resolveAuthAbuseConfig({
        NODE_ENV: 'test',
        RESONANSE_AUTH_ABUSE_SECRET: 'i'.repeat(32),
        RESONANSE_SIGNUP_MODE: 'invite',
      }),
    )).toThrow('RESONANSE_SIGNUP_INVITES');

    expect(authAbuse.validateAuthAbuseConfig(
      authAbuse.resolveAuthAbuseConfig({
        NODE_ENV: 'test',
        RESONANSE_AUTH_ABUSE_SECRET: 'i'.repeat(32),
        RESONANSE_SIGNUP_MODE: 'invite',
        RESONANSE_SIGNUP_INVITES: 'one-time-invite-code-123456',
      }),
    )).toMatchObject({
      signupMode: 'invite',
      inviteCodes: ['one-time-invite-code-123456'],
    });
  });

  test('stores only keyed bucket digests and atomically enforces the limit', async () => {
    const username = `sensitive_${Date.now()}`;
    const [bucket] = authAbuse.requestRateLimitBuckets(
      'login', username, '203.0.113.9', { NODE_ENV: 'test' },
    );
    expect(bucket.key).not.toContain(username);
    expect(bucket.key).toMatch(/^[a-f0-9]{64}$/);
    const strictBucket = { ...bucket, limit: 2, windowMs: 60_000 };

    const results = await Promise.allSettled([
      db.consumeAuthRateLimits([strictBucket], 1000),
      db.consumeAuthRateLimits([strictBucket], 1000),
      db.consumeAuthRateLimits([strictBucket], 1000),
    ]);
    expect(results.filter((result) => result.status === 'fulfilled')).toHaveLength(2);
    const rejected = results.find((result) => result.status === 'rejected');
    expect(rejected.reason).toMatchObject({
      code: 'AUTH_RATE_LIMIT',
      retryAfterMs: 60_000,
    });

    const persisted = await new Promise((resolve, reject) => {
      db.db.get(
        'SELECT bucket_key, attempts FROM auth_rate_limits WHERE bucket_key = ?',
        [bucket.key],
        (error, row) => (error ? reject(error) : resolve(row)),
      );
    });
    expect(persisted).toEqual({ bucket_key: bucket.key, attempts: 2 });
    expect(JSON.stringify(persisted)).not.toContain(username);

    await db.clearAuthRateLimits([bucket.key]);
    await expect(db.consumeAuthRateLimits([strictBucket], 2000)).resolves.toBeUndefined();
  });

  test('consumes an invite with account creation and rolls it back on conflict', async () => {
    const now = Date.now();
    const firstInvite = authAbuse.inviteHash(`first-invite-${now}-secure-code`);
    const rollbackInvite = authAbuse.inviteHash(`rollback-invite-${now}-secure-code`);
    await db.seedSignupInvites([
      { codeHash: firstInvite, createdAt: now, expiresAt: now + 60_000 },
      { codeHash: rollbackInvite, createdAt: now, expiresAt: now + 60_000 },
    ]);

    await expect(db.createPasswordUser({
      userId: `invite-user-${now}`,
      tokenSecret: 'token-secret',
      ownershipHash: 'ownership-hash',
      passwordHash: 'password-hash',
      username: `invite_account_${now}`,
      nickname: 'Invited',
      inviteCodeHash: firstInvite,
      inviteAt: now,
    })).resolves.toMatchObject({ created: true });
    await expect(db.isSignupInviteAvailable(firstInvite, now)).resolves.toBe(false);

    await expect(db.createPasswordUser({
      userId: `invite-conflict-${now}`,
      tokenSecret: 'token-secret',
      ownershipHash: 'ownership-hash',
      passwordHash: 'password-hash',
      username: `invite_account_${now}`,
      nickname: 'Conflict',
      inviteCodeHash: rollbackInvite,
      inviteAt: now,
    })).rejects.toMatchObject({ code: 'SQLITE_CONSTRAINT' });
    await expect(db.isSignupInviteAvailable(rollbackInvite, now)).resolves.toBe(true);
  });

  test('disables an unused invite removed from the bootstrap source', async () => {
    const now = Date.now();
    const invite = authAbuse.inviteHash(`revoked-invite-${now}-secure-code`);
    await db.seedSignupInvites([
      { codeHash: invite, createdAt: now, expiresAt: now + 60_000 },
    ]);
    await expect(db.isSignupInviteAvailable(invite, now)).resolves.toBe(true);

    await db.seedSignupInvites([]);
    await expect(db.isSignupInviteAvailable(invite, now)).resolves.toBe(false);
  });

  test('allows only one concurrent account to redeem an invite', async () => {
    const now = Date.now();
    const invite = authAbuse.inviteHash(`concurrent-invite-${now}-secure-code`);
    await db.seedSignupInvites([
      { codeHash: invite, createdAt: now, expiresAt: now + 60_000 },
    ]);
    const create = (suffix) => db.createPasswordUser({
      userId: `concurrent-invite-user-${suffix}-${now}`,
      tokenSecret: `token-${suffix}`,
      ownershipHash: `ownership-${suffix}`,
      passwordHash: `password-${suffix}`,
      username: `concurrent_invite_${suffix}_${now}`,
      nickname: suffix,
      inviteCodeHash: invite,
      inviteAt: now,
    });

    const results = await Promise.allSettled([create('a'), create('b')]);
    expect(results.filter((result) => result.status === 'fulfilled')).toHaveLength(1);
    expect(results.find((result) => result.status === 'rejected').reason)
      .toMatchObject({ code: 'SIGNUP_INVITE_INVALID' });
  });
});

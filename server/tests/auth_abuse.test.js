const db = require('../database');
const authAbuse = require('../auth_abuse');

describe('persistent auth abuse limits', () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test('resolves signup modes and rejects an unknown one', () => {
    expect(authAbuse.resolveAuthAbuseConfig({}).signupMode).toBe('public');
    expect(
      authAbuse.resolveAuthAbuseConfig({ RESONANSE_SIGNUP_MODE: 'disabled' }).signupMode,
    ).toBe('disabled');

    expect(() => authAbuse.validateAuthAbuseConfig({
      production: false,
      signupMode: 'invite',
      secret: 's'.repeat(32),
    })).toThrow(/must be disabled or public/);
  });

  // Production once forbade "public" because invites were the only sanctioned
  // way in. With invites removed, refusing public mode would leave no way to
  // register on a production server at all.
  test('permits public signup in production now that invites are gone', () => {
    expect(() => authAbuse.validateAuthAbuseConfig({
      production: true,
      signupMode: 'public',
      secret: 's'.repeat(32),
    })).not.toThrow();
  });

  test('requires a long abuse secret in production', () => {
    expect(() => authAbuse.validateAuthAbuseConfig({
      production: true,
      signupMode: 'public',
      secret: 'short',
    })).toThrow(/at least 32 bytes/);
  });

  test('signupAdmission follows the configured mode', () => {
    const admission = authAbuse.signupAdmission();
    // The module-level config is resolved from the test environment, where the
    // default mode is public.
    expect(admission.allowed).toBe(true);
  });

  test('rate-limit buckets never contain the raw identity', () => {
    const username = `abuse_${Date.now()}`;
    const buckets = authAbuse.requestRateLimitBuckets(
      'login',
      username,
      '203.0.113.7',
      { NODE_ENV: 'test' },
    );
    expect(buckets).toHaveLength(1);
    expect(JSON.stringify(buckets)).not.toContain(username);
  });

  test('adds an IP bucket outside the test environment', () => {
    const buckets = authAbuse.requestRateLimitBuckets(
      'login',
      'someone',
      '203.0.113.7',
      { NODE_ENV: 'production' },
    );
    expect(buckets).toHaveLength(2);
  });

  test('rejects an unknown rate-limit operation', () => {
    expect(() => authAbuse.requestRateLimitBuckets('recovery', 'x', '127.0.0.1'))
      .toThrow(/Unknown auth rate-limit operation/);
  });

  test('consumes and clears a persistent bucket', async () => {
    const username = `bucket_${Date.now()}`;
    const [bucket] = authAbuse.requestRateLimitBuckets(
      'login',
      username,
      '127.0.0.1',
      { NODE_ENV: 'test' },
    );
    const strictBucket = { ...bucket, limit: 1 };

    await expect(db.consumeAuthRateLimits([bucket], 1000)).resolves.toBeUndefined();
    await expect(db.consumeAuthRateLimits([bucket], 1000)).resolves.toBeUndefined();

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

  // Invites are gone: the helpers that seeded and consumed them must not come
  // back as dead exports that a future caller could wire up again.
  test('exposes no invite helpers', () => {
    expect(authAbuse.inviteHash).toBeUndefined();
    expect(authAbuse.signupInviteSeeds).toBeUndefined();
    expect(db.seedSignupInvites).toBeUndefined();
    expect(db.isSignupInviteAvailable).toBeUndefined();
  });

  test('creates a password account without an invite or ownership hash', async () => {
    const now = Date.now();
    await expect(db.createPasswordUser({
      userId: `plain-user-${now}`,
      tokenSecret: 'token-secret',
      passwordHash: 'password-hash',
      username: `plain_account_${now}`,
      nickname: 'Plain',
    })).resolves.toMatchObject({ created: true });
  });
});

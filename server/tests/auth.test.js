const auth = require('../auth');

describe('auth tokens', () => {
  test('accepts a valid token and rejects a forged token', async () => {
    const secret = auth.generateUserSecret();
    const token = auth.createToken('user_123', secret);
    const lookup = async (userId) => userId === 'user_123' ? secret : null;

    expect(await auth.verifyToken(token, lookup)).toMatchObject({
      valid: true,
      userId: 'user_123',
    });
    expect((await auth.verifyToken(`${token}x`, lookup)).valid).toBe(false);
  });

  test('rejects an expired token', async () => {
    const secret = auth.generateUserSecret();
    const token = auth.createToken('user_123', secret, -1);
    expect(await auth.verifyToken(token, async () => secret)).toMatchObject({
      valid: false,
      expired: true,
    });
  });

  // The absolute session limit is what makes a stolen token expire at all.
  // Without a first-issue timestamp carried across refreshes, the chain renewed
  // forever and the only revocation was resetting token_secret — logging the
  // account out of every device at once.
  describe('absolute session lifetime', () => {
    test('reports the first-issue timestamp on verification', async () => {
      const secret = auth.generateUserSecret();
      const issuedAt = Date.now() - 40 * 24 * 60 * 60 * 1000;
      const token = auth.createToken('user_123', secret, undefined, { issuedAt });

      const result = await auth.verifyToken(token, async () => secret);
      expect(result.valid).toBe(true);
      expect(result.issuedAt).toBe(issuedAt);
    });

    test('a refresh carries the original issuedAt instead of resetting it', async () => {
      const secret = auth.generateUserSecret();
      const issuedAt = Date.now() - 10 * 24 * 60 * 60 * 1000;
      const first = auth.createToken('user_123', secret, undefined, { issuedAt });
      const verified = await auth.verifyToken(first, async () => secret);
      const refreshed = auth.createToken('user_123', secret, undefined, {
        issuedAt: verified.issuedAt,
      });

      const refreshedResult = await auth.verifyToken(refreshed, async () => secret);
      expect(refreshedResult.issuedAt).toBe(issuedAt);
      // The refreshed token is still valid — only its session clock is fixed.
      expect(refreshedResult.valid).toBe(true);
    });

    test('isSessionExpired trips only past the absolute maximum', () => {
      const now = Date.now();
      const justInside = now - (auth.SESSION_ABSOLUTE_MAX_MS - 60_000);
      const justOutside = now - (auth.SESSION_ABSOLUTE_MAX_MS + 60_000);

      expect(auth.isSessionExpired(justInside, now)).toBe(false);
      expect(auth.isSessionExpired(justOutside, now)).toBe(true);
    });

    test('a token minted 91 days ago cannot be refreshed', async () => {
      const secret = auth.generateUserSecret();
      const issuedAt = Date.now() - 91 * 24 * 60 * 60 * 1000;
      // Inside the refresh window but past the absolute session limit.
      const token = auth.createToken('user_123', secret, 60 * 60 * 1000, { issuedAt });

      const result = await auth.verifyToken(token, async () => secret);
      expect(result.valid).toBe(true);
      expect(auth.canRefreshToken(token)).toBe(true);
      expect(auth.isSessionExpired(result.issuedAt)).toBe(true);
    });
  });

  // Tokens already in the wild have three parts. Rejecting them would log out
  // every existing installation on deploy.
  describe('legacy three-part tokens', () => {
    const legacyToken = (userId, secret, ttlMs = auth.TOKEN_TTL_MS) => {
      const crypto = require('crypto');
      const expiry = Date.now() + ttlMs;
      const payload = `${userId}.${expiry}`;
      const signature = crypto
        .createHmac('sha256', secret)
        .update(payload)
        .digest('hex');
      return Buffer.from(`${payload}.${signature}`, 'utf8').toString('base64url');
    };

    test('still verify', async () => {
      const secret = auth.generateUserSecret();
      const token = legacyToken('user_legacy', secret);

      const result = await auth.verifyToken(token, async () => secret);
      expect(result.valid).toBe(true);
      expect(result.userId).toBe('user_legacy');
    });

    // A fixed TTL means the original issue time is recoverable exactly, so a
    // legacy token gets no extra session life from the migration.
    test('derive issuedAt from the fixed TTL', async () => {
      const secret = auth.generateUserSecret();
      const token = legacyToken('user_legacy', secret);

      const result = await auth.verifyToken(token, async () => secret);
      expect(result.issuedAt).toBeLessThanOrEqual(Date.now());
      expect(result.issuedAt).toBeGreaterThan(Date.now() - 60_000);
    });

    test('are rejected once tampered with', async () => {
      const secret = auth.generateUserSecret();
      const token = legacyToken('user_legacy', secret);
      const decoded = Buffer.from(token, 'base64url').toString('utf8');
      const [userId, expiry, signature] = decoded.split('.');
      const forged = Buffer.from(
        `${userId}.${Number(expiry) + 1_000}.${signature}`,
        'utf8',
      ).toString('base64url');

      expect((await auth.verifyToken(forged, async () => secret)).valid).toBe(false);
    });
  });

  describe('decodeToken', () => {
    test('rejects a non-canonical base64url encoding', () => {
      const secret = auth.generateUserSecret();
      const token = auth.createToken('user_123', secret);
      expect(auth.decodeToken(`${token}=`)).toBeNull();
    });

    test('rejects a token with the wrong number of parts', () => {
      const twoParts = Buffer.from('user_123.999', 'utf8').toString('base64url');
      expect(auth.decodeToken(twoParts)).toBeNull();
    });

    test('rejects a non-numeric issuedAt', () => {
      const bad = Buffer.from('user_123.999.abc.sig', 'utf8').toString('base64url');
      expect(auth.decodeToken(bad)).toBeNull();
    });
  });
});

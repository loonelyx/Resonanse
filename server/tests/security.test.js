const security = require('../security');

describe('security', () => {
  describe('hashPassword / verifyPassword', () => {
    test('hashes and verifies password', async () => {
      const password = 'secret123';
      const hash = await security.hashPassword(password);
      expect(hash).toBeTruthy();

      const valid = await security.verifyPassword(password, hash);
      expect(valid).toBe(true);

      const invalid = await security.verifyPassword('wrong', hash);
      expect(invalid).toBe(false);
    });

    test('hashPassword returns null for empty password', async () => {
      const hash = await security.hashPassword('');
      expect(hash).toBeNull();
    });

    test('verifyPassword returns false for missing inputs', async () => {
      expect(await security.verifyPassword('', 'hash')).toBe(false);
      expect(await security.verifyPassword('pass', null)).toBe(false);
    });
  });

  describe('account password hashing', () => {
    test('does not truncate after bcrypts 72-byte boundary', async () => {
      const password = `${'д'.repeat(50)}-first-ending`;
      const samePrefix = `${'д'.repeat(50)}-other-ending`;
      const hash = await security.hashAccountPassword(password);

      expect(await security.verifyAccountPassword(password, hash)).toBe(true);
      expect(await security.verifyAccountPassword(samePrefix, hash)).toBe(false);
    });
  });

  describe('room password hashing', () => {
    test('uses the domain-separated prehash like account passwords', async () => {
      const password = `${'д'.repeat(50)}-first-ending`;
      const samePrefix = `${'д'.repeat(50)}-other-ending`;
      const hash = await security.hashPassword(password);

      expect(await security.verifyPassword(password, hash)).toBe(true);
      expect(await security.verifyPassword(samePrefix, hash)).toBe(false);
    });

    test('room and account prehashes are domain-separated', () => {
      const password = 'shared-password-123';
      const roomMaterial = security.roomPasswordMaterial(password);
      const accountMaterial = security.accountPasswordMaterial(password);
      expect(roomMaterial).not.toBeNull();
      expect(roomMaterial).not.toBe(accountMaterial);
      expect(roomMaterial.startsWith('resonanse-room-v1:')).toBe(true);
    });

    test('legacy raw-bcrypt room hashes still verify (migration window)', async () => {
      const bcrypt = require('bcrypt');
      const password = 'legacy-room-password';
      const legacyHash = await bcrypt.hash(password, 10);

      expect(await security.verifyPassword(password, legacyHash)).toBe(true);
      expect(await security.verifyPassword('wrong', legacyHash)).toBe(false);
    });
  });

  describe('validatePassword', () => {
    test('accepts valid password', () => {
      const result = security.validatePassword('12345678');
      expect(result.valid).toBe(true);
    });

    test('rejects empty password', () => {
      const result = security.validatePassword('');
      expect(result.valid).toBe(false);
    });

    test('rejects too short password', () => {
      const result = security.validatePassword('1234567');
      expect(result.valid).toBe(false);
    });

    test('rejects too long password', () => {
      const result = security.validatePassword('a'.repeat(129));
      expect(result.valid).toBe(false);
    });
  });

  describe('validateAccountPassword', () => {
    test('requires at least 8 characters for an account', () => {
      expect(security.validateAccountPassword('1234567')).toMatchObject({
        valid: false,
        code: 'password_too_short',
      });
      expect(security.validateAccountPassword('strong-pass')).toEqual({ valid: true });
    });

    test('rejects a normalized compromised password', () => {
      expect(security.validateAccountPassword('  Password1234  ')).toMatchObject({
        valid: false,
        code: 'password_compromised',
      });
    });
  });

  describe('WebSocketRateLimiter', () => {
    beforeEach(() => {
      jest.useFakeTimers();
    });

    afterEach(() => {
      jest.useRealTimers();
    });

    test('allows messages within limit', () => {
      const limiter = new security.wsRateLimiter.constructor(20, 10000);
      for (let i = 0; i < 20; i++) {
        expect(limiter.checkLimit('user1').allowed).toBe(true);
      }
    });

    test('blocks messages over limit', () => {
      const limiter = new security.wsRateLimiter.constructor(5, 10000);
      for (let i = 0; i < 5; i++) {
        limiter.checkLimit('user1');
      }
      const result = limiter.checkLimit('user1');
      expect(result.allowed).toBe(false);
      expect(result.error).toContain('Слишком много сообщений');
    });

    test('cleanup removes stale entries', () => {
      const limiter = new security.wsRateLimiter.constructor(5, 10000);
      limiter.checkLimit('user1');
      expect(limiter.userMessages.has('user1')).toBe(true);

      jest.advanceTimersByTime(11000);
      limiter.cleanup();
      expect(limiter.userMessages.has('user1')).toBe(false);
    });
  });
});

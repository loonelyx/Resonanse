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

  describe('validatePassword', () => {
    test('accepts valid password', () => {
      const result = security.validatePassword('1234');
      expect(result.valid).toBe(true);
    });

    test('rejects empty password', () => {
      const result = security.validatePassword('');
      expect(result.valid).toBe(false);
    });

    test('rejects too short password', () => {
      const result = security.validatePassword('123');
      expect(result.valid).toBe(false);
    });

    test('rejects too long password', () => {
      const result = security.validatePassword('a'.repeat(129));
      expect(result.valid).toBe(false);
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

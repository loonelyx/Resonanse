const auth = require('../auth');

describe('auth tokens', () => {
  test('accepts a valid token and rejects a forged token', async () => {
    const secret = auth.generateUserSecret();
    const token = auth.createToken('user_123', secret);
    const lookup = async (userId) => userId === 'user_123' ? secret : null;

    expect(await auth.verifyToken(token, lookup)).toEqual({ valid: true, userId: 'user_123' });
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
});

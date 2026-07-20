const { registerUser, getUserSecret, initDatabase, closeDatabase, db } = require('../database');
const { generateUserSecret } = require('../auth');

describe('registerUser', () => {
  beforeAll(() => initDatabase());
  afterAll(() => closeDatabase());

  test('preserves created_at when an existing record is updated', async () => {
    const id = `test-user-${Date.now()}`;
    const s1 = generateUserSecret();

    await registerUser(id, s1);
    expect(await getUserSecret(id)).toBe(s1);

    const savedAt = await new Promise((resolve, reject) =>
      db.get('SELECT created_at FROM users WHERE user_id=?', [id], (error, row) =>
        error ? reject(error) : resolve(row.created_at)),
    );

    const s2 = generateUserSecret();
    await registerUser(id, s2);
    expect(await getUserSecret(id)).toBe(s2);

    const createdAfterRelogin = await new Promise((resolve, reject) =>
      db.get('SELECT created_at FROM users WHERE user_id=?', [id], (error, row) =>
        error ? reject(error) : resolve(row.created_at)),
    );
    expect(createdAfterRelogin).toBe(savedAt);
  });
});

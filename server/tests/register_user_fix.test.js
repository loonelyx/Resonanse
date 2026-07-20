const { registerUser, getUserSecret, initDatabase, closeDatabase, db } = require('../database');
const { generateUserSecret } = require('../auth');

describe('registerUser', () => {
  beforeAll(() => initDatabase());
  afterAll(() => closeDatabase());

  test('does not overwrite an existing identity', async () => {
    const id = `test-user-${Date.now()}`;
    const s1 = generateUserSecret();

    const first = await registerUser(id, s1, 'ownership-1');
    expect(first.created).toBe(true);
    expect(await getUserSecret(id)).toBe(s1);

    const savedAt = await new Promise((resolve, reject) =>
      db.get('SELECT created_at FROM users WHERE user_id=?', [id], (error, row) =>
        error ? reject(error) : resolve(row.created_at)),
    );

    const s2 = generateUserSecret();
    const second = await registerUser(id, s2, 'ownership-2');
    expect(second.created).toBe(false);
    expect(await getUserSecret(id)).toBe(s1);

    const createdAfterRelogin = await new Promise((resolve, reject) =>
      db.get('SELECT created_at FROM users WHERE user_id=?', [id], (error, row) =>
        error ? reject(error) : resolve(row.created_at)),
    );
    expect(createdAfterRelogin).toBe(savedAt);
  });
});

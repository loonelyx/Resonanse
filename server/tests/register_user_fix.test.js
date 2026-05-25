// Временный тест: проверка сохранения created_at при повторном логине
const { registerUser, getUserSecret, initDatabase, closeDatabase, db } = require('../database');
const { generateUserSecret } = require('../auth');

(async () => {
  await initDatabase();
  const id = 'test-user-crit1';
  const s1 = generateUserSecret();

  await registerUser(id, s1);
  const r1 = await getUserSecret(id);
  console.log('Secret after register:', r1 === s1 ? 'OK' : 'FAIL');

  const savedAt = await new Promise((res, rej) =>
    db.get('SELECT created_at FROM users WHERE user_id=?', [id], (e, r) => e ? rej(e) : res(r.created_at))
  );
  console.log('created_at saved:', savedAt);

  await new Promise(r => setTimeout(r, 200));

  const s2 = generateUserSecret();
  await registerUser(id, s2);
  const r2 = await getUserSecret(id);
  console.log('Secret after re-login:', r2 === s2 ? 'OK' : 'FAIL');

  const createdAfterRelogin = await new Promise((res, rej) =>
    db.get('SELECT created_at FROM users WHERE user_id=?', [id], (e, r) => e ? rej(e) : res(r.created_at))
  );
  console.log('created_at preserved:', createdAfterRelogin === savedAt ? 'OK (preserved)' : 'FAIL (overwritten)');

  await closeDatabase();
  console.log('DONE');
})().catch(e => { console.error(e); process.exit(1); });

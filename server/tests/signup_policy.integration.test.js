const request = require('supertest');

// Signup invites were removed from the product. What remains to police is the
// `disabled` mode: a closed server must refuse registration outright, and must
// do so before spending bcrypt work on the request.
const previousEnv = {
  HOST: process.env.HOST,
  HTTP_PORT: process.env.HTTP_PORT,
  WS_PORT: process.env.WS_PORT,
  RESONANSE_SIGNUP_MODE: process.env.RESONANSE_SIGNUP_MODE,
  RESONANSE_AUTH_ABUSE_SECRET: process.env.RESONANSE_AUTH_ABUSE_SECRET,
};
process.env.HOST = '127.0.0.1';
process.env.HTTP_PORT = '0';
process.env.WS_PORT = '0';
process.env.RESONANSE_SIGNUP_MODE = 'disabled';
process.env.RESONANSE_AUTH_ABUSE_SECRET = 'signup-test-secret-12345678901234567890';

const { app, startServer } = require('../index');
const security = require('../security');

const headers = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};

function signupBody(username) {
  return {
    username,
    nickname: username,
    password: 'correct horse battery staple',
    policyAccepted: true,
    acceptedPolicyVersion: '2026-08-03',
  };
}

describe('disabled signup policy', () => {
  jest.setTimeout(30_000);
  let runtime;

  beforeAll(async () => {
    runtime = await startServer({ installSignalHandlers: false });
  });

  afterAll(async () => {
    if (runtime) await runtime.close('TEST');
    for (const [key, value] of Object.entries(previousEnv)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });

  test('refuses registration before doing bcrypt work', async () => {
    const passwordSpy = jest.spyOn(security, 'hashAccountPassword');
    try {
      const response = await request(app).post('/auth/signup').set(headers)
        .send(signupBody('closed_signup_account'));

      expect(response.status).toBe(503);
      expect(response.body.code).toBe('signup_disabled');
      expect(passwordSpy).not.toHaveBeenCalled();
    } finally {
      passwordSpy.mockRestore();
    }
  });

  // An invite code in the body must not become a way past a closed server.
  test('ignores a leftover invite code from an older client', async () => {
    const response = await request(app).post('/auth/signup').set(headers)
      .send({
        ...signupBody('legacy_invite_client'),
        inviteCode: 'signup-invite-a-12345678901234567890',
      });

    expect(response.status).toBe(503);
    expect(response.body.code).toBe('signup_disabled');
  });
});

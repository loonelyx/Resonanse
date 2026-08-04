const path = require("path");
const { spawnSync } = require("child_process");

const script = path.resolve(__dirname, "..", "scripts", "release-gate.js");

function runGate(overrides = {}) {
  const env = { ...process.env };
  delete env.RESONANSE_RELEASE_RISK_MODE;
  delete env.RESONANSE_CATALOG_RELEASE_ENABLED;
  Object.assign(env, overrides);
  return spawnSync(process.execPath, [script], {
    cwd: path.resolve(__dirname, ".."),
    env,
    encoding: "utf8",
  });
}

describe("release gate", () => {
  test("fails closed while formal governance approval is pending", () => {
    const result = runGate();

    expect(result.status).toBe(1);
    expect(result.stderr).toContain("Release gate failed:");
    expect(result.stderr).toContain("governance approval is not APPROVED");
  });

  test("allows the explicitly enabled owner-accepted catalog risk mode", () => {
    const result = runGate({
      RESONANSE_RELEASE_RISK_MODE: "owner_accepted",
      RESONANSE_CATALOG_RELEASE_ENABLED: "true",
    });

    expect(result.status).toBe(0);
    expect(result.stderr).toContain("OWNER-ACCEPTED RISK");
    expect(result.stderr).toContain("catalog=true");
  });
});

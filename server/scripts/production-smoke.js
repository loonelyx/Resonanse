#!/usr/bin/env node

const baseUrl = String(process.argv[2] || "").replace(/\/+$/, "");
const metricsToken = String(process.env.RESONANSE_METRICS_TOKEN || "");

async function expectJson(path, expectedStatus, predicate, headers = {}) {
  const response = await fetch(`${baseUrl}${path}`, { headers });
  const body = await response.json();
  if (response.status !== expectedStatus || !predicate(body)) {
    throw new Error(
      `${path} failed: status=${response.status} body=${JSON.stringify(body)}`,
    );
  }
  return body;
}

async function main() {
  const parsed = new URL(baseUrl);
  if (parsed.protocol !== "https:" || parsed.username || parsed.password) {
    throw new Error("Pass a credential-free HTTPS public base URL");
  }
  await expectJson("/health/live", 200, (body) => body.ok === true);
  await expectJson("/health/ready", 200, (body) => body.ready === true);
  await expectJson(
    "/status",
    200,
    (body) => body.ok === true && Number.isInteger(body.protocolVersion),
    {
      "x-resonanse-client": "Resonanse",
      "x-resonanse-protocol": "1",
    },
  );
  if (metricsToken) {
    const response = await fetch(`${baseUrl}/admin/metrics`, {
      headers: { "x-resonanse-metrics-token": metricsToken },
    });
    const body = await response.text();
    if (!response.ok || !body.includes("resonanse_ready 1")) {
      throw new Error(`/admin/metrics failed: status=${response.status}`);
    }
  }
  process.stdout.write("Resonanse production smoke passed\n");
}

main().catch((error) => {
  process.stderr.write(`${error.message}\n`);
  process.exitCode = 1;
});

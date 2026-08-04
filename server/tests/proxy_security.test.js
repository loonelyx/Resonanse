const express = require("express");
const request = require("supertest");

const {
  resolveProxyConfig,
  isPrivateOrLoopbackHost,
  validateProductionProxyConfig,
  secretMatches,
  checkEdgeRequest,
} = require("../proxy_security");

const edgeSecret = "s".repeat(32);

describe("single reverse-proxy security boundary", () => {
  test("uses safe production defaults and permissive development defaults", () => {
    expect(resolveProxyConfig({ NODE_ENV: "production", RESONANSE_EDGE_SECRET: edgeSecret }))
      .toMatchObject({
        production: true,
        host: "127.0.0.1",
        trustProxyHops: 1,
      });
    expect(resolveProxyConfig({ NODE_ENV: "development" })).toMatchObject({
      production: false,
      host: "0.0.0.0",
      trustProxyHops: 0,
    });
  });

  test("rejects public/wildcard bind, ambiguous hops and weak edge secrets", () => {
    const valid = resolveProxyConfig({
      NODE_ENV: "production",
      HOST: "10.20.30.40",
      TRUST_PROXY_HOPS: "1",
      RESONANSE_EDGE_SECRET: edgeSecret,
    });
    expect(() => validateProductionProxyConfig(valid)).not.toThrow();
    expect(isPrivateOrLoopbackHost("127.0.0.1")).toBe(true);
    expect(isPrivateOrLoopbackHost("::1")).toBe(true);
    expect(isPrivateOrLoopbackHost("192.168.1.20")).toBe(true);
    expect(isPrivateOrLoopbackHost("0.0.0.0")).toBe(false);
    expect(isPrivateOrLoopbackHost("203.0.113.10")).toBe(false);

    expect(() => validateProductionProxyConfig({ ...valid, host: "0.0.0.0" }))
      .toThrow(/private or loopback/);
    expect(() => validateProductionProxyConfig({ ...valid, trustProxyHops: 2 }))
      .toThrow(/exactly one/);
    expect(() => validateProductionProxyConfig({ ...valid, edgeSecret: "too-short" }))
      .toThrow(/32 random bytes/);
    expect(() => validateProductionProxyConfig({ ...valid, trustProxyHops: NaN }))
      .toThrow(/exactly one/);
  });

  test("accepts only overwritten single-hop HTTPS forwarding headers", () => {
    const config = {
      production: true,
      edgeSecret,
    };
    const validHeaders = {
      "x-resonanse-edge-secret": edgeSecret,
      "x-forwarded-for": "203.0.113.25",
      "x-forwarded-proto": "https",
    };
    expect(checkEdgeRequest(validHeaders, config)).toEqual({
      allowed: true,
      clientIp: "203.0.113.25",
    });
    expect(secretMatches(edgeSecret, edgeSecret)).toBe(true);
    expect(secretMatches(edgeSecret, "x".repeat(32))).toBe(false);
    expect(checkEdgeRequest({
      ...validHeaders,
      "x-resonanse-edge-secret": "x".repeat(32),
    }, config)).toMatchObject({ allowed: false, reason: "edge_secret" });
    expect(checkEdgeRequest({
      ...validHeaders,
      "x-forwarded-for": "198.51.100.99, 203.0.113.25",
    }, config)).toMatchObject({ allowed: false, reason: "forwarded_for" });
    expect(checkEdgeRequest({
      ...validHeaders,
      "x-forwarded-proto": "http",
    }, config)).toMatchObject({ allowed: false, reason: "forwarded_proto" });
    expect(checkEdgeRequest({
      ...validHeaders,
      forwarded: "for=198.51.100.99",
    }, config)).toMatchObject({ allowed: false, reason: "ambiguous_forwarding" });
  });

  test("passes the overwritten client IP to Express rate-limit identity", async () => {
    const config = {
      production: true,
      edgeSecret,
    };
    const app = express();
    app.set("trust proxy", 1);
    app.use((req, res, next) => {
      if (!checkEdgeRequest(req.headers, config).allowed) return res.status(404).end();
      next();
    });
    app.get("/ip", (req, res) => res.json({ ip: req.ip }));

    const accepted = await request(app).get("/ip")
      .set("x-resonanse-edge-secret", edgeSecret)
      .set("x-forwarded-for", "203.0.113.25")
      .set("x-forwarded-proto", "https");
    expect(accepted.status).toBe(200);
    expect(accepted.body.ip).toBe("203.0.113.25");

    const spoofed = await request(app).get("/ip")
      .set("x-resonanse-edge-secret", edgeSecret)
      .set("x-forwarded-for", "198.51.100.99, 203.0.113.25")
      .set("x-forwarded-proto", "https");
    expect(spoofed.status).toBe(404);
  });
});

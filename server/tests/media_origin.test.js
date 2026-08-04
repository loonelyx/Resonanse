const {
  parsePublicOrigin,
  normalizeSocketAddress,
  requestMediaOrigin,
} = require("../media_origin");

describe("canonical media origin", () => {
  test("accepts only a pure canonical HTTP(S) origin", () => {
    expect(parsePublicOrigin("https://API.Example.com:443/"))
      .toBe("https://api.example.com");
    expect(parsePublicOrigin("http://127.0.0.1:4444", { production: false }))
      .toBe("http://127.0.0.1:4444");
    expect(() => parsePublicOrigin("http://api.example.com", { production: true }))
      .toThrow(/HTTPS/);
    expect(() => parsePublicOrigin("https://user:pass@api.example.com"))
      .toThrow(/without credentials/);
    expect(() => parsePublicOrigin("https://api.example.com/media"))
      .toThrow(/must not contain a path/);
    expect(() => parsePublicOrigin("https://api.example.com?tenant=a"))
      .toThrow(/must not contain a path/);
    expect(() => parsePublicOrigin("not-a-url")).toThrow(/absolute HTTP/);
  });

  test("derives LAN authority from the accepted socket and ignores Host", () => {
    const request = {
      headers: { host: "attacker.example" },
      socket: {
        encrypted: false,
        localAddress: "::ffff:192.168.0.13",
        localPort: 4444,
      },
      get: () => "attacker.example",
    };
    expect(requestMediaOrigin(request)).toBe("http://192.168.0.13:4444");
    expect(requestMediaOrigin(request, { publicOrigin: "https://api.example.com" }))
      .toBe("https://api.example.com");
  });

  test("formats IPv6 socket origins without trusting an authority header", () => {
    expect(normalizeSocketAddress("::ffff:127.0.0.1")).toBe("127.0.0.1");
    expect(requestMediaOrigin({
      socket: { localAddress: "fd00::13", localPort: 4444, encrypted: false },
    })).toBe("http://[fd00::13]:4444");
    expect(requestMediaOrigin({
      socket: { localAddress: "invalid", localPort: 80, encrypted: false },
    })).toBe("http://127.0.0.1");
  });
});

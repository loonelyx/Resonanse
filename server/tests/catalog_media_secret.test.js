const { validateCatalogMediaSecret } = require("../catalog/service");

describe("catalog media secret policy", () => {
  const strong = "s".repeat(32);

  test("production with the catalog enabled fails closed without a strong secret", () => {
    // A missing secret used to fall back to a per-process random value: every
    // signed /catalog/audio and /catalog/media URL died on restart, and two
    // instances behind one edge could not verify each other's signatures.
    expect(() =>
      validateCatalogMediaSecret(undefined, { production: true, catalogEnabled: true }),
    ).toThrow(/RESONANSE_CATALOG_MEDIA_SECRET/);
    expect(() =>
      validateCatalogMediaSecret("", { production: true, catalogEnabled: true }),
    ).toThrow(/RESONANSE_CATALOG_MEDIA_SECRET/);
    expect(() =>
      validateCatalogMediaSecret("short", { production: true, catalogEnabled: true }),
    ).toThrow(/at least 32/);
    expect(() =>
      validateCatalogMediaSecret(strong, { production: true, catalogEnabled: true }),
    ).not.toThrow();
  });

  test("is not required when the catalog is disabled or outside production", () => {
    expect(() =>
      validateCatalogMediaSecret(undefined, { production: true, catalogEnabled: false }),
    ).not.toThrow();
    expect(() =>
      validateCatalogMediaSecret(undefined, { production: false, catalogEnabled: true }),
    ).not.toThrow();
  });
});

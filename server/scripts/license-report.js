const fs = require("fs");
const path = require("path");

const lockPath = path.resolve(__dirname, "..", "package-lock.json");
const lock = JSON.parse(fs.readFileSync(lockPath, "utf8"));
const packages = Object.entries(lock.packages || {})
  .filter(([packagePath]) => packagePath.startsWith("node_modules/"))
  .map(([packagePath, metadata]) => ({
    name: packagePath.split("node_modules/").at(-1),
    version: metadata.version || null,
    license: metadata.license || "UNKNOWN",
    developmentOnly: metadata.dev === true,
    optional: metadata.optional === true,
  }))
  .sort((left, right) => left.name.localeCompare(right.name));

process.stdout.write(`${JSON.stringify({
  generatedAt: new Date().toISOString(),
  lockfileVersion: lock.lockfileVersion,
  packageCount: packages.length,
  packages,
}, null, 2)}\n`);

const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");

const STORED_FILENAME_PATTERN = /^[a-f0-9]{64}\.mp3$/;

function assertSeparateRoots(catalogRoot, uploadsRoot) {
  if (!uploadsRoot) return;
  const catalog = path.resolve(catalogRoot);
  const uploads = path.resolve(uploadsRoot);
  const relativeCatalog = path.relative(uploads, catalog);
  const relativeUploads = path.relative(catalog, uploads);
  const isInside = (relative) => relative === "" ||
    (!relative.startsWith(`..${path.sep}`) && relative !== ".." && !path.isAbsolute(relative));
  if (isInside(relativeCatalog) || isInside(relativeUploads)) {
    throw new Error("Catalog media and room uploads directories must be separate");
  }
}

class CatalogStorage {
  constructor({ rootDir, stagingDir, uploadsDir } = {}) {
    const configuredRoot = rootDir || process.env.RESONANSE_CATALOG_MEDIA_DIR;
    this.rootDir = path.resolve(
      configuredRoot || (process.env.NODE_ENV === "test"
        ? fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-catalog-"))
        : path.join(__dirname, "..", "catalog-media")),
    );
    this.stagingDir = path.resolve(
      stagingDir || process.env.RESONANSE_CATALOG_STAGING_DIR || path.join(this.rootDir, ".staging"),
    );
    assertSeparateRoots(this.rootDir, uploadsDir);
    if (this.stagingDir === this.rootDir) {
      throw new Error("Catalog staging directory must not equal the media directory");
    }
    const relativeStaging = path.relative(this.rootDir, this.stagingDir);
    if (relativeStaging.startsWith(`..${path.sep}`) ||
        relativeStaging === ".." || path.isAbsolute(relativeStaging)) {
      throw new Error("Catalog staging directory must stay inside the media directory");
    }
    if (uploadsDir) assertSeparateRoots(this.stagingDir, uploadsDir);
  }

  initialize() {
    fs.mkdirSync(this.rootDir, { recursive: true });
    fs.mkdirSync(this.stagingDir, { recursive: true });
  }

  cleanupStaging() {
    this.initialize();
    let removed = 0;
    for (const entry of fs.readdirSync(this.stagingDir, { withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const candidate = this._contained(this.stagingDir, entry.name);
      fs.unlinkSync(candidate);
      removed += 1;
    }
    return removed;
  }

  cleanupUnreferencedStoredFiles(referencedFilenames) {
    this.initialize();
    const referenced = new Set(referencedFilenames || []);
    let removed = 0;
    for (const entry of fs.readdirSync(this.rootDir, { withFileTypes: true })) {
      if (!entry.isFile() || !STORED_FILENAME_PATTERN.test(entry.name)) continue;
      if (referenced.has(entry.name)) continue;
      fs.unlinkSync(this.resolveStoredFile(entry.name));
      removed += 1;
    }
    return removed;
  }

  storageBytes() {
    this.initialize();
    let total = 0;
    for (const entry of fs.readdirSync(this.rootDir, { withFileTypes: true })) {
      if (!entry.isFile() || !STORED_FILENAME_PATTERN.test(entry.name)) continue;
      total += fs.statSync(this.resolveStoredFile(entry.name)).size;
    }
    return total;
  }

  availableBytes() {
    this.initialize();
    try {
      const stats = fs.statfsSync(this.rootDir);
      const available = Number(stats.bavail) * Number(stats.bsize);
      return Number.isFinite(available) && available >= 0 ? available : null;
    } catch (_err) {
      return null;
    }
  }

  stagingOutputTemplate(jobId) {
    const safeJobId = String(jobId).replace(/[^a-zA-Z0-9_-]/g, "");
    if (!safeJobId) throw new Error("Invalid catalog job id");
    return this._contained(this.stagingDir, `${safeJobId}.%(ext)s`);
  }

  stagingMp3Path(jobId) {
    const safeJobId = String(jobId).replace(/[^a-zA-Z0-9_-]/g, "");
    if (!safeJobId) throw new Error("Invalid catalog job id");
    return this._contained(this.stagingDir, `${safeJobId}.mp3`);
  }

  async publish(stagingPath) {
    const safeStaging = this._contained(this.stagingDir, path.basename(stagingPath));
    const digest = await hashFile(safeStaging);
    const filename = `${digest}.mp3`;
    const destination = this.resolveStoredFile(filename);
    let created = false;
    if (fs.existsSync(destination)) {
      await fs.promises.unlink(safeStaging).catch((err) => {
        if (err.code !== "ENOENT") throw err;
      });
    } else {
      await fs.promises.rename(safeStaging, destination);
      created = true;
    }
    const stat = await fs.promises.stat(destination);
    return { filename, sizeBytes: stat.size, created };
  }

  async removeStoredFile(filename) {
    const candidate = this.resolveStoredFile(filename);
    await fs.promises.unlink(candidate).catch((err) => {
      if (err.code !== "ENOENT") throw err;
    });
  }

  resolveStoredFile(filename) {
    if (!STORED_FILENAME_PATTERN.test(String(filename))) {
      throw new Error("Invalid catalog filename");
    }
    return this._contained(this.rootDir, filename);
  }

  async removeStaging(jobId) {
    const candidate = this.stagingMp3Path(jobId);
    await fs.promises.unlink(candidate).catch((err) => {
      if (err.code !== "ENOENT") throw err;
    });
  }

  _contained(root, child) {
    const resolvedRoot = path.resolve(root);
    const candidate = path.resolve(resolvedRoot, child);
    const relative = path.relative(resolvedRoot, candidate);
    if (!relative || relative.startsWith(`..${path.sep}`) || relative === ".." || path.isAbsolute(relative)) {
      if (candidate === resolvedRoot) throw new Error("Storage root is not a file");
      throw new Error("Catalog path escaped its storage root");
    }
    return candidate;
  }
}

function hashFile(filename) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash("sha256");
    const input = fs.createReadStream(filename);
    input.on("error", reject);
    input.on("data", (chunk) => hash.update(chunk));
    input.on("end", () => resolve(hash.digest("hex")));
  });
}

module.exports = { CatalogStorage, STORED_FILENAME_PATTERN, assertSeparateRoots, hashFile };

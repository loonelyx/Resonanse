const fs = require("fs");
const path = require("path");

const projectRoot = path.resolve(__dirname, "..", "..");

function readJson(relativePath) {
  const absolutePath = path.join(projectRoot, relativePath);
  return JSON.parse(fs.readFileSync(absolutePath, "utf8"));
}

function requireText(record, key, failures) {
  if (!String(record[key] || "").trim()) failures.push(`missing ${key}`);
}

function requireHttps(record, key, failures) {
  try {
    const url = new URL(String(record[key] || ""));
    if (url.protocol !== "https:") failures.push(`${key} must use HTTPS`);
  } catch (_error) {
    failures.push(`${key} must be a valid HTTPS URL`);
  }
}

function enabled(value) {
  return String(value || "").toLowerCase() === "true";
}

function validateOwnerRisk(record, { catalogRequested }, failures) {
  if (record.status !== "ACCEPTED_BY_OWNER") {
    failures.push("owner risk acceptance is not ACCEPTED_BY_OWNER");
  }
  for (const key of [
    "acceptedAt",
    "acceptedByRole",
    "reviewReference",
    "distribution",
  ]) requireText(record, key, failures);
  if (record.governanceApprovalWaived !== true) {
    failures.push("owner risk record does not waive governance approval");
  }
  if (!catalogRequested) return;
  for (const key of [
    "catalogReleaseEnabled",
    "soundCloudPublicWebEnabled",
    "ytDlpFallbackEnabled",
    "downloadEnabled",
    "persistentStorageEnabled",
    "transcodingEnabled",
    "externalFfmpegBuildReviewWaived",
  ]) {
    if (record[key] !== true) failures.push(`owner risk record must enable ${key}`);
  }
}

function main() {
  const governance = readJson("docs/release/GOVERNANCE_APPROVAL.json");
  const content = readJson("docs/release/CONTENT_LEGAL_APPROVAL.json");
  const ownerRisk = readJson("docs/release/OWNER_RISK_ACCEPTANCE.json");
  const failures = [];
  const ownerRiskMode =
    String(process.env.RESONANSE_RELEASE_RISK_MODE || "").toLowerCase() ===
    "owner_accepted";
  const catalogRequested = enabled(
    process.env.RESONANSE_CATALOG_RELEASE_ENABLED,
  );

  if (ownerRiskMode) {
    validateOwnerRisk(ownerRisk, { catalogRequested }, failures);
  } else {
    if (governance.status !== "APPROVED") {
      failures.push("governance approval is not APPROVED");
    }
    for (const key of [
      "policyVersion",
      "operatorLegalName",
      "applicableLaw",
      "moderationOwner",
      "approvedBy",
      "approvedAt",
      "reviewReference",
      "privacySha256",
      "termsSha256",
    ]) requireText(governance, key, failures);
    requireHttps(governance, "operatorContact", failures);
    requireHttps(governance, "privacyUrl", failures);
    requireHttps(governance, "termsUrl", failures);
    for (const key of ["privacySha256", "termsSha256"]) {
      if (!/^[a-f0-9]{64}$/i.test(String(governance[key] || ""))) {
        failures.push(`${key} must be a SHA-256 hex digest`);
      }
    }

    if (catalogRequested) {
      if (
        content.status !== "APPROVED" ||
        content.catalogReleaseEnabled !== true
      ) {
        failures.push(
          "catalog release requested without APPROVED content record",
        );
      }
      for (const key of ["approvedBy", "approvedAt", "reviewReference"]) {
        requireText(content, key, failures);
      }
      if (content.soundCloudOfficialApiApproved !== true) {
        failures.push("official SoundCloud API scope is not approved");
      }
      if (content.externalFfmpegBuildReviewed !== true) {
        failures.push("external FFmpeg build is not reviewed");
      }
    }
  }

  if (failures.length > 0) {
    console.error("Release gate failed:");
    for (const failure of [...new Set(failures)]) console.error(`- ${failure}`);
    process.exitCode = 1;
    return;
  }
  if (ownerRiskMode) {
    console.warn(
      `Release gate passed with OWNER-ACCEPTED RISK: reference=${ownerRisk.reviewReference} catalog=${catalogRequested}`,
    );
    return;
  }
  console.log(`Release gate passed: policy=${governance.policyVersion} catalog=${catalogRequested}`);
}

main();

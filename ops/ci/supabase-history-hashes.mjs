#!/usr/bin/env node
/** Compare hosted migration statement hashes with local files using CLI v3.7.0's splitter. */

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { splitAndTrim } from "./vendor/supabase-cli-3.7.0/sql-split.ts";

const [historyPath, migrationsDir = "supabase/migrations", reportPath] = process.argv.slice(2);
if (!historyPath) {
  console.error("::error::Usage: supabase-history-hashes.mjs HISTORY.csv [MIGRATIONS_DIR] [REPORT.json]");
  process.exit(2);
}

const localByVersion = new Map();
for (const name of fs.readdirSync(migrationsDir)) {
  const match = /^([0-9]+)_.*\.sql$/.exec(name);
  if (!match) continue;
  const versions = localByVersion.get(match[1]) ?? [];
  versions.push(name);
  localByVersion.set(match[1], versions);
}

const mismatches = [];
const missing = [];
const ambiguous = [];
const matched = [];
const lines = fs.readFileSync(historyPath, "utf8").split(/\r?\n/u).filter(Boolean);
if (lines.shift()?.trim() !== "version,statements_md5") {
  console.error("::error::Unexpected hosted history CSV header.");
  process.exit(1);
}

for (const line of lines) {
  const match = /^([0-9]+),([0-9a-f]{32})$/.exec(line);
  if (!match) {
    console.error("::error::Unexpected hosted history CSV row; manual review required.");
    process.exit(1);
  }
  const [, version, hostedHash] = match;
  const names = localByVersion.get(version) ?? [];
  if (names.length === 0) {
    missing.push(version);
    continue;
  }
  if (names.length !== 1) {
    ambiguous.push(version);
    continue;
  }
  const content = fs.readFileSync(path.join(migrationsDir, names[0]), "utf8");
  const withoutBom = content.charCodeAt(0) === 0xfeff ? content.slice(1) : content;
  const firstNewline = withoutBom.indexOf("\n");
  const rawFirstLine = firstNewline < 0 ? withoutBom : withoutBom.slice(0, firstNewline);
  const firstLine = rawFirstLine.endsWith("\r") ? rawFirstLine.slice(0, -1) : rawFirstLine;
  const statements = splitAndTrim(
    firstLine === "-- pg-delta: transaction=false" ? withoutBom : content,
  );
  const localHash = crypto.createHash("md5").update(statements.join("\n"), "utf8").digest("hex");
  if (localHash === hostedHash) matched.push(version);
  else mismatches.push(version);
}

const report = { matched, mismatches, missing, ambiguous };
if (reportPath) fs.writeFileSync(reportPath, JSON.stringify(report, null, 2) + "\n");
if (mismatches.length || missing.length || ambiguous.length) {
  const details = [
    mismatches.length ? `changed statements: ${mismatches.join(", ")}` : "",
    missing.length ? `missing local files: ${missing.join(", ")}` : "",
    ambiguous.length ? `ambiguous local files: ${ambiguous.join(", ")}` : "",
  ].filter(Boolean).join("; ");
  console.error(`::error::Hosted/local applied migration hash mismatch (${details}). No apply is allowed.`);
  process.exit(1);
}
console.log(`::notice::Hosted/local statement hashes match for ${matched.length} applied migration(s).`);

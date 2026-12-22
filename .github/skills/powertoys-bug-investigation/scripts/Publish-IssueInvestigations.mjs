import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync, mkdirSync, openSync, closeSync, unlinkSync, renameSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { resolve, join } from "node:path";
import { isDeepStrictEqual } from "node:util";
import { fileURLToPath } from "node:url";
import { validInvestigation, validInvestigationNumbers, readIssueSnapshot } from "./issue-investigation.mjs";

const [dashboard, candidate, csv, validateOnly] = process.argv.slice(2);
const numbers = csv?.split(",").map(Number);
if (!validInvestigationNumbers(numbers) || !numbers.length) throw new Error("Explicit unique positive issue numbers required");
execFileSync("pwsh", ["-NoProfile", "-File", fileURLToPath(new URL(
  "../../powertoys-dashboard-update/scripts/Assert-CanonicalDashboardTarget.ps1", import.meta.url)),
  "-Dashboard", resolve(dashboard)], { encoding: "utf8" });
const data = resolve(dashboard, "data"), input = resolve(candidate);
if (input.toLowerCase() === data.toLowerCase()) throw new Error("Candidates must be separate from canonical data");
const baseline = new Map(), outputs = new Map(), written = [];
const read = file => {
  const bytes = existsSync(file) ? readFileSync(file) : null;
  baseline.set(file, bytes);
  return bytes?.toString("utf8").replace(/^\uFEFF/, "");
};
const indexPath = join(data, "index.json"), jsPath = join(data, "index.js");
const index = JSON.parse(read(indexPath)), js = read(jsPath);
const match = js?.match(/^\s*window\.BOARD_INDEX\s*=\s*([\s\S]*);\s*$/);
if (!match || !isDeepStrictEqual(index, JSON.parse(match[1]))) throw new Error("Canonical JSON/JS indexes disagree");
if (!Array.isArray(index.items) || !Array.isArray(index.artifact_numbers)) throw new Error("Canonical inventory required");
const manifest = index.investigation_numbers ?? [];
if (!validInvestigationNumbers(manifest) ||
  (Object.hasOwn(index, "investigation_numbers") && index.counts?.investigations !== manifest.length)) {
  throw new Error("Existing investigation manifest is invalid");
}
for (const number of manifest) {
  if (!index.items.some(row => row.number === number && row.kind === "issue" && row.issue_type === "bug") ||
    !validInvestigation(JSON.parse(read(join(data, "issue-investigations", `${number}.json`))), number)) {
    throw new Error(`Existing investigation ${number} is invalid`);
  }
}
const github = endpoint => JSON.parse(execFileSync("gh", ["api", endpoint], { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 }));
for (const number of numbers) {
  const rows = index.items.filter(row => row.number === number);
  if (rows.length !== 1 || rows[0].kind !== "issue" || rows[0].issue_type !== "bug") {
    throw new Error(`Issue ${number} requires one existing bug inventory row`);
  }
  const text = readFileSync(join(input, "issue-investigations", `${number}.json`), "utf8");
  execFileSync("pwsh", ["-NoProfile", "-File",
    fileURLToPath(new URL("./Test-IssueInvestigation.ps1", import.meta.url)),
    "-Path", join(input, "issue-investigations", `${number}.json`)], { encoding: "utf8" });
  const value = JSON.parse(text);
  if (!validInvestigation(value, number)) throw new Error(`Invalid investigation ${number}`);
  const live = await readIssueSnapshot(number, github);
  if (live.issue.state !== "open" || live.fingerprint !== value.coverage.fingerprint) {
    throw new Error(`Investigation ${number} is not current; reassess before publication`);
  }
  const target = join(data, "issue-investigations", `${number}.json`);
  const oldText = read(target);
  if (oldText) {
    const old = JSON.parse(oldText);
    if (!isDeepStrictEqual(old, value) &&
      (value.previous_revision !== old.revision || value.revision !== old.revision + 1)) {
      throw new Error(`Investigation ${number} must extend the current revision`);
    }
  } else if (value.revision !== 1 || value.previous_revision !== null) throw new Error("Initial revision must be 1");
  outputs.set(target, Buffer.from(text));
  rows[0].investigation_revision = value.revision;
  rows[0].investigation_action_count = value.actions.length;
  if (!manifest.includes(number)) manifest.push(number);
}
index.investigation_numbers = manifest.sort((a, b) => a - b);
index.counts.investigations = manifest.length;
const json = JSON.stringify(index, null, 2) + "\n";
outputs.set(indexPath, Buffer.from(json));
outputs.set(jsPath, Buffer.from(`window.BOARD_INDEX = ${json.trimEnd()};\n`));
let lock;
const lockPath = resolve(dashboard, ".scoped-generation.lock");
try {
  lock = openSync(lockPath, "wx");
  for (const [file, bytes] of baseline) {
    const current = existsSync(file) ? readFileSync(file) : null;
    if (!isDeepStrictEqual(current, bytes)) throw new Error("Publication baseline changed; retry");
  }
  if (validateOnly !== "True") {
    for (const [file, bytes] of outputs) {
      if (isDeepStrictEqual(bytes, baseline.get(file))) continue;
      mkdirSync(resolve(file, ".."), { recursive: true });
      const stage = `${file}.investigation-${randomUUID()}`;
      let staged = false;
      try {
        writeFileSync(stage, bytes, { flag: "wx" });
        staged = true;
        written.push(file);
        renameSync(stage, file);
      } finally { if (staged && existsSync(stage)) unlinkSync(stage); }
    }
  }
  console.log(JSON.stringify({ numbers, validated_only: validateOnly === "True", changed_files: written }, null, 2));
} catch (error) {
  for (const file of written.reverse()) {
    if (isDeepStrictEqual(existsSync(file) ? readFileSync(file) : null, baseline.get(file))) continue;
    if (!isDeepStrictEqual(readFileSync(file), outputs.get(file))) throw new Error(`Concurrent edit at ${file}; rollback stopped`);
    if (baseline.get(file) === null) unlinkSync(file); else writeFileSync(file, baseline.get(file));
  }
  throw error;
} finally {
  if (lock !== undefined) { closeSync(lock); unlinkSync(lockPath); }
}

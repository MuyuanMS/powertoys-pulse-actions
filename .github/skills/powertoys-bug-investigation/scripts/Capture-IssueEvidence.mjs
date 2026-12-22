import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { investigationDelta, readIssueSnapshot } from "./issue-investigation.mjs";

const [numberText, output, previousFile, artifactFile] = process.argv.slice(2);
const number = Number(numberText);
if (!Number.isSafeInteger(number) || number < 1 || !output) {
  throw new Error("Usage: Capture-IssueEvidence.mjs <issue number> <private output folder> [previous snapshot] [previous artifact]");
}
const read = endpoint => JSON.parse(execFileSync("gh", ["api", endpoint], {
  encoding: "utf8", maxBuffer: 32 * 1024 * 1024,
}));
const result = await readIssueSnapshot(number, read);
const parse = file => file ? JSON.parse(readFileSync(file, "utf8").replace(/^\uFEFF/, "")) : null;
const previous = parse(previousFile);
const delta = investigationDelta(previous?.snapshot ?? previous, result.snapshot, parse(artifactFile));
mkdirSync(output, { recursive: true });
writeFileSync(join(output, `${number}-snapshot.json`), JSON.stringify(result, null, 2) + "\n");
writeFileSync(join(output, `${number}-delta.json`), JSON.stringify(delta, null, 2) + "\n");
console.log(JSON.stringify({ number, fingerprint: result.fingerprint, delta,
  snapshot: join(output, `${number}-snapshot.json`) }, null, 2));

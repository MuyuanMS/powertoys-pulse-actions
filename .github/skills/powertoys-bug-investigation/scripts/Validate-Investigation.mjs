import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { validInvestigation, readIssueSnapshot } from "./issue-investigation.mjs";
const args = process.argv.slice(2), live = args.includes("--live");
for (const file of args.filter(arg => arg !== "--live")) {
  const value = JSON.parse(readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
  if (!validInvestigation(value, value.number)) throw new Error(`Invalid issue investigation: ${file}`);
  if (live) {
    const snapshot = await readIssueSnapshot(value.number, endpoint => JSON.parse(execFileSync("gh", ["api", endpoint], {
      encoding: "utf8", maxBuffer: 32 * 1024 * 1024,
    })));
    if (snapshot.fingerprint !== value.coverage.fingerprint) throw new Error("Semantic upstream activity needs reassessment");
  }
  console.log(`Validated investigation ${value.number} revision ${value.revision}`);
}

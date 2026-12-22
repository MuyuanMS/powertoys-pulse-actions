import { readFileSync } from "node:fs";
import { composePreview } from "./bug-update.mjs";

try {
  const [file, selections, ...flags] = process.argv.slice(2);
  if (!file || !selections || flags.some(flag =>
    !["--commit-to-fix", "--confirm-duplicate"].includes(flag))) {
    throw new Error("Usage: preview.mjs <bundle> <JSON selected IDs> [--commit-to-fix] [--confirm-duplicate]");
  }
  const bundle = JSON.parse(readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
  console.log(JSON.stringify(composePreview(bundle, JSON.parse(selections), {
    commitToFix: flags.includes("--commit-to-fix"),
    confirmDuplicate: flags.includes("--confirm-duplicate"),
  }), null, 2));
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

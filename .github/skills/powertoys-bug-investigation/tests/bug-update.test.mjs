import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  assertSnapshotUnchanged, composePreview, simulateAfterMetadata, validateBundle,
} from "../scripts/bug-update.mjs";

const skill = fileURLToPath(new URL("../", import.meta.url));
const load = number => JSON.parse(readFileSync(new URL(`../examples/${number}.json`, import.meta.url), "utf8"));
const keyboard = () => load(52976);
const light = () => load(53004);
const clone = value => structuredClone(value);
const titleSelection = ["share-findings", "ask-mapping", "rename-title"];

test("all four real examples compose the recommended combination without writes", () => {
  for (const number of [52886, 53004, 52976, 53007]) {
    const bundle = load(number);
    const before = JSON.stringify(bundle);
    const preview = composePreview(bundle, bundle.actions.filter(a => a.recommended).map(a => a.id));
    assert.equal(preview.execution_allowed, false);
    assert.equal(JSON.stringify(bundle), before);
    assert.doesNotMatch(preview.public_comment ?? "", /C:\\|github_pat_|ghp_/);
  }
});

test("recommendation does not imply selection, a public comment, metadata or local execution", () => {
  const preview = composePreview(keyboard());
  assert.equal(preview.public_comment, null);
  assert.deepEqual(preview.proposed_metadata, []);
  assert.deepEqual(preview.local_prompts, []);
});

test("selected findings, questions and title form one prospective comment", () => {
  const preview = composePreview(keyboard(), titleSelection);
  assert.match(preview.public_comment, /related Keyboard Manager report/);
  assert.match(preview.public_comment, /What exact shortcut/);
  assert.match(preview.public_comment, /propose updating the title/);
  assert.doesNotMatch(preview.public_comment, /I also changed/);
  assert.equal(preview.proposed_metadata.length, 1);
});

test("unchecking title removes both proposed effect and title sentence", () => {
  const preview = composePreview(keyboard(), ["share-findings", "ask-mapping"]);
  assert.match(preview.public_comment, /What exact shortcut/);
  assert.doesNotMatch(preview.public_comment, /title to/);
  assert.deepEqual(preview.proposed_metadata, []);
});

test("questions need not select investigation text and metadata-only need not post", () => {
  const questions = composePreview(keyboard(), ["ask-mapping"]);
  assert.match(questions.public_comment, /What exact shortcut/);
  assert.doesNotMatch(questions.public_comment, /I found a related/);
  const metadata = composePreview(keyboard(), ["rename-title"]);
  assert.equal(metadata.public_comment, null);
  assert.equal(metadata.proposed_metadata.length, 1);
});

test("successful simulated rename adds acknowledgment; failed/missing outcome never claims success", () => {
  const bundle = keyboard();
  const success = simulateAfterMetadata(bundle, titleSelection, { "rename-title": "succeeded" });
  assert.equal(success.simulation, true);
  assert.equal(success.execution_allowed, false);
  assert.match(success.public_comment, /I also changed the title/);
  for (const outcomes of [{}, { "rename-title": "failed" }, { "rename-title": "not_started" }]) {
    const result = simulateAfterMetadata(bundle, titleSelection, outcomes);
    assert.doesNotMatch(result.public_comment, /I also changed|propose updating/);
    assert.match(result.public_comment, /What exact shortcut/);
  }
});

test("simulated outcomes cannot claim an unchecked metadata effect", () => {
  assert.throws(() => simulateAfterMetadata(keyboard(), ["share-findings"],
    { "rename-title": "succeeded" }), /unselected/);
});

test("fix prompt alone stays local and does not promise work", () => {
  const result = composePreview(light(), ["local-fix"]);
  assert.equal(result.public_comment, null);
  assert.equal(result.local_prompts.length, 1);
  assert.match(result.local_prompts[0].prompt, /Root cause is NOT established/);
  assert.match(result.local_prompts[0].prompt, /Do not post, assign/);
});

test("fix announcement requires both dependency and explicit operator commitment", () => {
  assert.throws(() => composePreview(light(), ["announce-fix"]), /missing dependency/);
  assert.throws(() => composePreview(light(), ["local-fix", "announce-fix"]), /commitment/);
  const preview = composePreview(light(), ["local-fix", "announce-fix"], { commitToFix: true });
  assert.equal(preview.public_comment, "I'll try to draft a fix.");
  assert.doesNotMatch(preview.public_comment, /Investigate and/);
});

test("existing maintainer request results in no duplicate question or comment", () => {
  const bundle = load(53007);
  const preview = composePreview(bundle);
  assert.equal(preview.public_comment, null);
  assert.match(preview.waiting_on, /7899908258/);
  bundle.actions.push({
    ...clone(keyboard().actions[1]), evidence_ids: ["report"],
    payload: { gap_ids: ["existing-request"] },
  });
  assert.throws(() => validateBundle(bundle), /already outstanding/);
});

test("possible/related duplicates cannot offer closure", () => {
  const bundle = keyboard();
  bundle.actions.push({
    ...clone(bundle.actions[0]), id: "close-it", type: "close_duplicate",
    payload: { target_url: bundle.investigation.duplicates[0].url },
  });
  assert.throws(() => composePreview(bundle, ["close-it"], { confirmDuplicate: true }), /not confirmed/);
});

function syntheticConfirmedDuplicate() {
  const bundle = keyboard();
  bundle.investigation.duplicates[0].relation = "confirmed";
  bundle.actions.push({
    ...clone(bundle.actions[0]), id: "close-it", type: "close_duplicate",
    payload: { target_url: bundle.investigation.duplicates[0].url },
  });
  return bundle;
}

test("synthetic confirmed-duplicate fixture still needs confirmation and conflicts with asking", () => {
  const bundle = syntheticConfirmedDuplicate();
  assert.throws(() => composePreview(bundle, ["close-it"]), /confirmation/);
  assert.throws(() => composePreview(bundle, ["close-it", "ask-mapping"],
    { confirmDuplicate: true }), /conflicts/);
  const result = composePreview(bundle, ["close-it"], { confirmDuplicate: true });
  assert.match(result.public_comment, /propose closing/);
  assert.doesNotMatch(result.public_comment, /I closed/);
});

test("unknown selections, duplicate IDs and unsupported capabilities fail closed", () => {
  assert.throws(() => composePreview(keyboard(), ["post-everything"]), /unknown reference/);
  assert.throws(() => composePreview(keyboard(), ["ask-mapping", "ask-mapping"]), /unique/);
  const bundle = keyboard();
  bundle.actions[0].type = "trigger_ci";
  assert.throws(() => validateBundle(bundle), /Unknown capability/);
  const duplicate = keyboard();
  duplicate.actions.push(clone(duplicate.actions[0]));
  assert.throws(() => validateBundle(duplicate), /duplicate ID/);
});

test("unknown evidence or question/finding references fail", () => {
  const brokenEvidence = keyboard();
  brokenEvidence.actions[0].evidence_ids = ["unknown"];
  assert.throws(() => validateBundle(brokenEvidence), /unknown reference/);
  const brokenFinding = keyboard();
  brokenFinding.actions[0].payload.finding_ids = ["unknown"];
  assert.throws(() => validateBundle(brokenFinding), /unknown reference/);
  const brokenGap = keyboard();
  brokenGap.actions[1].payload.gap_ids = ["unknown"];
  assert.throws(() => validateBundle(brokenGap), /unknown reference/);
});

test("findings with no novel value or no public-safe wording are not postable", () => {
  const repeated = keyboard();
  repeated.investigation.findings[0].new_to_reporter = false;
  assert.throws(() => validateBundle(repeated), /no new/);
  const privateOnly = keyboard();
  delete privateOnly.investigation.findings[0].public_text;
  assert.throws(() => validateBundle(privateOnly), /public-safe/);
});

test("partial atomic group is blocked without silently selecting the missing member", () => {
  const bundle = keyboard();
  bundle.actions[0].atomic_group = "together";
  bundle.actions[1].atomic_group = "together";
  assert.throws(() => composePreview(bundle, ["share-findings"]), /partial atomic/);
  assert.doesNotThrow(() => composePreview(bundle, ["share-findings", "ask-mapping"]));
});

test("declared conflicts and cyclic dependencies are blocked", () => {
  const conflicting = keyboard();
  conflicting.actions[0].conflicts = ["rename-title"];
  assert.throws(() => composePreview(conflicting, titleSelection), /conflicting/);
  const cyclic = keyboard();
  cyclic.actions[0].requires = ["ask-mapping"];
  cyclic.actions[1].requires = ["share-findings"];
  assert.throws(() => validateBundle(cyclic), /Cyclic/);
});

test("features, foreign issue identities, closed issues and incomplete evidence are held", () => {
  const feature = keyboard();
  feature.issue.classification = "feature";
  assert.throws(() => composePreview(feature, ["share-findings"]), /Bugs only/);
  const mislabeled = keyboard();
  mislabeled.issue.labels.push("Issue-Feature");
  assert.throws(() => composePreview(mislabeled), /labels conflict/);
  const foreign = keyboard();
  foreign.issue.number = 1;
  assert.throws(() => composePreview(foreign), /identity mismatch/);
  const closed = keyboard();
  closed.issue.state = "closed";
  assert.throws(() => composePreview(closed, ["share-findings"]), /no longer open/);
  for (const key of ["comments_complete", "timeline_complete"]) {
    const partial = keyboard();
    partial.coverage[key] = false;
    assert.throws(() => composePreview(partial, ["share-findings"]), /Incomplete/);
  }
});

test("title and label preconditions reject stale or unverified proposals", () => {
  const staleTitle = keyboard();
  staleTitle.issue.title = "An edited title";
  assert.throws(() => validateBundle(staleTitle), /title precondition/);
  const unverified = light();
  unverified.actions.find(a => a.type === "add_labels").payload.verified_existing = false;
  assert.throws(() => validateBundle(unverified), /not verified/);
  const existing = light();
  existing.issue.labels.push("Product-LightSwitch");
  assert.throws(() => validateBundle(existing), /label precondition/);
});

test("snapshot freshness detects edited comments even when source timestamp and count are unchanged", () => {
  const original = keyboard();
  assert.doesNotThrow(() => assertSnapshotUnchanged(original, clone(original)));
  const edited = clone(original);
  edited.coverage.snapshot_sha256.comments = "0".repeat(64);
  assert.throws(() => assertSnapshotUnchanged(original, edited), /comments snapshot changed/);
  const timeline = clone(original);
  timeline.coverage.snapshot_sha256.timeline = "0".repeat(64);
  assert.throws(() => assertSnapshotUnchanged(original, timeline), /timeline snapshot changed/);
});

test("schema validation and comma-separated selections work through the public PowerShell entry", () => {
  const result = execFileSync("pwsh", [
    "-NoProfile", "-File", `${skill}scripts\\Preview-BugUpdate.ps1`,
    "-Bundle", `${skill}examples\\52976.json`, "-Select", "share-findings,ask-mapping,rename-title",
  ], { encoding: "utf8" });
  const preview = JSON.parse(result);
  assert.deepEqual(preview.selected, titleSelection);
  assert.equal(preview.execution_allowed, false);
});

test("public entry rejects unknown selection without producing any preview", () => {
  const result = spawnSync("pwsh", [
    "-NoProfile", "-File", `${skill}scripts\\Preview-BugUpdate.ps1`,
    "-Bundle", `${skill}examples\\52976.json`, "-Select", "publish",
  ], { encoding: "utf8" });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /unknown reference/);
  assert.equal(result.stdout.trim(), "");
});

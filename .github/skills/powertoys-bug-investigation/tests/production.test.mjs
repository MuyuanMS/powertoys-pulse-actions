import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  validInvestigation, normalizeSnapshot, fingerprint, readIssueSnapshot, investigationDelta,
  completedComment, toggleIssueSelection,
} from "../scripts/issue-investigation.mjs";
import { executeIssuePlan, reconcileIssuePlan } from "../scripts/issue-execution.mjs";

function fixture() {
  const value = JSON.parse(readFileSync(new URL("../examples/52976.json", import.meta.url), "utf8"));
  delete value.prototype;
  Object.assign(value, { schema: "powertoys-issue-investigation-v1", kind: "issue_investigation", schema_version: 1,
    number: 52976, revision: 1, previous_revision: null, generated_at: "2026-12-22T00:00:00Z", changes: { summary: "First revision" } });
  value.coverage.fingerprint = "a".repeat(64);
  for (const evidence of value.evidence) evidence.locator = { location: evidence.url };
  for (const finding of value.investigation.findings) Object.assign(finding, {
    status: "qualified", supports: "A useful distinction", limitations: "Not proof of identical defect",
  });
  for (const gap of value.investigation.gaps) gap.status = "unanswered";
  return value;
}

async function server() {
  const bundle = fixture();
  const issue = { number: bundle.number, title: bundle.issue.title, body: "Report", state: "open",
    labels: bundle.issue.labels.map(name => ({ name })), assignees: [], comments: 0, updated_at: "2026-12-22T00:00:00Z" };
  const comments = [], timeline = [], writes = [], reads = [];
  let saved = null, failComment = false, uncertain = false;
  async function read(endpoint) {
    reads.push(endpoint);
    if (endpoint === "/repos/microsoft/PowerToys") return { permissions: { triage: true } };
    if (endpoint.includes("/comments?")) return structuredClone(comments);
    if (endpoint.includes("/timeline?")) return structuredClone(timeline);
    return structuredClone(issue);
  }
  async function write(method, endpoint, payload) {
    writes.push({ method, endpoint, payload });
    if (method === "PATCH") { Object.assign(issue, payload); return structuredClone(issue); }
    if (endpoint.endsWith("/comments")) {
      if (failComment) { failComment = false; throw Object.assign(new Error("denied"), { definiteFailure: true }); }
      const comment = { id: 100 + comments.length, user: { login: "operator" },
        body: payload.body, updated_at: "2026-12-22T01:00:00Z" };
      comments.push(comment); issue.comments++;
      if (uncertain) { uncertain = false; throw new Error("network timeout"); }
      return comment;
    }
    throw new Error("Unexpected write");
  }
  const persist = receipt => { saved = structuredClone(receipt); };
  bundle.coverage.fingerprint = (await readIssueSnapshot(bundle.number, read)).fingerprint;
  const selected = ["share-findings", "ask-mapping", "rename-title"];
  return { bundle, issue, comments, timeline, writes, reads, selected, read, write, persist,
    config: () => ({ read, write, persist, username: "operator", body: completedComment(bundle, selected), previous: saved }),
    saved: () => saved, failComment: () => { failComment = true; }, uncertain: () => { uncertain = true; } };
}

test("production identity, lifecycle, evidence locators and full coverage fail closed", () => {
  assert.equal(validInvestigation(fixture(), 52976), true);
  for (const mutate of [
    b => { b.revision = 2; }, b => { b.prototype = true; }, b => { b.number = 4; },
    b => { b.coverage.comments_complete = false; }, b => { b.investigation.gaps[0].status = "answered"; },
    b => { b.investigation.findings[0].status = "withdrawn"; },
    b => { b.evidence.forEach(e => delete e.locator); }, b => { b.issue.labels.push("Issue-Feature"); },
    b => { b.plan.rationale = String.raw`Read C:\Users\private\log.txt`; },
  ]) {
    const value = fixture(); mutate(value);
    assert.equal(validInvestigation(value, 52976), false);
  }
});

test("readable findings keep the technical explanation before the plain-English takeaway", () => {
  const bundle = fixture(), finding = bundle.investigation.findings[0];
  const oldText = finding.public_text;
  assert.equal(completedComment(bundle, ["share-findings"]), oldText);
  bundle.investigation.plain_language_summary = "An app that is already open may behave differently from a closed app.";
  finding.title = "Check whether the app is already open";
  finding.plain_language = "This is a useful comparison, not proof that the two reports have the same cause.";
  assert.equal(validInvestigation(bundle, bundle.number), true);
  assert.equal(completedComment(bundle, ["share-findings"]),
    `**${finding.title}**\n\n${oldText}\n\n**In plain language:** ${finding.plain_language}`);
  assert.equal(completedComment(bundle, []), null);
});

test("optional readable fields reject malformed text without invalidating older artifacts", () => {
  assert.equal(validInvestigation(fixture(), 52976), true);
  for (const [field, values] of [
    ["title", [" ", 4, "x".repeat(121), "first\nsecond"]],
    ["plain_language", [" ", {}, "x".repeat(701)]],
    ["plain_language_summary", [" ", false, "x".repeat(601)]],
  ]) for (const value of values) {
    const bundle = fixture();
    const target = field === "plain_language_summary" ? bundle.investigation : bundle.investigation.findings[0];
    target[field] = value;
    assert.equal(validInvestigation(bundle, 52976), false, field);
  }
});

test("semantic delta detects edits, deletes and new comments but ignores reactions", () => {
  const issue = { number: 5, title: "x", body: "a", state: "open", labels: [], assignees: [] };
  const comment = { id: 1, body: "old", updated_at: "2026-12-01", user: { login: "a" } };
  const before = normalizeSnapshot(issue, [comment, { ...comment, id: 2 }], []);
  const after = normalizeSnapshot({ ...issue, reactions: { "+1": 10 } },
    [{ ...comment, body: "edited" }, { ...comment, id: 3 }], []);
  const delta = investigationDelta(before, after);
  assert.deepEqual(delta.edited_comments, [1]);
  assert.deepEqual(delta.deleted_comments, [2]);
  assert.deepEqual(delta.added_comments, [3]);
  assert.equal(investigationDelta(before, normalizeSnapshot({ ...issue, reactions: {} }, [comment, { ...comment, id: 2 }], [])).mode, "unchanged");
});

test("dependency-aware delta retains unaffected findings without claiming recertification", () => {
  const before = { title: "x", body: "a", state: "open", labels: [], assignees: [], timeline: [], comments: [] };
  const after = { ...before, comments: [{ id: 1, body: "new" }] };
  const bundle = { evidence: [{ id: "e", source_key: "comment:1" }], investigation: {
    findings: [{ id: "affected", evidence_ids: ["e"] }, { id: "retained", evidence_ids: ["pinned"] }],
  } };
  const delta = investigationDelta(before, after, bundle);
  assert.deepEqual(delta.affected_findings, ["affected"]);
  assert.deepEqual(delta.retained_findings, ["retained"]);
  assert.deepEqual(investigationDelta(before, { ...after, body: "changed" }, bundle).affected_findings, ["affected", "retained"]);
});

test("capture reads every page and rejects a changing or inconsistent discussion", async () => {
  const requests = [];
  const issue = { number: 3, title: "x", body: "", state: "open", comments: 101, updated_at: "now" };
  const result = await readIssueSnapshot(3, async endpoint => {
    requests.push(endpoint);
    if (endpoint.includes("/comments?")) {
      const page = Number(new URL(`https://api.github.com${endpoint}`).searchParams.get("page"));
      return Array.from({ length: page === 1 ? 100 : 1 }, (_, index) => ({ id: (page - 1) * 100 + index + 1, body: "x" }));
    }
    if (endpoint.includes("/timeline?")) return [];
    return issue;
  });
  assert.equal(result.comments.length, 101);
  assert.ok(requests.some(endpoint => endpoint.endsWith("page=2")));
  let reads = 0;
  await assert.rejects(readIssueSnapshot(3, async endpoint => {
    if (endpoint.includes("?")) return [];
    return { ...issue, comments: 0, updated_at: String(++reads) };
  }), /changed/);
});

test("selection preserves atomic peers and prerequisites in both directions", () => {
  const bundle = fixture();
  bundle.actions[0].atomic_group = "together";
  bundle.actions[1].atomic_group = "together";
  bundle.actions[2].requires = [bundle.actions[1].id];
  const selected = toggleIssueSelection(bundle, [], bundle.actions[2].id, true);
  assert.equal(selected.length, 3);
  assert.deepEqual(toggleIssueSelection(bundle, selected, bundle.actions[0].id, false), []);
});

test("metadata succeeds before a single combined message; replay does not repeat writes", async () => {
  const s = await server();
  const result = await executeIssuePlan(s.bundle, s.selected, s.config());
  assert.equal(s.writes.length, 2);
  assert.equal(s.writes[0].method, "PATCH");
  assert.match(s.writes[1].payload.body, /I also changed the title/);
  assert.match(s.writes[1].payload.body, /pulse-issue-investigation:52976:r1/);
  assert.ok(result.effects.every(effect => effect.status === "succeeded"));
  await executeIssuePlan(s.bundle, s.selected, s.config());
  assert.equal(s.writes.length, 2);
});

test("partial failure retries only the unfinished comment, not successful metadata", async () => {
  const s = await server(); s.failComment();
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, s.config()), /no later action/);
  assert.equal(s.saved().effects[0].status, "succeeded");
  await executeIssuePlan(s.bundle, s.selected, s.config());
  assert.equal(s.writes.filter(write => write.method === "PATCH").length, 1);
  assert.equal(s.comments.length, 1);
});

test("timeout requires read-only remote reconciliation before retry", async () => {
  const s = await server(); s.uncertain();
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, s.config()), /timeout/);
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, s.config()), /uncertain outcome/);
  await reconcileIssuePlan(s.saved(), s.read, s.persist);
  await executeIssuePlan(s.bundle, s.selected, s.config());
  assert.equal(s.comments.length, 1);
  assert.equal(s.writes.length, 2);
});

test("new author activity stops all writes, including after a saved partial operation", async () => {
  const s = await server();
  s.issue.body = "new evidence";
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, s.config()), /changed/);
  assert.equal(s.writes.length, 0);
  const other = await server(); other.failComment();
  await assert.rejects(executeIssuePlan(other.bundle, other.selected, other.config()));
  other.issue.body = "new evidence";
  await assert.rejects(executeIssuePlan(other.bundle, other.selected, other.config()), /changed/);
  assert.equal(other.comments.length, 0);
});

test("local prompt selection never creates a GitHub write", async () => {
  const s = await server();
  const config = s.config();
  const prompt = { ...s.bundle.actions[0], id: "reproduce", type: "reproduce", payload: { prompt: "Use an isolated VM" } };
  s.bundle.actions = [prompt];
  await assert.rejects(executeIssuePlan(s.bundle, ["reproduce"], { ...config, body: "" }), /only local prompts/);
  assert.equal(s.writes.length, 0);
});

test("metadata permission failure is read-only and storage failure occurs before writes", async () => {
  const s = await server();
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, { ...s.config(),
    read: endpoint => endpoint === "/repos/microsoft/PowerToys" ? Promise.resolve({ permissions: {} }) : s.read(endpoint),
  }), /triage/);
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, { ...s.config(), persist: () => { throw new Error("storage"); } }), /storage/);
  assert.equal(s.writes.length, 0);
});

test("duplicate closure checks full target evidence before writing and explains before closing", async () => {
  const s = await server();
  const target = { number: 46442, title: "Canonical", body: "Covered", state: "open",
    comments: 0, labels: [], assignees: [], updated_at: "2026-12-22T00:00:00Z" };
  const read = endpoint => endpoint.includes("/issues/46442") ?
    Promise.resolve(endpoint.includes("?") ? [] : structuredClone(target)) : s.read(endpoint);
  s.bundle.investigation.duplicates[0].relation = "confirmed";
  s.bundle.investigation.duplicates[0].target = {
    number: target.number, title: target.title, state: target.state, assignees: [], source_updated_at: target.updated_at,
  };
  s.bundle.actions.push({ ...s.bundle.actions[0], id: "close-duplicate", type: "close_duplicate",
    payload: { target_url: "https://github.com/microsoft/PowerToys/issues/46442",
      target_fingerprint: await fingerprint(normalizeSnapshot(target, [], [])) } });
  const selected = ["share-findings", "close-duplicate"];
  const config = { ...s.config(), read, body: completedComment(s.bundle, selected, { confirmDuplicate: true }),
    options: { confirmDuplicate: true } };
  target.body = "Changed coverage";
  await assert.rejects(executeIssuePlan(s.bundle, selected, config), /target changed/);
  assert.equal(s.writes.length, 0);
  target.body = "Covered";
  await executeIssuePlan(s.bundle, selected, config);
  assert.equal(s.writes[0].method, "POST");
  assert.match(s.writes[0].payload.body, /Duplicate of https:\/\/github.com\/microsoft\/PowerToys\/issues\/46442/);
  assert.equal(s.writes[1].payload.state, "closed");
});

test("closing the workspace during an effect preserves its receipt and stops subsequent writes", async () => {
  const s = await server();
  let active = true;
  await assert.rejects(executeIssuePlan(s.bundle, s.selected, { ...s.config(), isActive: () => active,
    write: async (...args) => { const result = await s.write(...args); active = false; return result; },
  }), /context was closed/);
  assert.equal(s.writes.length, 1);
  assert.equal(s.saved().effects[0].status, "succeeded");
  assert.equal(s.comments.length, 0);
});

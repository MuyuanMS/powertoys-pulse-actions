import { validateBundle, composePreview, simulateAfterMetadata } from "./bug-update.mjs";

export { validateBundle, composePreview };
export const investigationSchema = "powertoys-issue-investigation-v1";

function publicSafe(value) {
  if (typeof value === "string") {
    return !/(github_pat_|ghp_[A-Za-z0-9]|Bearer\s+[A-Za-z0-9]|[A-Za-z]:\\|\\\\[^\\\s]+\\)/i.test(value);
  }
  if (value && typeof value === "object") return Object.values(value).every(publicSafe);
  return true;
}

export function validInvestigation(value, number) {
  try {
    if (value?.schema !== investigationSchema || value.number !== number) return false;
    if (!publicSafe(value)) return false;
    validateBundle(value);
    if (typeof value.issue.title !== "string" || value.issue.state !== "open" ||
      value.coverage.comments_complete !== true || value.coverage.timeline_complete !== true ||
      !Number.isSafeInteger(value.coverage.comment_count) || value.coverage.comment_count < 0 ||
      !Number.isFinite(Date.parse(value.generated_at)) || !Number.isFinite(Date.parse(value.coverage.checked_at)) ||
      typeof value.investigation.summary !== "string" || typeof value.plan.rationale !== "string") return false;
    if (!(value.plan.waiting_on === null || typeof value.plan.waiting_on === "string") ||
      !value.issue.labels.every(label => typeof label === "string") ||
      !value.evidence.every(evidence => !evidence.locator ||
        (typeof evidence.locator.location === "string" &&
        (evidence.locator.excerpt === undefined || typeof evidence.locator.excerpt === "string")))) return false;
    if (!value.actions.every(action => typeof action.label === "string" && typeof action.rationale === "string" &&
      typeof action.recommended === "boolean" &&
      (action.atomic_group === null || typeof action.atomic_group === "string"))) return false;
    if (!value.investigation.gaps.every(gap =>
      ["unanswered", "partially_answered", "answered", "superseded"].includes(gap.status) &&
      [gap.question, gap.why_needed, gap.collection].every(value => typeof value === "string"))) return false;
    if (!value.investigation.duplicates.every(duplicate => typeof duplicate.url === "string" &&
      typeof duplicate.relation === "string" && typeof duplicate.rationale === "string" &&
      (!duplicate.target || (typeof duplicate.target.title === "string" &&
        ["open", "closed"].includes(duplicate.target.state) && Array.isArray(duplicate.target.assignees) &&
        duplicate.target.assignees.every(login => typeof login === "string"))))) return false;
    if (![...value.evidence, ...value.investigation.findings, ...value.investigation.gaps, ...value.actions]
      .every(item => /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,80}$/.test(item.id))) return false;
    if (!Array.isArray(value.investigation.attachments) || !Array.isArray(value.investigation.duplicates)) return false;
    for (const finding of value.investigation.findings) {
      if (!["supported", "qualified", "withdrawn", "superseded"].includes(finding.status) ||
        typeof finding.text !== "string" || !finding.supports?.trim() || !finding.limitations?.trim() ||
        !finding.evidence_ids.some(id => value.evidence.find(e => e.id === id)?.locator?.location?.trim())) return false;
    }
    return true;
  } catch {
    return false;
  }
}

export function validInvestigationNumbers(value) {
  return Array.isArray(value) && value.every(n => Number.isSafeInteger(n) && n > 0) &&
    new Set(value).size === value.length;
}

export function normalizeSnapshot(issue, comments, timeline) {
  if (!Number.isSafeInteger(issue?.number) || !Array.isArray(comments) || !Array.isArray(timeline)) {
    throw new Error("Incomplete issue snapshot");
  }
  const labels = (issue.labels ?? []).map(label => typeof label === "string" ? label : label.name).sort();
  const normalized = {
    number: issue.number, title: issue.title, body: issue.body ?? "", state: issue.state,
    labels, assignees: (issue.assignees ?? []).map(user => user.login).sort(),
    comments: comments.map(comment => ({
      id: comment.id, author: comment.user?.login ?? "", body: comment.body ?? "",
      updated_at: comment.updated_at,
    })).sort((a, b) => a.id - b.id),
    timeline: timeline.filter(event => ![
      "commented", "mentioned", "subscribed", "unsubscribed", "labeled", "unlabeled", "renamed",
    ].includes(event.event)).map(event => ({
      id: event.id ?? event.node_id ?? "", event: event.event, created_at: event.created_at,
      actor: event.actor?.login ?? "", commit_id: event.commit_id ?? null,
      target: event.source?.issue?.html_url ?? event.issue?.html_url ?? null,
      target_state: event.source?.issue?.state ?? null,
    })).sort((a, b) => String(a.id).localeCompare(String(b.id))),
  };
  return normalized;
}

export async function fingerprint(snapshot) {
  const bytes = new TextEncoder().encode(JSON.stringify(snapshot));
  const hash = await globalThis.crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
}

export async function readIssueSnapshot(number, read, signal) {
  const root = `/repos/microsoft/PowerToys/issues/${number}`;
  const issue = await read(root, signal);
  if (issue.pull_request || issue.number !== number) throw new Error("Expected an issue, not a PR");
  async function allPages(endpoint) {
    const values = [];
    for (let page = 1; page <= 1000; page++) {
      const batch = await read(`${endpoint}?per_page=100&page=${page}`, signal);
      if (!Array.isArray(batch)) throw new Error("Incomplete discussion response");
      values.push(...batch);
      if (batch.length < 100) return { values, pages: page };
    }
    throw new Error("Discussion pagination limit reached; evidence incomplete");
  }
  const comments = await allPages(`${root}/comments`);
  if (comments.values.some(comment => !Number.isSafeInteger(comment.id) || comment.id < 1) ||
    new Set(comments.values.map(comment => comment.id)).size !== comments.values.length) {
    throw new Error("Repeated or invalid comments across pages; evidence incomplete");
  }
  const timeline = await allPages(`${root}/timeline`);
  const after = await read(root, signal);
  if (issue.updated_at !== after.updated_at || issue.comments !== after.comments ||
    comments.values.length !== after.comments) throw new Error("Issue changed during snapshot capture; refresh");
  const snapshot = normalizeSnapshot(after, comments.values, timeline.values);
  return { issue: after, comments: comments.values, timeline: timeline.values, snapshot,
    fingerprint: await fingerprint(snapshot), comment_pages: comments.pages, timeline_pages: timeline.pages };
}

export function investigationDelta(previous, current, bundle = null) {
  const changes = [];
  for (const field of ["title", "body", "state", "labels", "assignees", "timeline"]) {
    if (JSON.stringify(previous?.[field]) !== JSON.stringify(current[field])) changes.push(`issue:${field}`);
  }
  const oldComments = new Map((previous?.comments ?? []).map(comment => [comment.id, comment]));
  const newComments = new Map(current.comments.map(comment => [comment.id, comment]));
  const added = [], edited = [], deleted = [];
  for (const [id, comment] of newComments) {
    if (!oldComments.has(id)) added.push(id);
    else if (JSON.stringify(oldComments.get(id)) !== JSON.stringify(comment)) edited.push(id);
  }
  for (const id of oldComments.keys()) if (!newComments.has(id)) deleted.push(id);
  for (const id of [...added, ...edited, ...deleted]) changes.push(`comment:${id}`);
  const affected = new Set(changes);
  const affectedEvidence = new Set((bundle?.evidence ?? []).filter(evidence =>
    affected.has(evidence.source_key) ||
    (changes.includes("issue:body") && evidence.source_key?.startsWith("attachment:")))
    .map(evidence => evidence.id));
  const broad = !previous || changes.some(key =>
    ["issue:body", "issue:state", "issue:assignees", "issue:timeline"].includes(key));
  const findings = bundle?.investigation.findings ?? [];
  return {
    mode: !previous ? "initial" : broad ? "reassess" : changes.length ? "incremental" : "unchanged",
    changes, added_comments: added, edited_comments: edited, deleted_comments: deleted,
    affected_findings: findings.filter(f => broad || f.evidence_ids.some(id => affectedEvidence.has(id))).map(f => f.id),
    retained_findings: findings.filter(f => !broad && !f.evidence_ids.some(id => affectedEvidence.has(id))).map(f => f.id),
    note: "Retained means reusable evidence, not automatically recertified conclusions. Read new discussion before deciding its impact.",
  };
}

export function completedComment(bundle, selected, options = {}) {
  const outcomes = Object.fromEntries(bundle.actions.filter(action => selected.includes(action.id) &&
    ["rename_issue", "add_labels", "remove_labels"].includes(action.type)).map(action => [action.id, "succeeded"]));
  let body = simulateAfterMetadata(bundle, selected, outcomes, options).public_comment;
  const duplicate = bundle.actions.find(action => selected.includes(action.id) && action.type === "close_duplicate");
  if (duplicate) body = [body, `Duplicate of ${duplicate.payload.target_url}`].filter(Boolean).join("\n\n");
  return body;
}

export function issueActionMarker(number, revision, selected) {
  return `<!-- pulse-issue-investigation:${number}:r${revision}:${[...selected].sort().join(",")} -->`;
}

export function toggleIssueSelection(bundle, selected, id, checked) {
  const next = new Set(selected);
  const queue = [id], visited = new Set();
  while (queue.length) {
    const current = queue.pop();
    if (visited.has(current)) continue;
    visited.add(current);
    const action = bundle.actions.find(action => action.id === current);
    if (!action) throw new Error("Unknown investigation action");
    if (checked) next.add(current); else next.delete(current);
    if (action.atomic_group) queue.push(...bundle.actions.filter(a => a.atomic_group === action.atomic_group).map(a => a.id));
    if (checked) queue.push(...action.requires);
    else queue.push(...bundle.actions.filter(a => a.requires.includes(current)).map(a => a.id));
  }
  return [...next];
}

const types = new Set([
  "share_findings", "request_info", "rename_issue", "add_labels", "remove_labels",
  "close_duplicate", "reproduce", "fix_handoff", "announce_fix",
]);
const metadataTypes = new Set(["rename_issue", "add_labels", "remove_labels", "close_duplicate"]);

function requireCondition(condition, message) {
  if (!condition) throw new Error(message);
}

function indexed(items, label) {
  requireCondition(Array.isArray(items), `${label} must be an array`);
  const map = new Map();
  for (const item of items) {
    requireCondition(item && typeof item.id === "string" && item.id.trim(), `${label}: missing ID`);
    requireCondition(!map.has(item.id), `${label}: duplicate ID ${item.id}`);
    map.set(item.id, item);
  }
  return map;
}

function references(ids, map, label, allowEmpty = false) {
  requireCondition(Array.isArray(ids) && (allowEmpty || ids.length > 0), `${label}: missing references`);
  requireCondition(new Set(ids).size === ids.length, `${label}: repeated reference`);
  for (const id of ids) requireCondition(map.has(id), `${label}: unknown reference ${id}`);
}

export function validateBundle(bundle) {
  const production = bundle?.schema === "powertoys-issue-investigation-v1";
  requireCondition(production || (bundle?.schema === "powertoys-bug-actions/v0.1" && bundle.prototype === true),
    "Unknown issue investigation format");
  if (production) {
    requireCondition(bundle.kind === "issue_investigation" && bundle.schema_version === 1 &&
      bundle.prototype === undefined && bundle.number === bundle.issue?.number &&
      Number.isSafeInteger(bundle.revision) && bundle.revision > 0 &&
      (bundle.previous_revision === null || bundle.previous_revision === bundle.revision - 1) &&
      (bundle.revision === 1 ? bundle.previous_revision === null : bundle.previous_revision !== null),
    "Invalid investigation identity/revision");
    requireCondition(/^[a-f0-9]{64}$/.test(bundle.coverage?.fingerprint ?? "") &&
      bundle.changes?.summary?.trim(), "Missing investigation coverage/change summary");
    const summary = bundle.investigation?.plain_language_summary;
    requireCondition(summary === undefined || (typeof summary === "string" && summary.trim() && summary.length <= 600),
      "Invalid plain-language investigation summary");
  }
  requireCondition(bundle.issue?.repository === "microsoft/PowerToys" &&
    bundle.issue.classification === "bug", "Bugs only; features are excluded");
  requireCondition(Number.isSafeInteger(bundle.issue.number) && bundle.issue.number > 0 &&
    bundle.issue.url === `https://github.com/microsoft/PowerToys/issues/${bundle.issue.number}`,
    "Issue identity mismatch");
  requireCondition(Array.isArray(bundle.issue.labels) && bundle.issue.labels.includes("Issue-Bug") &&
    !bundle.issue.labels.includes("Issue-Feature"), "Bug labels conflict or are missing");
  requireCondition(bundle.coverage && bundle.investigation && bundle.plan, "Missing investigation/coverage");
  const evidence = indexed(bundle.evidence, "evidence");
  for (const item of evidence.values()) {
    requireCondition(typeof item.url === "string" && /^https:\/\/\S+$/.test(item.url) &&
      typeof item.summary === "string" && item.summary.trim(), `Invalid evidence ${item.id}`);
  }
  const findings = indexed(bundle.investigation.findings, "findings");
  if (production) for (const finding of findings.values()) {
    for (const [field, limit] of [["title", 120], ["plain_language", 700]]) {
      const value = finding[field];
      requireCondition(value === undefined || (typeof value === "string" && value.trim() && value.length <= limit &&
        (field !== "title" || !/[\r\n]/.test(value))), `${finding.id}: invalid ${field}`);
    }
  }
  const gaps = indexed(bundle.investigation.gaps, "gaps");
  const actions = indexed(bundle.actions, "actions");
  requireCondition(actions.size <= 64, "Too many actions");
  for (const item of [...findings.values(), ...gaps.values()]) {
    references(item.evidence_ids, evidence, item.id);
  }
  for (const duplicate of bundle.investigation.duplicates) {
    references(duplicate.evidence_ids, evidence, "duplicate");
    requireCondition(duplicate.url !== bundle.issue.url, "An issue cannot duplicate itself");
  }
  for (const action of actions.values()) {
    requireCondition(types.has(action.type), `Unknown capability ${action.type}`);
    requireCondition(action.payload && typeof action.payload === "object", `${action.id}: missing payload`);
    references(action.evidence_ids, evidence, action.id);
    references(action.requires, actions, `${action.id} requires`, true);
    references(action.conflicts, actions, `${action.id} conflicts`, true);
    requireCondition(!action.requires.includes(action.id) && !action.conflicts.includes(action.id),
      `${action.id}: self dependency/conflict`);
    const payload = action.payload;
    switch (action.type) {
      case "share_findings":
        references(payload.finding_ids, findings, action.id);
        requireCondition(payload.finding_ids.every(id => findings.get(id).public_text?.trim()),
          `${action.id}: finding lacks public-safe text`);
        requireCondition(payload.finding_ids.every(id =>
          !["withdrawn", "superseded"].includes(findings.get(id).status)), `${action.id}: withdrawn finding`);
        requireCondition(payload.finding_ids.some(id => findings.get(id).new_to_reporter),
          `${action.id}: no new investigation value`);
        break;
      case "request_info":
        references(payload.gap_ids, gaps, action.id);
        for (const id of payload.gap_ids) {
          const gap = gaps.get(id);
          requireCondition(!["answered", "superseded"].includes(gap.status),
            `${action.id}: question no longer outstanding`);
          requireCondition(!gap.already_requested, `${action.id}: question already outstanding`);
          requireCondition(gap.question?.trim() && gap.why_needed?.trim() && gap.collection?.trim(),
            `${action.id}: incomplete question/collection/decision`);
        }
        break;
      case "rename_issue":
        requireCondition(payload.before === bundle.issue.title, `${action.id}: title precondition mismatch`);
        requireCondition(payload.after?.trim() && payload.after !== payload.before &&
          !/[\r\n]/.test(payload.after), `${action.id}: invalid or unchanged title`);
        break;
      case "add_labels":
      case "remove_labels":
        requireCondition(Array.isArray(payload.labels) && payload.labels.length > 0 &&
          new Set(payload.labels).size === payload.labels.length && payload.verified_existing === true,
        `${action.id}: labels not verified`);
        for (const label of payload.labels) {
          requireCondition(typeof label === "string" && label.trim(), "Invalid label");
          requireCondition(bundle.issue.labels.includes(label) === (action.type === "remove_labels"),
            `${action.id}: label precondition mismatch`);
        }
        break;
      case "fix_handoff":
      case "reproduce":
        requireCondition(payload.prompt?.trim(), `${action.id}: missing local prompt`);
        break;
      case "close_duplicate":
        requireCondition(bundle.investigation.duplicates.some(item =>
          item.url === payload.target_url && item.relation === "confirmed"),
        `${action.id}: duplicate is not confirmed`);
        requireCondition(/^https:\/\/github\.com\/microsoft\/PowerToys\/issues\/[1-9]\d*$/.test(payload.target_url),
          `${action.id}: invalid duplicate target`);
        if (production) requireCondition(/^[a-f0-9]{64}$/.test(payload.target_fingerprint ?? ""),
          `${action.id}: missing duplicate-target coverage`);
        if (production) {
          const target = bundle.investigation.duplicates.find(item => item.url === payload.target_url).target;
          requireCondition(target && payload.target_url.endsWith(`/issues/${target.number}`) &&
            typeof target.title === "string" && target.title.trim() && ["open", "closed"].includes(target.state) &&
            Array.isArray(target.assignees) && target.assignees.every(login => typeof login === "string") &&
            Number.isFinite(Date.parse(target.source_updated_at)), `${action.id}: missing target status/ownership evidence`);
        }
        break;
      case "announce_fix":
        requireCondition(action.requires.some(id => actions.get(id).type === "fix_handoff"),
          `${action.id}: fix announcement must depend on handoff`);
        break;
    }
  }
  const resolved = new Set();
  while (resolved.size < actions.size) {
    const ready = [...actions.values()].filter(action =>
      !resolved.has(action.id) && action.requires.every(id => resolved.has(id)));
    requireCondition(ready.length > 0, "Cyclic action dependencies");
    for (const action of ready) resolved.add(action.id);
  }
  return { actions, findings, gaps };
}

function selectActions(bundle, selected, options) {
  const model = validateBundle(bundle);
  requireCondition(Array.isArray(selected) && new Set(selected).size === selected.length,
    "Selection must contain unique action IDs");
  references(selected, model.actions, "selection", true);
  const ids = new Set(selected);
  const actions = [...model.actions.values()].filter(action => ids.has(action.id));
  if (actions.length) {
    requireCondition(bundle.issue.state === "open", "Issue is no longer open");
    requireCondition(bundle.coverage.comments_complete === true &&
      bundle.coverage.timeline_complete === true, "Incomplete discussion evidence; hold");
  }
  for (const action of actions) {
    requireCondition(action.requires.every(id => ids.has(id)), `${action.id}: missing dependency`);
    requireCondition(!action.conflicts.some(id => ids.has(id)), `${action.id}: conflicting selection`);
    if (action.atomic_group) {
      requireCondition([...model.actions.values()].filter(item => item.atomic_group === action.atomic_group)
        .every(item => ids.has(item.id)), `${action.id}: partial atomic group`);
    }
    if (action.type === "announce_fix") {
      requireCondition(options.commitToFix === true, "Fix announcement needs explicit operator commitment");
    }
    if (action.type === "close_duplicate") {
      requireCondition(options.confirmDuplicate === true, "Duplicate closure needs explicit confirmation");
    }
  }
  requireCondition(actions.filter(action => action.type === "rename_issue").length <= 1,
    "Cannot select multiple title changes");
  if (actions.some(action => action.type === "close_duplicate")) {
    requireCondition(!actions.some(action =>
      ["request_info", "fix_handoff", "announce_fix", "reproduce"].includes(action.type)),
    "Duplicate closure conflicts with investigation/fix actions");
  }
  const additions = new Set(actions.filter(action => action.type === "add_labels")
    .flatMap(action => action.payload.labels));
  requireCondition(!actions.filter(action => action.type === "remove_labels")
    .some(action => action.payload.labels.some(label => additions.has(label))),
  "Cannot add and remove the same label");
  return { ...model, selectedActions: actions };
}

function metadataText(action, completed) {
  const payload = action.payload;
  switch (action.type) {
    case "rename_issue":
      return completed
        ? `I also changed the title to make it more descriptive: "${payload.after}".`
        : `I also propose updating the title to: "${payload.after}".`;
    case "add_labels":
      return `${completed ? "I also added" : "I also propose adding"} the label(s): ${payload.labels.join(", ")}.`;
    case "remove_labels":
      return `${completed ? "I also removed" : "I also propose removing"} the label(s): ${payload.labels.join(", ")}.`;
    case "close_duplicate":
      return completed
        ? `I closed this as a duplicate of ${payload.target_url}.`
        : `I propose closing this as a duplicate of ${payload.target_url}.`;
  }
}

function message(model, completedOutcomes = null) {
  const findings = new Set();
  const gaps = new Set();
  const paragraphs = [];
  for (const action of model.selectedActions) {
    if (action.type === "share_findings") action.payload.finding_ids.forEach(id => findings.add(id));
    if (action.type === "request_info") action.payload.gap_ids.forEach(id => gaps.add(id));
  }
  for (const id of findings) {
    const finding = model.findings.get(id);
    paragraphs.push([
      finding.title ? `**${finding.title}**` : null,
      finding.public_text,
      finding.plain_language ? `**In plain language:** ${finding.plain_language}` : null,
    ].filter(Boolean).join("\n\n"));
  }
  if (gaps.size) {
    paragraphs.push("**Next information that would help**\n\n" + [...gaps].map((id, index) => {
      const gap = model.gaps.get(id);
      return `${index + 1}. ${gap.question} ${gap.collection} This will ${gap.why_needed}`;
    }).join("\n"));
  }
  if (model.selectedActions.some(action => action.type === "announce_fix")) {
    paragraphs.push("I'll try to draft a fix.");
  }
  const hasPublicMessage = paragraphs.length > 0 || model.selectedActions.some(action =>
    action.type === "close_duplicate");
  if (hasPublicMessage) {
    for (const action of model.selectedActions.filter(action => metadataTypes.has(action.type))) {
      if (!completedOutcomes || completedOutcomes[action.id] === "succeeded") {
        paragraphs.push(metadataText(action, completedOutcomes !== null));
      }
    }
  }
  return paragraphs.length ? paragraphs.join("\n\n") : null;
}

export function composePreview(bundle, selected = [], options = {}) {
  const model = selectActions(bundle, selected, options);
  return {
    prototype: true,
    execution_allowed: false,
    issue: bundle.issue.url,
    selected: model.selectedActions.map(action => action.id),
    public_comment: message(model),
    proposed_metadata: model.selectedActions.filter(action => metadataTypes.has(action.type))
      .map(action => ({ id: action.id, type: action.type, ...action.payload })),
    local_prompts: model.selectedActions.filter(action =>
      ["fix_handoff", "reproduce"].includes(action.type))
      .map(action => ({ id: action.id, label: action.label, prompt: action.payload.prompt })),
    waiting_on: bundle.plan.waiting_on,
  };
}

export function simulateAfterMetadata(bundle, selected, outcomes, options = {}) {
  const model = selectActions(bundle, selected, options);
  requireCondition(outcomes && typeof outcomes === "object", "Missing simulated outcomes");
  for (const id of Object.keys(outcomes)) {
    requireCondition(model.selectedActions.some(action => action.id === id && metadataTypes.has(action.type)),
      "Outcome for an unselected/non-metadata action");
    requireCondition(["succeeded", "failed", "not_started"].includes(outcomes[id]), "Invalid outcome");
  }
  return {
    simulation: true,
    execution_allowed: false,
    public_comment: message(model, outcomes),
    note: "Illustrative receipt handling only. No action was performed.",
  };
}

export function assertSnapshotUnchanged(bundle, live) {
  requireCondition(live?.issue?.state === "open", "Live issue is not open");
  requireCondition(live.coverage?.comments_complete === true &&
    live.coverage?.timeline_complete === true, "Live evidence is incomplete");
  for (const key of ["repository", "number", "url", "source_updated_at", "title", "classification"]) {
    requireCondition(live.issue[key] === bundle.issue[key], `Live ${key} changed; reassess`);
  }
  requireCondition(JSON.stringify([...live.issue.labels].sort()) ===
    JSON.stringify([...bundle.issue.labels].sort()), "Live labels changed; reassess");
  for (const key of ["issue", "comments", "timeline"]) {
    requireCondition(live.coverage.snapshot_sha256[key] === bundle.coverage.snapshot_sha256[key],
      `Live ${key} snapshot changed; reassess`);
  }
}

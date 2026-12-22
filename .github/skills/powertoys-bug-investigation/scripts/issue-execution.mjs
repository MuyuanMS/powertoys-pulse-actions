import { composePreview, fingerprint, issueActionMarker, normalizeSnapshot, readIssueSnapshot } from "./issue-investigation.mjs";

function effectsFor(bundle, selected, body, options) {
  const preview = composePreview(bundle, selected, options);
  if (preview.public_comment && !body.trim()) throw new Error("Selected public actions need a nonempty message");
  if (body.length > 62000) throw new Error("Combined message exceeds the safe comment size");
  const root = `/repos/microsoft/PowerToys/issues/${bundle.number}`;
  const effects = [];
  for (const action of bundle.actions.filter(a => selected.includes(a.id))) {
    if (action.type === "rename_issue") effects.push({
      id: action.id, type: action.type, method: "PATCH", endpoint: root, payload: { title: action.payload.after },
    });
    if (action.type === "add_labels") effects.push({
      id: action.id, type: action.type, method: "POST", endpoint: `${root}/labels`, payload: { labels: action.payload.labels },
    });
    if (action.type === "remove_labels") action.payload.labels.forEach((label, index) => effects.push({
      id: `${action.id}:${index}`, type: action.type, method: "DELETE",
      endpoint: `${root}/labels/${encodeURIComponent(label)}`, label,
    }));
  }
  const marker = issueActionMarker(bundle.number, bundle.revision, selected);
  if (body.trim()) effects.push({ id: "combined-comment", type: "comment", method: "POST",
    endpoint: `${root}/comments`, payload: { body: `${body.trim()}\n\n${marker}` } });
  const duplicate = bundle.actions.find(a => selected.includes(a.id) && a.type === "close_duplicate");
  if (duplicate) {
    if (!body.includes(`Duplicate of ${duplicate.payload.target_url}`)) {
      throw new Error("Duplicate closure message must retain its explicit 'Duplicate of' target");
    }
    effects.push({ id: duplicate.id, type: "close_duplicate", method: "PATCH", endpoint: root,
      payload: { state: "closed", state_reason: "not_planned" },
      target: Number(duplicate.payload.target_url.split("/").at(-1)),
      target_snapshot: bundle.investigation.duplicates.find(item => item.url === duplicate.payload.target_url).target,
      target_fingerprint: duplicate.payload.target_fingerprint });
  }
  return { effects, marker };
}

function assertDuplicateTarget(effect, target) {
  const expected = effect.target_snapshot;
  if (target.fingerprint !== effect.target_fingerprint || target.issue.title !== expected.title ||
    target.issue.state !== expected.state ||
    JSON.stringify(target.snapshot.assignees) !== JSON.stringify([...expected.assignees].sort())) {
    throw new Error("Duplicate target changed or its displayed status/ownership is unverified; reassess coverage");
  }
}

function expectedAfter(snapshot, effect, result) {
  const next = structuredClone(snapshot);
  if (effect.type === "rename_issue") next.title = effect.payload.title;
  if (effect.type === "add_labels") next.labels = [...new Set([...next.labels, ...effect.payload.labels])].sort();
  if (effect.type === "remove_labels") next.labels = next.labels.filter(label => label !== effect.label);
  if (effect.type === "comment") {
    if (!result?.id || !result.user?.login || result.body !== effect.payload.body || !result.updated_at) {
      throw new Error("Comment response lacks an authoritative receipt; reconcile before retrying");
    }
    next.comments.push({ id: result.id, author: result.user.login, body: result.body, updated_at: result.updated_at });
    next.comments.sort((a, b) => a.id - b.id);
  }
  return next;
}

export async function executeIssuePlan(bundle, selected, config) {
  const { read, write, persist, username, body, previous, options = {}, isActive = () => true } = config;
  if (!isActive()) throw new Error("Action context was closed or changed");
  const plan = effectsFor(bundle, selected, body, options);
  if (!plan.effects.length) throw new Error("This selection has only local prompts; no GitHub action is needed");
  const planHash = await fingerprint({ number: bundle.number, revision: bundle.revision,
    fingerprint: bundle.coverage.fingerprint, selected: [...selected].sort(), body });
  if (previous && previous.plan_hash !== planHash && previous.effects.some(e => e.status !== "succeeded")) {
    throw new Error("Finish or reconcile the saved partial operation before changing its selection/message");
  }
  let receipt = previous?.plan_hash === planHash ? structuredClone(previous) : null;
  if (receipt?.effects.some(effect => effect.status === "uncertain")) {
    throw new Error("A request has an uncertain outcome. Reconcile it before retrying");
  }
  if (receipt && receipt.effects.length === plan.effects.length &&
    receipt.effects.every(effect => effect.status === "succeeded")) return receipt;
  const live = await readIssueSnapshot(bundle.number, read);
  if (live.fingerprint !== (receipt ? await fingerprint(receipt.expected_snapshot) : bundle.coverage.fingerprint) ||
    live.issue.state !== "open") throw new Error("Discussion or issue changed. Refresh and reassess before writing");
  if (!receipt && live.comments.some(comment => comment.body?.includes(plan.marker))) {
    throw new Error("This action bundle is already posted. Refresh the investigation instead of posting again");
  }
  if (plan.effects.some(effect => effect.type !== "comment")) {
    const repository = await read("/repos/microsoft/PowerToys");
    if (!["triage", "push", "maintain", "admin"].some(permission => repository.permissions?.[permission])) {
      throw new Error("Issue metadata actions require repository triage/write permission");
    }
  }
  for (const effect of plan.effects.filter(effect => effect.type === "close_duplicate")) {
    const target = await readIssueSnapshot(effect.target, read);
    assertDuplicateTarget(effect, target);
  }
  for (const effect of plan.effects.filter(effect => effect.type === "add_labels")) {
    for (const label of effect.payload.labels) {
      const current = await read(`/repos/microsoft/PowerToys/labels/${encodeURIComponent(label)}`);
      if (current?.name !== label) throw new Error("Proposed label is no longer verified in the repository");
    }
  }
  receipt ??= { number: bundle.number, revision: bundle.revision, plan_hash: planHash, username,
    selected, body, options, started_at: new Date().toISOString(), expected_snapshot: live.snapshot, effects: [] };
  if (receipt.username !== username) throw new Error("Resume this operation with the original GitHub identity");
  persist(receipt);
  for (const effect of plan.effects) {
    if (receipt.effects.some(record => record.id === effect.id && record.status === "succeeded")) continue;
    if (!isActive()) throw new Error("Action context was closed or changed; completed effects are saved");
    const current = await readIssueSnapshot(bundle.number, read);
    if (current.fingerprint !== await fingerprint(receipt.expected_snapshot) || current.issue.state !== "open") {
      throw new Error("New activity arrived; completed effects are saved, remaining effects are stopped");
    }
    if (effect.type === "close_duplicate") {
      const target = await readIssueSnapshot(effect.target, read);
      assertDuplicateTarget(effect, target);
    }
    if (!isActive()) throw new Error("Action context was closed or changed; no further writes were started");
    const record = { id: effect.id, type: effect.type, status: "uncertain", started_at: new Date().toISOString(), effect };
    receipt.effects = receipt.effects.filter(record => record.id !== effect.id);
    receipt.effects.push(record);
    persist(receipt);
    try {
      const result = await write(effect.method, effect.endpoint, effect.payload);
      if ((effect.type === "rename_issue" && result?.title !== effect.payload.title) ||
        (effect.type === "add_labels" && (!Array.isArray(result) ||
          !effect.payload.labels.every(label => result.some(item => item.name === label)))) ||
        (effect.type === "close_duplicate" && result?.state !== "closed")) {
        throw new Error("Write response does not confirm the intended effect; reconcile before retrying");
      }
      receipt.expected_snapshot = expectedAfter(receipt.expected_snapshot, effect, result);
      record.status = "succeeded";
      record.url = result?.html_url ?? null;
      persist(receipt);
    } catch (error) {
      if (error?.definiteFailure) record.status = "failed";
      persist(receipt);
      throw new Error(`${effect.id}: ${error.message}. Completed effects are retained; no later action was attempted`);
    }
  }
  return receipt;
}

export async function reconcileIssuePlan(receipt, read, persist) {
  const result = structuredClone(receipt);
  const live = await readIssueSnapshot(receipt.number, read);
  const uncertain = result.effects.filter(effect => effect.status === "uncertain");
  if (uncertain.length !== 1) throw new Error("No single uncertain request to reconcile");
  const record = uncertain[0], effect = record.effect;
  let proof = null;
  if (effect.type === "comment") {
    proof = live.comments.find(comment => comment.user?.login === receipt.username && comment.body === effect.payload.body);
  } else {
    const matches = live.timeline.filter(event => event.actor?.login === receipt.username &&
      event.created_at >= record.started_at.substring(0, 19) + "Z");
    proof = matches.find(event =>
      effect.type === "rename_issue" ? event.event === "renamed" && event.rename?.to === effect.payload.title :
      effect.type === "remove_labels" ? event.event === "unlabeled" && event.label?.name === effect.label :
      effect.type === "close_duplicate" ? event.event === "closed" && live.issue.state === "closed" : false);
    if (effect.type === "add_labels" && effect.payload.labels.every(label =>
      matches.some(event => event.event === "labeled" && event.label?.name === label))) proof = {};
  }
  if (!proof) throw new Error("Outcome remains unconfirmed. Inspect GitHub; do not blindly retry");
  const expected = expectedAfter(result.expected_snapshot, effect, proof);
  if (effect.type === "close_duplicate") {
    expected.state = "closed";
    expected.timeline = normalizeSnapshot(live.issue, [], [proof]).timeline.concat(expected.timeline)
      .sort((a, b) => String(a.id).localeCompare(String(b.id)));
  }
  if (await fingerprint(expected) !== live.fingerprint) {
    throw new Error("Outcome evidence found, but other source changes require reassessment; no writes were retried");
  }
  result.expected_snapshot = expected;
  record.status = "succeeded";
  persist(result);
  return result;
}

import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { fingerprint, normalizeSnapshot, validInvestigation } from "./issue-investigation.mjs";
const [evidenceRoot, currentRoot, outputRoot] = process.argv.slice(2);
if (!outputRoot) throw new Error("Usage: New-ProductionExamples.mjs <original private evidence> <refreshed private evidence> <candidate data>");
const parse = file => JSON.parse(readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
const details = {
  "counter-offsets": ["Pinned source stores counter positions before date expansion.", "Source ordering is direct evidence; it does not reproduce or prove the reported symptom."],
  "offset-hypothesis": ["A position-shift hypothesis gives a focused reproduction matrix.", "Unconfirmed hypothesis, not a diagnosed root cause. Date-only/counter-only controls are still required."],
  "existing-volunteer": ["A contributor has offered to investigate.", "An offer is not an assignment, implementation, or confirmation that no other work exists."],
  "archive-correlation": ["The report corroborates configured timing and PowerDisplay notification-path execution.", "A recorded PowerDisplay signal does not prove a successful Windows theme write, delivery to Explorer, or repaint."],
  "notifications-exist": ["Pinned source already contains both theme-change broadcasts.", "This source snapshot is not the reporter's runtime trace and does not prove Explorer received either broadcast."],
  "not-proven-duplicate": ["The related discussion does not establish that this Explorer symptom is covered.", "Historical grouping and visual similarity do not establish an identical cause. Do not close this report as a duplicate."],
  "launch-vs-activation": ["A related report suggests a useful launch-versus-activation check.", "The other report is not proof of the same defect. The mapping and behavior during this failure are still unknown."],
  "already-asked": ["The maintainer has already requested the decisive next evidence.", "The author has not replied in the captured complete discussion; avoid a repeated request or a fabricated diagnosis."],
  "no-zip": ["No diagnostic ZIP link is present in the report or complete captured comments.", "The reporter's module-state claims are not independently verified. An attachment outside these sources is not ruled out."],
};
const summaries = {
  52886: "Using dates and counters together may put a number in the wrong part of a filename. The code gives us a specific interaction to test, but the cause is not confirmed. A contributor has already offered to investigate.",
  53004: "The schedule ran, but the report does not show why Explorer kept part of the old theme. The next step is to check how Windows and Explorer handled the change, rather than assume the timer failed.",
  52976: "The shortcut may fail differently depending on whether the target app is already open. We need the exact shortcut setup and that comparison before deciding whether this matches the related report. The author does not need to translate the report first.",
  53007: "We do not yet have enough evidence to explain the mouse problem. A maintainer has already asked for a bug report and details about the affected games, so the useful next step is to wait for that reply rather than ask again.",
};
const actionLabels = {
  52886: { "share-findings": "Share the date-and-counter finding", "local-repro": "Copy steps to test dates and counters" },
  53004: { "share-findings": "Share what the bug report shows", "tag-light-switch": "Add the Light Switch label",
    "local-repro": "Copy steps to reproduce the theme problem", "local-fix": "Copy a prompt to investigate a fix" },
  52976: { "share-findings": "Share the investigation findings", "ask-mapping": "Ask for the shortcut setup and app state",
    "rename-title": "Clarify and translate the title" },
};
const wording = {
  "counter-offsets": {
    title: "Dates and counters are handled in separate steps",
    technical: "In both the reported release's code and the newer version we inspected, PowerRename saves where each counter should go before expanding dates into text. It inserts the counters afterward. That ordering gives us a specific interaction to test; it does not by itself reproduce the failure.",
    plain_language: "Adding the date can change the filename before the number is inserted. We need to check whether the number still goes in the right place.",
  },
  "offset-hypothesis": {
    title: "Adding the date may shift where the counter is inserted",
    technical: "If expanding a date changes the filename length, the counter's saved insertion position might no longer point to the intended location. Comparing date-only, counter-only and combined renames can test this explanation. It remains a hypothesis, not a confirmed root cause.",
    plain_language: "Combining a date and a number may put the number in the wrong place. This is a lead to test, not a confirmed cause.",
  },
  "existing-volunteer": {
    title: "A contributor has already offered to investigate",
    technical: "The discussion contains an offer to investigate this report. It does not show that the issue was assigned or that a fix was completed.",
    plain_language: "Someone has offered to help. Check with them before starting overlapping work; an offer is not a completed fix.",
  },
  "archive-correlation": {
    title: "The schedule ran, but Explorer's theme is still unexplained",
    technical: "The attached settings.json enables both theme options. The service log records a theme-change signal at 01:47:09, close to the configured time of 01:47. This shows the scheduled task reached that step, but not that Windows applied the theme or Explorer updated its window.",
    plain_language: "The timer does not appear to be the missing step. We still need to find out why Explorer kept showing part of the old theme.",
  },
  "notifications-exist": {
    title: "The inspected code already sends theme-change messages",
    technical: "The theme helper in the code version we inspected already sends both Windows theme-change messages. Reading that code does not show whether this version ran on the reporter's computer, whether Explorer received either message or whether it updated the window.",
    plain_language: "It is too early to say the code forgot to tell Windows about the change. We need to check what actually happened on the affected computer.",
  },
  "not-proven-duplicate": {
    title: "The similar Task Manager report is not a confirmed match",
    technical: "I checked the related Task Manager report (https://github.com/microsoft/PowerToys/issues/42463). Its later discussion does not establish that Explorer's white file pane has the same cause. Similar appearance alone is not enough to close this report as a duplicate.",
    plain_language: "Two windows can look wrong for different reasons. Keep this report open unless further evidence shows that the other issue really covers it.",
  },
  "launch-vs-activation": {
    title: "Check whether the shortcut's target app is already open",
    technical: "A related Keyboard Manager report (https://github.com/microsoft/PowerToys/issues/46442) distinguishes opening a closed app from bringing an already-open app to the front. That is a useful comparison here, but recovery after locking and unlocking Windows does not prove that the two reports have the same cause.",
    plain_language: "The shortcut may work differently when the app is already running. The exact shortcut setup and that comparison will help narrow this down; no translation-only reply is needed.",
  },
  "already-asked": {
    title: "A maintainer has already asked for the missing details",
    technical: "The complete discussion already contains a request for a bug report, affected game names and a check of the relevant mouse utilities. There is no later author reply in the captured discussion.",
    plain_language: "The next useful information has already been requested. Wait for the author rather than send the same questions again.",
  },
  "no-zip": {
    title: "There is no bug report attachment to inspect yet",
    technical: "The issue body and complete captured comments contain no diagnostic ZIP link. The report's description of which utilities are enabled has not been independently checked.",
    plain_language: "We cannot check the computer's logs yet. The missing attachment is a limit on the investigation, not evidence that a particular utility caused the problem.",
  },
};
mkdirSync(join(outputRoot, "issue-investigations"), { recursive: true });
for (const number of [52886, 53004, 52976, 53007]) {
  const originalIssue = parse(join(evidenceRoot, `${number}-issue.json`))[0];
  const originalComments = parse(join(evidenceRoot, `${number}-comments.json`)).flat();
  const originalTimeline = parse(join(evidenceRoot, `${number}-timeline.json`)).flat();
  const current = parse(join(currentRoot, `${number}-snapshot.json`));
  if (await fingerprint(normalizeSnapshot(originalIssue, originalComments, originalTimeline)) !== current.fingerprint) {
    throw new Error(`${number} changed since the curated investigation; reassess it instead of retimestamping`);
  }
  const bundle = parse(new URL(`../examples/${number}.json`, import.meta.url));
  bundle.investigation.plain_language_summary = summaries[number];
  delete bundle.prototype;
  Object.assign(bundle, { schema: "powertoys-issue-investigation-v1", schema_version: 1, kind: "issue_investigation",
    number, revision: 1, previous_revision: null, generated_at: new Date().toISOString(),
    changes: { summary: "First capability-driven investigation. Complete live discussion rechecked; pinned source and bounded attachment evidence retained. Legacy artifact is preserved." } });
  bundle.coverage = {
    comments_complete: true, timeline_complete: true, comment_pages: current.comment_pages, timeline_pages: current.timeline_pages,
    comment_count: current.comments.length, checked_at: bundle.generated_at, fingerprint: current.fingerprint,
  };
  for (const evidence of bundle.evidence) {
    const comment = evidence.url.match(/issuecomment-(\d+)$/);
    evidence.source_key = comment && evidence.url.includes(`/issues/${number}#`) ? `comment:${comment[1]}` :
      evidence.id === "report" ? "issue:body" : evidence.id === "timeline" ? "issue:timeline" : `reference:${evidence.id}`;
    evidence.summary = evidence.summary.replace(/Current (main|source|implementation)/g, "Inspected pinned source");
    evidence.locator = { location: evidence.url.includes("/blob/") ? decodeURIComponent(evidence.url.split("/blob/")[1]) :
      comment ? `Comment ${comment[1]}, complete body` : evidence.id === "report" ? "Issue body, labels and assignees" : evidence.summary };
    if (evidence.id === "zip") {
      evidence.source_key = "attachment:53004-report";
      evidence.locator = {
        location: "LightSwitch/settings.json: properties.changeSystem.value, changeApps.value, scheduleMode.value, darkTime.value; LightSwitch/Service/Logs/v0.102.3290/log_2026-12-21.log: lines 1-2",
        excerpt: 'changeSystem=true; changeApps=true; scheduleMode="FixedHours"; darkTime=107 (01:47).\n[2026-12-21 01:47:09.242697] Notifying PowerDisplay about theme change (isLight: false)\n[2026-12-21 01:47:09.244003] Theme event signaled to PowerDisplay',
        sha256: parse(join(currentRoot, "53004-inspection.json")).sha256,
      };
    }
  }
  for (const finding of bundle.investigation.findings) {
    const [supports, limitations] = details[finding.id];
    Object.assign(finding, { supports, limitations,
      status: ["offset-hypothesis", "not-proven-duplicate", "launch-vs-activation"].includes(finding.id) ? "qualified" : "supported" });
    finding.text = finding.text.replace(/Current main/g, "The inspected pinned source");
    if (finding.public_text) finding.public_text = finding.public_text.replace(/current main/g, "the inspected pinned source");
  }
  for (const gap of bundle.investigation.gaps) gap.status = "unanswered";
  for (const action of bundle.actions) action.label = actionLabels[number]?.[action.id] ?? action.label;
  for (const finding of bundle.investigation.findings) {
    const copy = wording[finding.id];
    Object.assign(finding, { title: copy.title, text: copy.technical, plain_language: copy.plain_language });
    if (finding.public_text) finding.public_text = copy.technical;
  }
  if (!validInvestigation(bundle, number)) throw new Error(`Generated investigation ${number} is invalid`);
  writeFileSync(join(outputRoot, "issue-investigations", `${number}.json`), JSON.stringify(bundle, null, 2) + "\n");
  console.log(`Generated current, public-safe investigation ${number}`);
}

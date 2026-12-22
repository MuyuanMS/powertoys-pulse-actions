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
  if (number === 53004) {
    bundle.investigation.findings.find(f => f.id === "archive-correlation").public_text =
      "In your bug report, LightSwitch/settings.json has both theme options enabled and darkTime=107 (01:47). In LightSwitch/Service/Logs/v0.102.3290/log_2026-12-21.log, lines 1-2 record a dark-theme notification to PowerDisplay at 01:47:09. This directly supports that the notification path ran near the configured time; it does not prove that Windows applied the theme or that Explorer received/repainted it. Combined with your screenshot's dark window chrome and white file pane, the useful next step is to isolate Explorer repaint/notification behavior rather than assume the schedule never fired.";
  }
  for (const gap of bundle.investigation.gaps) gap.status = "unanswered";
  if (!validInvestigation(bundle, number)) throw new Error(`Generated investigation ${number} is invalid`);
  writeFileSync(join(outputRoot, "issue-investigations", `${number}.json`), JSON.stringify(bundle, null, 2) + "\n");
  console.log(`Generated current, public-safe investigation ${number}`);
}

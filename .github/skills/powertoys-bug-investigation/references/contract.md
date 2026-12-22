# Draft bug-update contract and proposed user experience

`powertoys-bug-actions/v0.1` is an unpublished experiment, NOT schema v6 and NOT
accepted by the production dashboard/publisher. No existing assessments or
schema-v5 issues are converted or invalidated. Promotion requires a deliberate
coordinator/schema/consumer migration with backwards-compatibility tests.

## Structure

- `issue`: live public identity, title, labels, state, bug classification and
  source timestamp. Features are excluded by content as well as labels.
- `coverage`: complete discussion/timeline read, page counts, total comments,
  checked time and private raw-response SHA-256 digests.
- `evidence[]`: stable IDs, public URLs and small safe summaries. Pinned code
  URLs include revision/lines; archive references name only inspected entries.
- `investigation`: brief findings, typed facts versus hypotheses, candidate
  duplicates, attachment inspection boundaries, and unanswered gaps.
- `plan`: rationale and optional existing waiting request. No forced fix
  assessment, confidence cutoff, design approval or root cause.
- `actions[]`: capabilities with explicit payloads, recommendations, evidence,
  requires/conflicts and optional atomic group. Recommendations start unchecked.

The schema checks shape; `scripts/bug-update.mjs` checks references,
dependencies, groups, mutually exclusive effects, known evidence, metadata
preconditions, duplicate certainty and fix commitment. It is an offline
preview composer, not a publisher or proof of a truthful investigation.
Human/agent evidence adjudication is still required; software cannot determine
whether arbitrary freeform prose is a novel or accurate finding.

## Proposed dashboard

List rows show a short new finding and small suggested-action chips, e.g.
`Logs inspected` `Improve title` `Ask 2 questions` `Copy fix prompt`. A waiting
report can show `Waiting for existing reply`, without a new post button.

Opening a bug shows two sections:

1. **Investigation so far**: compact summary; expand evidence, inspected
   attachments and candidate duplicates. Separate observed facts, hypotheses
   and limitations. Findings offered for posting are selectable, not the
   entire internal analysis.
2. **Next actions**: independent checkboxes with rationale; title and label
   before/after; a local-only badge for copy prompts. Dependencies/conflicts
   explain why a combination cannot be selected. A selected fix handoff offers
   **Copy local-agent prompt**, not **Approve design**.

The bottom shows one editable combined message plus a separate effects summary.
Selecting findings + questions + title edit produces an investigation paragraph,
the chosen questions, and a title acknowledgment only after a real successful
rename. Unchecking the title edit removes that sentence. Unchecking findings
does not hide the questions. Copying a prompt is not posting a promise.

An optional **Tell the author I'll try a fix** checkbox starts unchecked and
requires explicit commitment. Clicking it yields that sentence; merely choosing
or copying a local prompt does not.

A future **Apply selected actions** confirmation must re-read live issue and
discussion evidence, revalidate duplicate targets and permissions, display
exact effects/message, and keep receipts independently. If a rename succeeds
but posting fails, retry only posting; if rename fails, do not claim it changed.
No broad replacement of labels. Do not automatically start local work.

## Local commands

From the skill folder:

```powershell
pwsh -NoProfile -File .\scripts\Preview-BugUpdate.ps1 -Bundle .\examples\53004.json `
  -Select share-findings,tag-light-switch,local-repro,local-fix
pwsh -NoProfile -File .\scripts\Preview-BugUpdate.ps1 -Bundle .\examples\53004.json `
  -Select local-fix,announce-fix -CommitToFix
```

The output contains the planned comment, proposed metadata effects and selected
copy prompts separately. No flags enable network writes. Generated
`previews.json` contains recommended combinations and one explicitly simulated
successful/failed title edit for inspection; it is not an execution receipt.

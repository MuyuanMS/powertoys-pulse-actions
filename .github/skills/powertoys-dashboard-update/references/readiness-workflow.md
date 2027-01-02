# Independent assessment and cloud-review lanes

Assessors follow the PR skill's
[review-readiness.md](../../powertoys-pr-review/references/review-readiness.md).
Scores are advisory metadata, not permission to request or publish a cloud review.

Use its materiality test before parking a PR for context: bounded implementation
details within established contracts can score 4 without new maintainer approval.
Reserve score 3 for a specific material decision or missing core evidence, not
every unanswered review question. On final score-3 bundles, evaluate the existing
localized-feedback exception without changing the scores or weakening complete
proposal coverage, the four-comment budget, validation or posting authority.

## Two queues, one coordinator and publisher

`Get-StalePrReviewQueue.ps1` returns independent `stale_prs` (cloud/context work)
and `assessment_prs` (missing/stale scores) from the same exhaustive live snapshot.
Low scores never remove a PR from `stale_prs`. A current valid review missing
scores belongs only to assessment work; never request another cloud review.

For different assessment scope, supply a saved `Get-PrReadinessQueue.ps1` result
as `-AssessmentQueueJsonPath` to the PR run planner or dispatcher. The helper
accepts `-PullRequestsJsonPath` or `-PullRequestsInput`, explicit `-Numbers`, and
`-IncludeCmdPal`. It excludes CmdPal by default. Assess only live eligible PRs.
Current scores are complete assessment work, even if low; `-ReassessHolds`
explicitly reassesses them. `-RefreshVolume` refreshes current final volume.

Installing clarified v3 guidance does not rescore existing records. For an
explicitly requested calibration recheck, use a selected `-Numbers` scope with
`-ReassessHolds` and fresh source/discussion evidence; do not bulk relabel holds,
request another cloud review or build solely to change scores.

Run plans contain independent `selected_prs` and `selected_assessments`; these
sets need not match. Dispatch `assignments` to cloud-review workers and
`assessment_assignments` to assessors concurrently. Default assessment capacity
is two, separate from the review cap. Store assessment state under each row's
`assessment` (`head_sha`, `source_updated_at`, `phase`, `worker_status`, result
path); never overwrite review phase, request history or validation state.
The same PR may be inspected by both lanes; only the publisher mutates data.
Use `assessment.phase: finalizing` and `result_path` for completed unpublished
scores; the dispatcher emits `publish_assessment` as a coordinator action,
without reassigning the assessor. Failed reads may use `phase: waiting`, pinned
inputs, an evidence-backed external `blocker` and `retry_after`; an unexplained
waiting flag is runnable repair work. `waiting_assessments` stay tracked outside
the new-assessment batch limit, so blocked first items do not starve later ones.

When either worker finishes, publish its validated result and immediately take
the next item in that lane. Waits and real per-PR failures release capacity.
No assessment-before-request barrier, batch-wide join, green-score gate,
compilation for scores, extra schedule or second orchestration framework.
Missing assessment never blocks independently validated cloud-review publication.
Normal runs bound each lane and share the existing deadline; save the plan so a
completed volume refresh is not continually selected within that run.
Missing/stale scores and newly available final volume precede routine refreshes,
so already-assessed recent PRs cannot starve older missing assessments.

## Publish separate records without losing newer work

The lanes have separate public records, not just separate worker queues:

- Reviews remain in `data/items/<number>.json`.
- Assessments belong in `data/assessments/<number>.json`, a flat public
  `pr-readiness-v3` object plus `kind: pr_assessment` and `number`. Existing v1/v2
  keep their original decisions. V3 normally requires first-three >=4 and volume
  >=4, with at most four combined deduplicated new and unresolved automatic
  comments. A final first-three score-3 exception requires per-finding pinned proof of independence
  from every open direction decision, complete proposal coverage and a summary;
  scores/needed remain unchanged and the index labels `localized_feedback`.
  The exception never bypasses volume >=4. Above four combined comments requires
  a consolidated summary and a volume hold; do not omit findings to qualify.
  This never relaxes comment quality or supplies posting/merge authority.
- The index declares `assessment_numbers` and puts the slim score projection
  in each PR row's `assessment`; `artifact_numbers` still describes review/issue
  items only.

Before delivering a new policy version, verify that the destination Pulse
sync/reader supports that policy's count bands, decision and scoped exception,
not merely its JSON shape. A v1-only consumer cannot ingest v3.
An unpublished matching reader patch is not deployment evidence: until promoted,
retain v3 candidates privately with assessment-delivery pending. Do not relabel
them as v1/v2, discard uncertainty or block independent review publication.
Record data-commit delivery and live dashboard ingestion separately.

Before publication, reread the live head/discussion and latest independent
assessment. Use `Set-PrAssessment.ps1` to produce a separate candidate, then
`Test-PrAssessment.ps1` and `Publish-ScopedAssessmentData.ps1` with explicit
`-Dashboard`, selected numbers and pinned live metadata. Preflight assessments
do not read, republish or recertify retained review findings. Missing private
grounding for an unchanged old review is not an assessment publication failure.
A current assessment can coexist with a stale review head or timestamp.

Post-review assessments still require the actual matching-head review payload,
its `proposal_digest`, complete discussion evidence and atomic proposal groups.
Never manufacture final volume, copy a digest from another bundle or refresh
review validation by changing assessment metadata. An old preflight cannot
replace a newer final assessment. Changed head/context requires reassessment;
changed proposals invalidate final volume without erasing the other record.
Keep worker/request history, review bodies/actions and review evidence timestamps
untouched.

### Private held author changes in final volume

When an independently assessed, complete scope includes concrete author changes
not present in the canonical review, retain them privately. Do not synthesize
public proposed comments, posted automatic roots, review actions or review
metadata. Canonical `raw_proposed`, `proposals` and `proposal_digest` still bind
only actual unposted/unwithdrawn `proposed_comments`. Operator diagnostics do not
consume volume.

The optional **public-safe volume-only** extension is all-or-nothing:

```json
{
  "held_proposals": [
    {
      "id": "held-1",
      "body_sha256": "<lowercase SHA256 of the exact decoded body encoded as UTF8>",
      "decision": "new",
      "reason": "concrete_author_change",
      "duplicate_of": null,
      "selection_group": { "id": "whole-group", "atomic": true }
    }
  ],
  "held_distinct_new": 1,
  "held_scope_digest": "<lowercase SHA256 of immutable private manifest file bytes>"
}
```

IDs and group IDs are 1–128 characters from `A-Z a-z 0-9 . _ : -`.
`selection_group` is optional and contains only `id` and boolean `atomic`.
For `new`, `reason` is exactly `concrete_author_change` and `duplicate_of` is
null. For `duplicate`, `reason` is exactly `same_finding`; `duplicate_of` names
a retained new public/held member or an existing upstream comment URL. No
private body, path, request count, operational blocker or credential belongs in
these records. Hash decoded bodies without trimming, newline conversion or
Unicode normalization. The extension survives public projection; absent fields
retain the old public shape and v1/v2/v3 semantics.

`combined = distinct_new + held_distinct_new + existing_unresolved_automatic`.
Four actual held author changes consume the full four-comment v3 budget, even
with no public proposals. Actual public3+held4 is combined7, score3 and `hold`;
public0+held4 is score4; public0+held1 and public1+held2 are score5. Count and
preserve full atomic groups across the public/held boundary. These are advisory
volume assessments, not review-quality certification or approval/native-posting
authority. Held scopes do not authorize the localized public-feedback exception.

Retain this complete **private** immutable companion schema:

```json
{
  "schema_version": 1,
  "kind": "pr_assessment_held_scope",
  "number": 123,
  "head_sha": "<exact assessed head>",
  "source_updated_at": "<exact assessed live context>",
  "proposal_digest": "<actual canonical proposal digest>",
  "scope_complete": true,
  "scope_member_ids": ["public-1", "held-1"],
  "scope_audit_evidence": [
    { "path": "<retained original full-scope audit input>", "sha256": "<actual file SHA256>" }
  ],
  "held_members": [
    {
      "id": "held-1",
      "body": "<exact private concrete-author-change body>",
      "body_sha256": "<same decoded-body SHA256 as public held row>",
      "concrete_author_change": true,
      "evidence": [
        { "path": "<actual retained private handoff/evidence>", "sha256": "<actual file SHA256>" }
      ]
    }
  ],
  "atomic_groups": [
    { "id": "whole-group", "atomic": true, "member_ids": ["public-1", "held-1"] }
  ]
}
```

`scope_member_ids` lists each actual canonical public and held member exactly
once, including duplicate decisions. `held_members` lists each held member
exactly once; `atomic_groups` lists every full atomic group, including its
public members, or is an explicit empty array. Scope audit and per-member
evidence arrays must be nonempty and bind existing files with current hashes.
Evidence paths may be absolute or relative to the companion manifest directory.
The manifest cannot be its own audit input. Extra private audit information may
remain in the manifest; none is projected into public data.

Build manifests from the retained original complete handoffs, not from the
public projection or an incomplete member list. If a member, original scope
audit, full atomic group, concrete-change determination or current evidence
file is unavailable, retain pending volume; do not fabricate completeness.
Serialize the manifest once outside public data, hash its actual bytes, then
set `held_scope_digest`. Never rewrite that manifest under its existing digest;
a changed head, context, body or evidence needs a new audit and manifest.

`Set-PrAssessment.ps1` takes `-HeldScopeEvidencePath <private-manifest>`.
`Test-PrAssessment.ps1`, root `Publish-ScopedAssessmentData.ps1`, and
`Invoke-ScopedAssessmentDataGeneration` in root `Emit.Assessments.ps1` take
`-HeldScopeEvidencePaths @{ '123' = '<private-manifest>' }` (string number keys).
Use the normal explicit numbers, live metadata and actual review dashboard.
The strict receipt adds only each held record's actually verified
`held_scope_digest`; legacy receipt records are unchanged. The public schema
validators and site summaries are shape-only and claim no private verification.
Constructors, strict receipts and scoped publication require companion proof,
including `-ValidateOnly` and publication without a receipt. The publisher
independently rereads the manifest and evidence before writing; a passed receipt
or caller flag cannot replace proof. Missing/mutated evidence, identity,
canonical digest, count, body hash or atomic-group mismatches fail before writes.

Pre-review scores can publish immediately with pending volume. After cloud
drafting/reuse, queue final volume against its actual proposals and all live
unresolved automatic roots. A cloud-review result can publish first with absent
or still-valid preliminary scores; invalidate stale final scores when the
proposal digest changes, then enqueue assessment. Never discard review findings.

Review publication continues to use `Test-DashboardArtifacts.ps1`, strict
finding/literal checks and `Publish-ScopedActionData.ps1`; it neither requires
scores nor overwrites independent assessments. `-RequireReadiness` remains the
compatibility check for explicitly validating a legacy embedded assessment,
not the gate for publishing a standalone assessment. Scores and `needed` fields
are dashboard metadata, never GitHub comment bodies or a `hold` action. Four
green scores do not authorize posting, approval or merge.

Report first-three direction/completeness results separately from feedback
availability and publication safety. `nothing_to_post` is not a failed PR;
pending reviews, context uncertainty, stale evidence and comment-quality holds
are distinct categories. A low auto-post percentage is not a PR rejection rate.

Legacy embedded `review_readiness` remains a read-only fallback when no
independent record is declared. Migrate by copying validated public scores and
their original pins/timestamps, never by rewriting the old review. Preserve
newer sidecars and report conflicts. Refresh live metadata before publishing
current records; retain stale evidence under its real identity, not a fresh
timestamp. An invalid/missing declared sidecar is unavailable, not permission
to display an older green embedded assessment.

## Explicit unpublished skill-source override

This exception requires the user's explicit opt-in to a local skill trial.
Canonical **data** still targets `MuyuanMS/powertoys-pulse-actions` `main`.
Do not weaken the canonical target guard or install over the dry-run policy.

Use the requested source checkout, not the canonical checkout's old installer:
take the path from the current authorized private source receipt, not a copied
path from an earlier trial. An old protected trial may differ from the current
development worktree. A source change needs a newly verified upgrade receipt,
not overwriting the old run's receipt or silently choosing another checkout.

```powershell
$Source = '<explicitly authorized skill-source checkout>'
$init = Join-Path $Source '.github\skills\powertoys-dashboard-update\scripts\Initialize-PrReadinessSkills.ps1'
$skills = & $init -SourcePath $Source -ReceiptPath <private-run-receipt.json>
$ReviewSkill = $skills.review_skill
$UpdateSkill = $skills.update_skill
```

The initializer verifies the installed pair against **all** source file hashes,
including uncommitted files, and records the source HEAD/hash set. It refuses
changed source on resume against the same receipt. `-Update` explicitly
installs just these two skills with backups; without it verification is
read-only. Other installed skills are unchanged. Keep the receipt private and
outside the data checkout. It sets process-local `POWERTOYS_SKILL_SOURCE_PATH`;
repeat initialization in fresh shells rather than assuming environment persists.

During the trial use `$ReviewSkill`/`$UpdateSkill` for every modified helper,
including assessment creation, queueing, validation and checkpoints. Do not run canonical
`Install-Skills.ps1 -Update`, which would replace the trial with old main.
Use the trial source's `Publish-ScopedActionData.ps1 -Dashboard <canonical>`
for reviews and `Publish-ScopedAssessmentData.ps1 -Dashboard <canonical>` for
assessments, each with its own normal live-metadata and validation receipts.
Full `emit.ps1` intentionally requires its own checkout to be main;
do not run it from this feature checkout or use old canonical code that drops
the new field. The independent auto-post skill is not changed by this trial.

Readiness attachment does not authorize any GitHub side effect. A local
installation trial itself must not generate/push data, post upstream, assign,
trigger CI, schedule or deploy. A separate data-generation run needs its own
explicit scope/authorization and must preserve every existing publication gate.

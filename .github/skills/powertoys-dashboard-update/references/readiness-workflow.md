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

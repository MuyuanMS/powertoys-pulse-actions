# Independent assessment and cloud-review lanes

Assessors follow the PR skill's
[review-readiness.md](../../powertoys-pr-review/references/review-readiness.md).
Scores are advisory metadata, not permission to request or publish a cloud review.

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

## Join results without losing newer work

Before each publication, reread the current artifact and live head/discussion.
Attach only the assessor's field using `Set-PrReadiness.ps1` to a separate
candidate; never replace the whole artifact with an assessor's old snapshot.
Preserve review bodies/actions, original review timestamps and request history.
Post-review assessments must carry `proposal_digest` computed by
`Get-PrReadinessProposalDigest` on the exact payload actually assessed.
The attachment helper rejects a stale/missing digest rather than re-signing it.
An old preflight cannot overwrite an available final review; finish its volume.
If the head, discussion or proposals changed, reassess only the stale inputs.

Pre-review scores can publish immediately with pending volume. After cloud
drafting/reuse, queue final volume against its actual proposals and all live
unresolved automatic roots. A cloud-review result can publish first with absent
or still-valid preliminary scores; invalidate stale final scores when the
proposal digest changes, then enqueue assessment. Never discard review findings.

Require `Test-DashboardArtifacts.ps1 -RequireReadiness` for assessment candidates,
plus normal finding/literal checks for any retained proposals. Cloud-only
publication uses its own validation; it does not require missing scores.
The full object belongs in items, a slim summary in indexes. Scores and
`needed` fields are dashboard metadata, never GitHub comment bodies or a `hold`
action. Four green scores do not authorize posting, approval or merge.

## Explicit unpublished skill-source override

This exception requires the user's explicit opt-in to a local skill trial.
Canonical **data** still targets `MuyuanMS/powertoys-pulse-actions` `main`.
Do not weaken the canonical target guard or install over the dry-run policy.

Use the requested source checkout, not the canonical checkout's old installer:

```powershell
$Source = 'C:\PowerToysPulseAutoPost\readiness-development'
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
including attachment, queueing, validation and checkpoints. Do not run canonical
`Install-Skills.ps1 -Update`, which would replace the trial with old main.
Use the trial source's `Publish-ScopedActionData.ps1 -Dashboard <canonical>`
for selected existing PR rows, with all normal live-metadata and validation
receipts. Full `emit.ps1` intentionally requires its own checkout to be main;
do not run it from this feature checkout or use old canonical code that drops
the new field. The independent auto-post skill is not changed by this trial.

Readiness attachment does not authorize any GitHub side effect. A local
installation trial itself must not generate/push data, post upstream, assign,
trigger CI, schedule or deploy. A separate data-generation run needs its own
explicit scope/authorization and must preserve every existing publication gate.

# Staged review readiness and local producer trials

Read the PR skill's
[review-readiness.md](../../powertoys-pr-review/references/review-readiness.md)
before expensive work. Readiness is distinct from finding correctness, review
completion, GitHub merge readiness and upstream posting authorization.

## One pipeline

`Get-PrReadinessQueue.ps1 -Dashboard <canonical> -PullRequestsJsonPath <live.json>`
consumes the same open-PR discovery snapshot (`number`, `headRefOid`, `updatedAt`,
`isDraft`, `labels`, optional `state`) as the existing pipeline. It is read-only.
Intersect with the user's PR scope using `-Numbers`. This standalone helper
excludes CmdPal unless explicitly included; the normal pipeline includes it.
The ordinary stale queue includes missing/stale assessments as `readiness_only`.
The combined dashboard inventory additionally refreshes final volume once per
normal run; save its bounded plan rather than continually reselecting completed
volume refreshes. Both planners retain readiness work within the existing
batch/time budget; do not launch another schedule or double the batch.

Current artifacts with reviews take `readiness_only`: read the diff/discussion,
reuse retained current findings and their validation, and assess all four
dimensions. Others take `readiness_preflight` before cloud requests/builds.
The first three dimensions cannot be inferred just from the artifact's claims.
Readiness-only work never consumes another cloud request or build by itself.
The dispatcher emits `assess_readiness` for both explicit preflight and backfill,
even after an old completed no-action assessment. Saved active requests and
undisposed findings resume first; finalizing output retains publication priority.
An idle validation wait does not prevent a selected source-only assessment.
Preserve its pending validation flags, commands, receipts and request history;
assessment alone never clears that wait or authorizes approval. Reconcile missing
checks before scoring final output as a completed substantive review.
Retain previous requests/fork state; a held preflight is not a completed review.

Valid first-three holds/uncertainty park until head/discussion changes.
`-ReassessHolds` supports a bounded deliberate retry or a maintainer-provided
clarification; do not keep retrying every watchdog tick. The ordinary stale
review queue recognizes valid current readiness holds too. Final artifacts
remain candidates for lightweight live volume revalidation even if the PR
head is unchanged, since thread resolution can change independently.
Passing preflight must still resume substantive review, not park indefinitely.
Continue it in the same worker invocation when time permits; otherwise save a
concrete resumable review operation, not a delivered-review disposition.

Workers return assessments; only the coordinator attaches them using
`scripts/Set-PrReadiness.ps1` to a separate candidate file. Require
`Test-DashboardArtifacts.ps1 -RequireReadiness -Numbers <selection>` on newly
processed candidates, plus the existing finding/literal validation requirements
for retained/new review comments. Do not rewrite findings merely to add scores.
No new `hold` action; publish failed scores, evidence and `needed` fields as
dashboard metadata. Legacy absent scores mean "not assessed".

The full object belongs in items; a slim four-score summary belongs in index
rows. The modified projection, sanitizer and generators preserve both.
Never put scoring or internal routing in GitHub review/comment bodies.
Never auto-post or approve because all four are green.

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

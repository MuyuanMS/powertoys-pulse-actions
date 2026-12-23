# Artifact publication and Pulse delivery

The coordinator alone publishes. Workers return drafts and private evidence.
Canonical source is `MuyuanMS/powertoys-pulse-actions` `main`, root `data/`.
Pulse is the user-facing dashboard, not the actions repository's Pages site.

Assessment and cloud-review results publish independently. Missing/low scores
never block an otherwise validated review artifact; a review still in progress
never blocks valid preliminary scores. Reviews publish to `data/items/`;
assessments publish to `data/assessments/` through their own scoped validator
and publisher. Join only their index projections, not their payloads. A changed
review proposal digest makes final volume stale; preserve the assessment under
its actual pins and queue reassessment without dropping findings/actions.
Do not wait for both lanes, the whole batch, compilation of unrelated projects
or live deployment before committing an independently validated artifact.
Live Pulse delivery is tracked separately and is never inferred from this commit.

## Prevent upstream cross-references

The no-upstream-write boundary also covers indirect GitHub cross-references.
Before any auxiliary PR creation/edit, comment, commit or merge, validate its
final title, body/comment and commit messages with
`scripts/Assert-NoUpstreamReferences.ps1 -Title $Title -Body $Body -CommitMessages $CommitMessages`.
The guard must run before the first write, including a feature-branch push.
Use plain `PR 12345` or `microsoft/PowerToys PR 12345`, never numeric hash
references, `GH-12345`, qualified hash references or upstream PR/issue URLs.
This applies to actions publication PRs as well as fork mirrors and replies.
Canonical artifact URL fields and separately approved upstream posting are
not auxiliary metadata; do not strip their legitimate source links.
Never describe a publication as having no upstream side effects without this gate.

## Persist privately, project publicly

Save full PR state/evidence in the active private ledger and retained receipts.
`Set-PrReviewCheckpoint.ps1` archives a receipt under
`POWERTOYS_PRIVATE_REVIEW_STATE` (default
`%LOCALAPPDATA%\PowerToysPulse\review-state`) and emits neutral pending data.
It is not the full worker request ledger. The coordinator invokes it as needed;
workers never write the shared dashboard checkout.

Public PR data must not contain operational `blockers`, `workflow`,
`next_action`, fork bookkeeping, local paths or private evidence.
Never substitute a request-limit/build/service diagnostic for an author-facing
review. Preserve supported comments/actions when checkpointing unrelated work.

Review actions must request an actionable author change. Do not publish standalone
"qualified assessment", "validation scope" or "no additional change requested"
reviews as suggested actions. A standalone general finding must use the existing
implementation-ready sections (Affected code, Problem, Why it matters, Suggested
change, Verification). An incomplete review has neutral pending metadata and no
posting/approval/merge suggestion; retain its assessment and recovery notes privately.
The sanitizer and direct publication validator share this content gate, including
instructions disguised inside proposed comments or review bodies. Never bypass it
by putting operator prose into `actions.review.body_prefix`.

## Generate, sanitize, validate

Publish initial inventory before heavy work, each completed result immediately,
and other substantive transitions at the path's bounded publish interval.
No regeneration/commit on unchanged watchdog ticks.

```powershell
& "$Dashboard\emit.ps1" -AllowStaleReviewQueue
& "$Dashboard\Sanitize-ActionData.ps1"
& "$SkillRoot\scripts\Test-DashboardArtifacts.ps1" `
  -Dashboard $Dashboard -Numbers $ProcessedNumbers `
  -RequireDetailedDesign -RequireIssueContext -RequireFindingGrounding -RequireReviewQuality `
  -GroundingPath $PrivateGroundingPath -SourceRepository $PowerToysClone
& "$SkillRoot\scripts\Get-StalePrReviewQueue.ps1" -Dashboard $Dashboard -AsJson
```

`$SkillRoot` is the canonical dashboard-update skill directory.
Validate explicitly processed numbers after sanitization. For issue-only work,
omit PR grounding/source arguments when no PR finding was processed.
Missing evidence is a failure to repair, not permission to fabricate a receipt
or downgrade an unfinished suggestion to prose. Failed unrelated proposals
must not block publication of independently validated results.
Retain the PR skill's final `reviewQuality` and observed command receipt bundles
with grounding. Every new/changed postable artifact needs final body-bound
adjudication and recoverable exact-literal logs, not just public passed flags.

Verify `data/index.json`, `data/index.js` and per-number files; every completed
artifact is included in `artifact_numbers`. Preserve unrelated valid items.
Check generated content for secrets/private fields with existing validators
and sanitizer, not a claim based only on a file count.

A zero-supported-finding PR uses `review_ready` only after a substantive cloud
review, zero unresolved threads, complete context and passing exact-upstream
validation. All cloud findings may instead be conclusively disposed with
counterevidence; a zero-comment rerun is not required. Publish human `approve`
as the next action, not an automatic upstream approval, and retain actual cloud
comment counts/dispositions privately. Missing validation or unresolved defects
still require neutral pending metadata. Findings use a pinned
`post_review`/deliberate `request_changes` and a draft approval stage.
Retain valid optional/low-severity cloud feedback in that proposed review, with
honest nonblocking wording; the operator decides whether to post or approve.
A completed current-head cloud result must not end as neutral/no-action solely
because broad local builds, tests or UI checks were not run. With no remaining
valid comments, publish human `approve` under the actual claim-scoped checks,
without claiming unperformed product/runtime validation. Missing/failed cloud
analysis or actual failed required checks is not an empty successful review.
`post_review` is event `COMMENT`; inline-only output has no overall review
body. Allow PR controls only from the existing schema:
`approve`, `post_review`, `request_changes`, `trigger_ci`, `merge_pr`.
Live CI/merge controls retain their immediate confirmation/current-head gates;
the updater never executes them automatically.

## Commit and verify canonical delivery

### Scoped offline PR publication

Use `Publish-ScopedActionData.ps1` instead of full `emit.ps1` when independently
validated PR results must publish without enumerating unrelated item files or
fetching upstream metadata. This is a supported generator, not permission to
hand-edit the generated index. It requires PowerShell 7.5+ (JSON timestamps must
remain strings to preserve unrelated row content) and the same canonical `main`
guard. It supports existing PR index rows and excludes CmdPal by default. For
explicitly selected CmdPal work in an authorized normal run, pass
`-IncludeCmdPal` alongside the exact processed `-Numbers`. This opt-in does not
expand the selection or relax lifecycle, head, receipt, grounding, sanitization,
or unrelated-data preservation gates. New inventory rows and
issue generation are not artifact publication. If a validated PR lacks an index
row, use the bounded PR inventory insertion below first; never weaken the scoped
gate or run a whole-feed refresh merely to insert one PR.

This command publishes **review items**, not assessment-only updates.
Do not attach fresh scores to an old review merely to make them visible. Its
existing grounding, head, public-content and literal-suggestion gates remain
mandatory even when an independent assessment already exists.

Inputs:

- `-Numbers`: the explicit authorized, processed selection. No implicit discovery.
- `-CandidateDataPath`: a separate directory with `items/<number>.json`. Supply
  already-sanitized public PR review artifacts, including neutral corrections.
  The publisher validates, sanitizes, and validates an isolated selected-only
  copy; any sanitizer content change invalidates its receipt rather than silently
  stripping findings or manufacturing review completion.
- `-LiveMetadataPath`: a coordinator-supplied JSON array containing selected
  `number`, `headRefOid`, `title`, `updatedAt`, `isDraft`, and `labels` (objects
  with `name`). Export it from the eligible open-PR discovery. If supplied,
  `state` must be open. Drafts and non-matching heads fail closed; CmdPal labels
  also fail closed unless explicitly opted in with `-IncludeCmdPal`.
  Selected display metadata is pinned to this snapshot; no upstream calls occur.
- `-ValidationReceiptPath`: a private integrity envelope for previously successful
  strict validation. For new validations, generate it with
  `Test-DashboardArtifacts.ps1 -Numbers ... -RequireFindingGrounding
  -GroundingPath ... -SourceRepository ... -OutputReceiptPath ...` **after**
  sanitizing the separate candidates. The existing exact-head, literal-suggestion,
  public-content and grounding gates remain unchanged. Do not reread restricted
  source to obtain a receipt; retain an unavailable result privately instead.

For unchanged retained candidates, the coordinator may supply the same envelope
only after verifying the saved successful strict validation, exact-tree/literal
patch and finding-grounding evidence for the pinned head and final bodies. The
envelope binds that verified result to the public artifact, not new source
evidence. Never infer a pass from a candidate filename, hash alone, or worker
completion. Private envelope schema (do not put it in `data/`):

```json
{
  "schemaVersion": 1,
  "validator": "Test-DashboardArtifacts.ps1",
  "finding_grounding_required": true,
  "review_quality_required": true,
  "artifacts": [
    { "number": 49276, "kind": "pr", "head_sha": "<full pinned head>",
      "content_sha256": "<verified public artifact digest>" }
  ]
}
```

The coordinator's retained-result readiness array is supported for unchanged
historical content and neutral pending records, not new/changed postable content:
each selected entry must have `number`, `head_sha`, `source_updated_at`,
`status: "ready_for_publication"`, a nonempty `validation` attestation covering
the preserved evidence verification, and `candidate_sha256` (SHA256 of the exact
supplied candidate file bytes). `candidate_path` is ignored; only the explicitly
supplied candidate directory is read. This form accommodates already verified
historical receipts without rerunning source checks, rebuilding, or rewriting
their evidence. As with the envelope, the coordinator must verify the underlying
receipts; a readiness label or byte hash alone is not substantive validation.

Compute `content_sha256` using `Get-ArtifactContentDigest` from
`scripts/ArtifactValidationReceipt.ps1`, parsing candidates with
`ConvertFrom-Json -DateKind String`. Object-key ordering is canonicalized; array
order and every JSON value remain significant. This integrity envelope does not
replace the coordinator's substantive evidence verification or posting approval.

```powershell
& "$Dashboard\Publish-ScopedActionData.ps1" -Numbers $ProcessedNumbers `
  -CandidateDataPath $ValidatedCandidateData `
  -LiveMetadataPath $PinnedEligibleMetadata `
  -ValidationReceiptPath $VerifiedPublicationReceipt
```

Only selected per-number artifacts and their index rows are projected. Unselected
item bytes are never read or written; unselected row content and manifest order
are preserved. Both indexes are generated together, selected numbers enter
`artifact_numbers`, and its count is updated. Inventory timestamps, other counts
and historical impact remain unchanged: this is not a live inventory/impact
refresh or a complete-drain claim. Baseline JSON/JS disagreement, missing rows,
receipt mismatch or any failed gate leaves the target untouched. Repeated
generation is deterministic. Hold exclusive publication ownership; the generator
also detects changed index/selected-file baselines and serializes scoped writers.
Use `-ValidateOnly` for a read-only preflight through all selected gates.

Do not run the full sanitizer or a whole-feed validator afterward in a restricted
scope: those enumerate unrelated files. The scoped command already runs both
public gates for the selected artifacts. Continue the canonical commit and Pulse
delivery steps below, staging only the returned `changed_files`.

### Scoped independent assessment publication

Use `Publish-ScopedAssessmentData.ps1 -Dashboard <canonical-main>` with explicit
`-Numbers`, `-CandidateDataPath`, `-LiveMetadataPath` and
`-ValidationReceiptPath`. Candidates are `assessments/<number>.json` files in
the candidate data directory. Validate them using `Test-PrAssessment.ps1` and
keep the receipt private. Use `-ValidateOnly` before writing. The assessment
validator replaces neither review grounding nor authorization to post.

Only the selected assessment files, their index `assessment` summaries,
`assessment_numbers` and matching count may change. Review item bytes,
`artifact_numbers`, review timestamps/actions and unrelated rows stay unchanged.
Both index projections must agree. Stale input, a conflicting newer assessment,
invalid public evidence, an unbound final proposal digest or a publication race
fails closed. Preflight scores require no review artifact or retained-finding
grounding. Final volume requires the actual matching-head proposal bundle and
the complete discussion audit; pending evidence stays preflight/null.

If actual evidence disproves a current final proposal scope, first publish its
truthful neutral review correction. Then use `-FinalityWithdrawalReceiptPath`
alongside the normal strict assessment receipt to publish newer preflight/null
scores. The private JSON envelope has `schemaVersion: 1`,
`operation: withdraw_invalid_assessment_finality`, and one `assessments` record
per selected number: `number`, `head_sha`, `source_updated_at`,
`reason: unsupported_final_proposal_scope`, canonical
`existing_content_sha256`/`candidate_content_sha256` digests, and nonempty
`evidence` entries containing `path` and file `sha256`. Exact current neutral
review pins, sealed evidence, newer assessment time and both receipts are
mandatory. This withdraws an invalid claim; it never completes a review,
waives missing validation or permits ordinary final-score regression.

For migration, export validated embedded `review_readiness` without changing
the original review files. Preserve every score, rationale, agreement and
assessment timestamp, prefer a newer valid independent record, and report
conflicts rather than overwriting them. Fresh private assessments can use the
same independent path even when an old review is stale or lacks private
grounding. Verify their own current live pins and source/discussion evidence;
never claim this migration revalidates the old review.

Commit/push only the publisher's returned selected files and both indexes.
Verify remote assessment blobs, manifest membership and unchanged review blobs.
Assessment eligibility, publication safety, review validity, human posting
authority and merge approval remain distinct.

#### PR lifecycle reconciliation

From clean canonical `main`, run `Sync-PrStatus.ps1` before the initial inventory
publication. This status-only command exhaustively paginates all open PRs,
including drafts and CmdPal, checks completeness and duplicate identities, then
reconciles `data/index.json` and `data/index.js`. It removes closed/merged PRs
from the active index/manifest, inserts new/reopened PRs with neutral metadata,
and refreshes existing display fields. Every issue row, historical artifact file,
review draft, and review-evidence timestamp is preserved.

This is not a review, author-wait reassessment, issue refresh, full sanitizer run,
or Pulse deployment. `pr_inventory_updated_at` describes PR inventory only;
`generated_at` and impact are not advanced. Unchanged metadata produces no write.
Use `-ValidateOnly` for a read-only preflight. Failed/incomplete snapshots must
never be published as an empty inventory.

Stage only the returned two index files, check the diff, commit and push
`main:main` without force, then verify the remote commit and default public raw
feed against a fresh complete open-PR set. A fast-forward push guards concurrent
publication. If remote main advanced, preserve the failed attempt and regenerate
from fresh metadata on clean latest main; never rebase stale generated indexes.
The same operation can run independently every 15 minutes using the repository's
`UPDATE_PR_STATUS_PROMPT.md`, without changing the review updater schedule.

#### Bounded PR inventory insertion

`emit.ps1 -PrInventoryOnly` is a separate, offline metadata-only generator. It
reuses the full generator's live-item conversion, index row factory, counts and
JSON/JS serialization. It returns before full backlog discovery, overlays,
per-number reads, sanitization or stale-queue checks. PowerShell 7.5+ and the
canonical actions `main` guard are required. Keep exclusive publication ownership.

Supply `-Numbers` as distinct positive explicit non-CmdPal open PR numbers and
`-LiveMetadataPath` as a precise coordinator-pinned GraphQL snapshot: a single
object or array containing **exactly** those numbers, with no duplicate entries.
For every PR require actual `number`, `url`, `title`, `state: "OPEN"`,
`isDraft: false`, full 40-hex `headRefOid`, `author.login`, `authorAssociation`,
`createdAt`, `updatedAt`, and `comments.totalCount`. Dates must be timezone-qualified
ISO timestamps and updatedAt must not precede createdAt. `labels.nodes` must
contain label-name objects; `assignees.nodes` must contain login objects. Both
connections must include `pageInfo.hasNextPage: false`, even when empty. Do not
replace incomplete pages, identities or counts with unknown/empty/zero defaults.
Reviews are not discussion comments and are not added to `comments.totalCount`.

Optional `reviewDecision`, `ci_state`, and `mergeStateStatus` are passed through
the original row factory; absent readiness stays neutral/null. Do not convert
`mergeable` into `mergeStateStatus` or infer a CI pass from an unrelated rollup.
No source retrieval or upstream calls happen inside this mode.

```powershell
& "$Dashboard\emit.ps1" -PrInventoryOnly -Numbers 52291 `
  -LiveMetadataPath $PinnedPrInventorySnapshot -ValidateOnly
# After confirming the pinned snapshot and preflight:
& "$Dashboard\emit.ps1" -PrInventoryOnly -Numbers 52291 `
  -LiveMetadataPath $PinnedPrInventorySnapshot
```

Only missing selected PR rows are appended; existing rows remain unchanged.
New rows have the original generator's unprocessed metadata state: no artifact,
no review completion, no proposed action, no author-wait assertion. Only added
PR/community counts change. Historical inventory timestamps/impact, unrelated
rows, issue counts, artifact manifest/counts and every per-number file remain
untouched. Both indexes must agree before and after insertion; invalid snapshots
fail before writes, and repeated insertions are no-ops. Then run the existing
scoped artifact publisher with its separate pinned lifecycle metadata and verified
receipt. Inventory insertion alone never counts as a delivered review.

Run `Assert-CanonicalDashboardTarget.ps1` immediately before writing/committing.
Preserve concurrent remote updates; use non-destructive fast-forward/retry
instead of overwriting another publisher. Stage only this run's intended data
and index files; review staged changes, `git diff --cached --check`, commit and
push explicitly with `git push origin main:main` under existing authorization.
Do not stage skill/code changes as part of an ordinary data update.

Verify the remote commit and published item/head, then acknowledge delivery in
the private ledger. A worker finish, local artifact or push attempt is not
delivery. If publication fails, keep the validated output and retry publication,
not the cloud loop.

Normal runs/intermediate drains use `-AllowStaleReviewQueue`. Final complete
drains refresh the same scope and use `Get-StalePrReviewQueue.ps1 -FailOnStale`
(including `-ExcludeCmdPal` only for that explicit scope).
Exceptions never clear coverage. Do not force a zero queue with timestamps.

## Synchronize Pulse

After actions publication, synchronize the same canonical data into the
authorized Pulse checkout:

```powershell
$env:TRIAGE_DATA_SOURCE_DIR = Join-Path $Dashboard 'data'
node .\scripts\sync-triage-artifacts.mjs
npm run lint
npm run build
```

Use the approved preview/data-sync/deployment path. Official Pulse is
`gim-home/powertoys-pulse`: use the EMU account and a feature PR/merge under
existing approval, never direct-main writes. If an official deploy is already
authorized, dispatch `Sync + Build + Deploy to Pages` after artifacts publish.
Private validation may use the configured authorized preview repository.
Report missing authorization or failed sync separately from canonical artifact
delivery; never claim the user-facing dashboard is updated without verifying
the new item actions there.

Outlook/project synchronization is covered in `scheduled-updates.md` and does
not gate this pipeline. Upstream comments/reviews are a separate approval flow:
`Test-ReviewData.ps1` then `Publish-ApprovedReview.ps1`, never ad-hoc posting.

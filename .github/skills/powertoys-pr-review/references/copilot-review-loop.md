# Cloud review: bounded worker transitions

This is the authoritative review-loop policy. The coordinator schedules work;
it does not impose a second definition of convergence or request allowance.

## Original PR lifecycle/head gate (every round)

```powershell
$gate = .\scripts\Get-UpstreamPrReviewGate.ps1 `
  -PRNumber <upstream-number> -HeadSha <pinned-upstream-head>
```

Check on resume, after a returned cloud result and its processing, and before
another request, expensive validation or finalization.

| Gate action | Worker action |
| --- | --- |
| `stop_review` | Stop closed/merged/draft work, including obsolete polling/fixes/builds. Preserve history, safely release owned resources, notify coordinator to suppress old proposals. |
| `reconcile_updated_head` | Fetch/pin new upstream head and inspect its full diff/discussion; reassess findings, architecture and validation. Preserve request count and old evidence under its actual identity. |
| `continue_review` | Continue the assigned operation for this pinned version. |

A still-open fork never overrides upstream state. Do not wait for an obsolete
request before stopping/repinning. Never rewrite SHA fields on old evidence.
API/auth/malformed-response failures are explicit private errors; retry the
failed read with bounded backoff, not assumed-open progress.

## Resume or request

Run the saved request reader first when a request identity exists:

```powershell
.\scripts\Get-CopilotReviewStatus.ps1 -ForkRepo <fork-repo> `
  -PRNumber <fork-pr> -HeadSha <saved-fork-head> `
  -RequestedAt <saved-request-time> -AfterReviewId <saved-baseline-id> `
  -RequestsUsed <preserved-count> -AsJson
```

The reader exhausts REST review pages and matches the fork head/request/bot.
Use discovered history when an old timestamp is missing; do not invent one.
Submitted means arrived, not clean. An empty assignment is neither failure
nor success. A changed fork head requires identity reconciliation.

Only request a genuinely new round after reconciling actual requests used:

Creating a fork PR can request Copilot automatically. Reconcile that native
timeline event before a manual request, even if `requested_reviewers` is empty.
Both helpers paginate the timeline. The requester returns an existing accepted
request instead of failing or duplicating it. Resume with its actual timestamp.
When the mirror has no automatic request, no submitted review and no outstanding
native/saved request, the reader returns `NextAction: request_copilot`: execute
the requester once. Do not stay in `waiting_copilot` for a request never made.

```powershell
$request = .\scripts\Request-CopilotReview.ps1 -ForkRepo <fork-repo> `
  -PRNumber <fork-pr> -RequestsUsed <reconciled-count> -TimeoutMinutes 0
```

Persist the returned fork `HeadSha`, `RequestedAt`, `AfterReviewId`, any
`ReviewId`/`SubmittedAt`, and set the ledger's `round` to the maximum of its
preserved count and returned `RequestsUsed`. Recovery/status checks do not
increment it. Include `-StateJsonPath` when discovering resume state so requests
on older lanes/heads remain consumed.
If the command fails after submission may have occurred, recover GitHub/history
before any retry. A failed caller is not proof that no request was sent.
Re-run the reader rather than blindly repeating the requester: native pending
or accepted timeline work is resumed without another POST. If history is
temporarily unavailable or inconclusive, retain an explicit recovery hold;
do not manufacture a fresh zero-count request.

**Three total requests**, including initial request and timeout/no-analysis
attempts, across preserved lanes, sessions and upstream head changes.
The helper rejects missing/negative counts and counts >=3 before API access.
Unknown history must be reconciled, not assumed zero.

If no review has arrived, checkpoint `waiting_copilot`, return the exact
identity and release the worker/build slot. The coordinator checks at the
saved interval and resumes arrived results; no status-check re-requests.
Cloud remains required when technically supported. A confirmed file-limit or
provider refusal uses [one local pass](./local-review.md), not a terminal cloud
exception. Ordinary pending work, auth/API errors or missing tools are not
technical refusal evidence.
Readiness is independent: low, uncertain, missing or unfinished scores never
stop this request/resume path. A valid current-head review is reused rather
than requested again to add scores. Return supported drafts without waiting
for an assessor, and give the assessor their exact proposal payload.

## Assess the returned round

Read the matching review body, all its published comments and all thread
cursors. Match by review ID rather than a guessed "newer than now" timestamp.
A startup warning may accompany real comments; inspect the actual result.
A substantive Lite review is not invalid merely because it is not full-tier.
A no-analysis timeout is not a clean pass.
An actual provider refusal to review the diff/file count with no substantive
analysis selects the single local pass. Save the exact response and coverage.
A skipped file or startup warning does not invalidate
substantive review of other files: record the actual coverage gap and determine
whether it prevents the supported finding/approval, not all publication.

Before first-round fixes, follow `architecture-review.md`: trace intent and
the pinned upstream mechanism. High comment count is a hint, never a verdict.
A proven goal/design mismatch ends new requests for that head and moves to
grounded overall drafting, not a speculative reviewer-authored redesign.

For each published concern, use `finding-grounding.md` to classify:

- Upstream defect: prove the failing path and remedy; fix localized valid code.
- Review-introduced regression: repair it; never export it as an upstream flaw.
- Already addressed, unsupported or optional: preserve specific counterevidence.

After local fixes, commit only intended changes and push the review branch.
Reply to fork comments with the fix commit or evidence-based disposition and
resolve addressed/rejected threads. Never resolve an unfixed real design flaw
solely to manufacture a clean count. If thread resolution fails, keep the
actual unresolved state; minimizing a comment is not resolving its thread.

Guard each **new** topic/merge commit message and each final reply before the
write. Do not quote unsanitized bot text, original titles, issue links or
upstream qualified shorthand in replies or messages:

```powershell
$referenceGuard = '<dashboard-update-skill>\scripts\Assert-NoUpstreamReferences.ps1'
$message = 'Correct lifetime handling in the reviewed change'
& $referenceGuard -CommitMessages @($message)
git commit -m $message
if ($LASTEXITCODE -ne 0) { throw 'Topic commit failed; do not push.' }
& $referenceGuard -CommitMessages @((git log -1 --format=%B) -join "`n")
# Before sending a reply through the existing thread API:
& $referenceGuard -Body $replyBody
# Pass that exact $replyBody to the reply payload; do not append raw source text.
```

Inherited author commits are exempt from message rewriting, not a reason to
copy their unsafe text into new writes. Preserve their existing history.
Before each push, guard the recorded messages of every newly authored topic or
merge commit, including hook-added text; never scan-and-rewrite inherited commits.

Suppressed/internal candidates are advisory: inspect available important
correctness/crash/security/data-loss concerns, ignore speculative style noise.
They do not count as published comments or independently force another round.

## Choose exactly one next transition

| Condition after assessment | Next state |
| --- | --- |
| Grounded architectural flaw | Validate the supported concern, then draft; no more cloud requests for this head. |
| Valid cloud feedback remains, including optional low-severity feedback | Retain it in the proposed review, marked with its actual severity/optionality; `post_review` awaits operator approval. Do not hide it as no-action metadata. |
| Fresh substantive zero published inline comments, zero unresolved threads, no later unreviewed fixes | `building`, then final drafting. |
| Every published concern conclusively disposed with counterevidence, zero unresolved threads, no supported upstream defect or later unreviewed required code change | `building`, then human approval recommendation if exact-upstream validation and context pass. Do not request another round solely to obtain a zero-comment response. |
| Fewer than three requests used, no clean result and localized iteration remains appropriate | Push fixes, recheck upstream, request the next round. |
| Three or more used | Assess ALL saved findings, then validate/draft supported output. Never wait for a fourth/zero-comment pass. |
| Third request still in flight, less than ten minutes old | Read-only checks until it arrives or its bounded wait expires; no fourth request. |
| Third request timed out or has no analysis | `finalize_review_limit`: read all available reviews/findings once, validate and finish supported output. No repeated stale/re-request loop, invented clean result or erased findings. |
| Confirmed cloud technical inability | One local pass, normal grounding/literal quality gates, then finalization; preserve actual cloud history. |
| Actual external/API/build failure | Preserve work and exact error/remediation; coordinator repairs or independently adjudicates an exception. |

A capped timeout needs one final successful paginated read at or after its
ten-minute deadline before finalization. A pre-deadline cached status cannot
exclude a late third response. Consume a submitted third/late review first;
then finalize, without ever issuing a fourth request. If that final read fails,
retain its exact recoverable error rather than declaring the review empty.

A review with supported findings is useful output even without clean
convergence. The cap ends new requests, not the review's finalization work.
Do not drop accepted earlier-round findings because the last round is empty.

An approval recommendation requires a substantive matching-head cloud review,
all review bodies/comments assessed, zero unresolved threads, no supported
author correction, context completion and passing exact-upstream validation.
It may follow either a fresh zero-comment result or conclusive per-finding
adjudication: false positives and already-addressed concerns must have specific
source/test counterevidence. Valid optional suggestions remain visible as
proposed comments for the operator; low severity is not a reason to remove them.
The absence of a zero-comment rerun alone is not missing approval evidence.
Record the actual review IDs, original comment counts, dispositions and
validation receipts privately; never relabel a nonzero review as cloud-clean.
For a completed current-head cloud result, choose a proposed review awaiting
operator approval when valid comments remain, otherwise human `approve`.
Do not use a terminal neutral/no-action status merely because broad local
builds, tests or UI checks were not run; do not claim those checks passed.

A divergent fixed fork is not an approval-ready original PR. Required fixes
that exist only in the fork remain author findings. New unreviewed code changes,
unassessed comments, unresolved defects or failed/missing required validation
prevent approval; preserve those gaps privately with neutral pending metadata.
Never invent a defect or mislabel the explicit local fallback as cloud review. Re-request only
when useful and within the preserved allowance, not to manufacture a clean count.

## Finalize the net result

Account for every fork-only hunk relative to pinned upstream:
supported upstream correction, agent-introduced regression, rejected/optional
experiment or already upstream. Retain reasons and remove rejected experiments
with ordinary commits if needed; no shared-history reset.

Use `build-and-test.md` for focused validation and exact suggestion candidates,
then `drafting-and-posting.md` for the current diff/body format and validators.
For architectural prose, prove the concern; do not build an invented redesign.
Return the worker outcome and private receipts; the coordinator publishes.
Complete [review-quality.md](./review-quality.md) after final wording/ranges are
frozen. Missing required proof is an explicit validation hold, not "cloud stale".
If no author change survives a substantive current-head cloud review, return
the grounded human approval recommendation, never an invented review comment
or terminal `completed_no_action`. Missing/failed cloud analysis is still
pending, not a zero-comment result; actual required validation holds remain.
Return the literal final review payload and proposal digest, not a score-bearing
copy of an earlier dashboard item. The coordinator uses the existing grounded
review publisher for `data/items/` and the separate assessment publisher for
`data/assessments/`. Preserve the other lane's result and distinguish a saved
worker return from verified remote delivery. A score-only backfill does not
spend a cloud request or require revalidation of unchanged retained findings.

# PR-only drain: coordinator execution contract

Read this with the dashboard entry point. Review decisions belong to the PR
skill; this file defines dispatch, persistence and delivery only.
Do not load issue workflows, Outlook or project synchronization for this path.

## One owner, two independent queues, one publisher

Recover existing `run_id`, `owner_session_id`, scope, suite revision, workers,
requests and build owner before starting. Check actual worker/process state;
an old timestamp alone does not authorize a second owner. Preserve useful
branches, commits, receipts and request counts.

Default new PR-only drains include all areas. Use `-ExcludeCmdPal` only for an
explicit non-CmdPal scope, consistently on discovery and final verification.
Drain mode has no selection limit/deadline; it does not enable issue work.
Default six active distinct-PR review workers, explicit maximum eight; no nested
workers. Normal bounded runs use their planner's default three review workers,
not the drain default. Resume idle workers for the same PR only. Idle agents are not capacity.
Assessment has its own two-worker pool and may use a different PR selection:
normal default is three review plus two assessment workers, drain is six plus two.
These are caps, not targets: start only actual assignments, and never multiply
the pool by launching an additional worker for a PR already running in that lane.
Scores, including hold/needs_context, never stop cloud review.

Run `Get-StalePrReviewQueue.ps1 -Dashboard <canonical-main> -AsJson`.
Persist a live snapshot and one PRIVATE ledger outside public `data/`:

```json
{
  "prs": [{
    "number": 50000,
    "head_sha": "0123456789012345678901234567890123456789",
    "phase": "reviewing_findings",
    "worker_status": "idle",
    "worker_id": "known-worker",
    "round": 1,
    "next_action": "Assess saved review 123, then fix valid localized issues."
  }]
}
```

`round` means actual requests used across preserved lanes/sessions. Unknown
history must be reconciled, never initialized to zero. A live head mismatch
requires the PR skill's upstream gate and repinning, not an old-state resume.
Keep running workers outside the queue tracked until safely reconciled.

Completed current-head cloud results use the proposed-review or human-approval
outcomes in the entry point, never a new terminal neutral/no-action result.
Retain valid low-severity comments for the operator. When repairing a legacy
no-action artifact, reuse its real cloud evidence and correct the output without
another cloud request/build solely for classification.

For retained historical source-only outcomes without a completed current-head
cloud result, verify their neutral artifact delivery before recording
`phase: completed_no_action` and
`coordinator_no_action_disposition` with number, head, source activity,
`assessment_complete: true`, `outcome: no_supported_author_change`,
`clean_review: false`, `approval: false`, `assessment_evidence`, and
`artifact_delivery_receipt`. The dispatcher reports these separately as
`completed_no_action_assessments`; unchanged assessments need no repeated
finalization. They are not clean reviews or a zero-stale-queue claim. Changed
heads require repinning; changed discussion requires focused context review.

## Execute until no runnable work remains

```powershell
.\scripts\Get-PrReviewDispatchPlan.ps1 `
  -QueueJsonPath <live-queue.json> -StateJsonPath <private-ledger.json> `
  -MaxConcurrency 6 -AsJson
```

On each completion or due check: save results, execute coordinator actions,
publish newly ready results, execute assignments into free slots, then replan.
An unchanged queue never justifies idle runnable work.
Dispatch both `assignments` and `assessment_assignments`; do not serialize the
two lanes. `-AssessmentQueueJsonPath` optionally supplies a different assessment
queue. See `readiness-workflow.md` for result joins and per-lane state.

| Planner action | Execute and save |
| --- | --- |
| `reconcile_resume`, `recover_request_identity`, `reconcile_fork_head`, `reconcile_missing_review`, `reconcile_updated_head` | Worker recovers the exact existing lane/request, then resumes the PR skill. No blind re-request. |
| `check_saved_review` | Read-only paginated `Get-CopilotReviewStatus.ps1`; save actual status/IDs/time. Arrived results become `reviewing_findings`. |
| `request_copilot` | After complete history confirms no automatic/pending request, call the requester once with preserved count; save its returned identity/count. |
| `local_review_once` | Execute the PR skill's confirmed-cloud-limit fallback once for the pinned head, including known cloud findings; save coverage and `local_review.completed`, then finalize. |
| `process_review`, `investigate_architecture`, `draft_architecture_review`, `finalize_review_limit` | Worker executes the PR skill's assess/exit rules. Move supported output to `building` or `finalizing`, not another generic resume. |
| `validate` | Run only the required focused checks; retain exact-input receipts. Acquire the single build slot only when `needs_build_slot` is true; data-only checks do not wait for a compiler/guest. Then `finalizing`. |
| `finalize_artifact` | Complete grounding/schema checks, then coordinator publishes and verifies delivery. Do not leave it in finalization after successful publication. |
| `revalidate_context` | Read new same-head discussion; retain/withdraw the decision or escalate when substantive evidence warrants it. No full loop merely to renew timestamps. |
| `assess_readiness` | Separate assessment slot: score source/discussion or reuse the current review for final volume. No build slot or new cloud request for scores. Publish scores, including low scores, without altering the cloud lane's state. |
| `diagnose_cloud_wait` | Diagnose the saved request once; save `review.diagnosed_request_at` equal to its `request.requested_at`, plus evidence and next action. Continue checks or adjudicate an actual external failure. |
| `repair_blocker_evidence`, `repair_local_prerequisite`, `revalidate_operator_exception`, `publish_terminal_blocker` | Repair local work or verify a PRIVATE exception. The last name is legacy; never publish an operational blocker. |
| `reconcile_build_owner` | Check the specific owned process/lock; release only when actually finished. Never kill unrelated processes or steal a live lock. |

Coordinator actions do not occupy heavy worker slots. One exclusive compilation
at a time; do not hold it for cloud waits, inspection or drafting. Finalization
and ready validation get priority. Verify unchanged receipts rather than
rebuilding solely because a worker/context changed.

After two passes without a substantive transition, execute the missing command
or diagnose the exact failure. Do not create more planning/grant packets.
Ordinary authorized fork/local operations require no per-step permission.

### Keep shared failures from stopping independent progress

The planner's `shared_waits` groups build-slot waits by the one shared cause;
retain individual waits for exact per-PR next operations. A reserved or stalled
build slot blocks compilation only, not readiness assessment, source inspection,
cloud result processing, drafting or independently validated publication.
Use the smallest affected checks; reuse verified identical-input receipts.
Do not require application builds or E2E for every artifact type.
Record `validation.requires_build_slot: false` only when the actual saved checks
are source/parser/data-only. A missing compiler is not a barrier to these checks.
Do not silently remove genuinely required compiled/runtime validation.

Small safe edits remain suggestion-first, including optional feedback.
Never instruct workers to prefer prose merely because compilation is busy or
the operation is bounded. Ask for the minimal exact candidate and its focused
checks; put it in `needs_validation`/`waiting_validation`, preserve its head,
item IDs, literal/range and next command, and release the worker until the build
slot is available. A no-compilation assignment is a preparation operation, not
permission to mark a missing receipt as `exact_patch_validation_failed`.
A failed artifact evidence gate is not a failed compiler. Do not finalize the
same finding as prose to clear the queue. Continue independent source work and
deliver independently validated findings; genuine unsafe/out-of-diff remedies
may still use the PR skill's evidenced prose exceptions.

Diagnose a non-progressing accepted build/deployment once with its immutable
source, actual status/jobs and provider response. Keep one saved next check via
the existing schedule or callback; do not renew watchers indefinitely instead
of advancing runnable work. Cancellation needs authorization; timeout alone is
not proof of termination. If an authorized cancellation is rejected, retain the
lease and private evidence, report one shared infrastructure exception, and
continue independent work. Never release a genuinely nonterminal guest lease,
dispatch a replacement or repeatedly reopen the same diagnosed exception.
An explicitly stopped observer is not a crashed observer to auto-recover.

## Waiting is a saved request, not a stopped drain

Save `request.fork_repo`, `fork_pr`, fork `head_sha`, `requested_at` and
`after_review_id`. Save reader results under `review`: `checked_at`,
`head_matches`, `submitted`, `request_pending`, and submitted review identity.
Also save `next_action`, `cloud_unavailable`, `cloud_limitation` and
`cloud_limitation_evidence` from the reader. Set `round` to the maximum of its
saved value and returned `RequestsUsed`; polling/recovery never increments it.
Preserve `local_review.head_sha`, completion and coverage receipts across workers.
Upstream and fork heads are distinct.

Use the read-only reader, not the requester, for status. Checks default to
120 seconds, outside worker/build slots. After ten minutes and a fresh status,
the planner schedules one diagnosis per request. Time alone does not authorize
another request or prove a service failure. Inspect actual review content:
a startup warning can coexist with substantive findings.
At the third request's ten-minute deadline, perform the final read and execute
`finalize_review_limit`, not another stale wait. A late returned result is still
processed first. The cap means no new round; retain all earlier findings and
honest validation holds. Missing automatic requests use `request_copilot`.

On cloud wait or build-slot wait, persist state and release the worker.
Immediately use the slot for another PR. If every remaining PR is waiting,
confirm a real next wake, not just a promise to resume. Use an existing authorized
observer/callback; this instruction does not authorize creating schedules.
If none is available, return honest pending state with the exact next check,
not a completed drain or a fabricated automatic resume.

`needs_validation` and `waiting_validation` are validation phases, not generic
review resumes. Explicit `compilation_pending`, `current_run_pending_compilation`
or `needs_build_slot` also keeps a historical source-only no-action assessment
from completing unfinished validation. Preserve the assessment and request
count; do not request cloud again just to repair a phase.

Persist `build_owner_number` as the owning PR number, separately from
`build_owner_id` (worker/lease UUID). The dispatcher recovers the numeric field
unless explicitly overridden with `-BuildOwnerNumber`; it never parses an ID as
a PR. A build-slot wait includes `next_check_at`: arrange that real read-only
wake or retain an existing completion observer. This is not a build grant or
permission to release another owner's lease.

## Worker handoff

Pass upstream number/head, configured fork and existing lane, private saved
state/receipt locations, suite revision, assigned action and normal-run deadline
if any. Tell workers to load `powertoys-pr-review`, execute directly without
nested agents, and return its outcome contract.
Preserve the PR skill's suggestion-first policy in assignment prompts; do not
override it with blanket prose preferences. For an otherwise applicable small
edit without compiler evidence, assign candidate preparation followed by the
focused validation operation, not a prose-only completion.
Fork pushes/replies/resolution are allowed; dashboard writes and all upstream
writes are not. Do not paste this entire coordinator guide into every worker.

The coordinator saves worker results before reuse/replacement. Never mark
`worker_status: running` based only on an old agent's existence.

## Delivery and exceptions

Follow [publication.md](./publication.md). Checkpoint privately immediately;
publish completed artifacts immediately, other substantive pending changes
after two transitions or five minutes. No full generator on unchanged ticks.
Publication errors retain validated output for retry; do not restart reviews.
Record the published commit/artifact head after verifying canonical delivery.
Track review/assessment, required validation, canonical artifact publication and
live Pulse delivery separately using their actual receipts. A queued deployment
does not undo a published artifact, and a published artifact is not proof of
live delivery. Preserve unmatched delivery debt. Report these stages separately
instead of counting every affected PR as an independent review failure.
Do not make final delivery wait for every other PR or a second monitoring pass.
Use status-only lifecycle reconciliation across the complete open-PR inventory;
review-area selection does not restrict inventory membership.

Three cloud requests is a ceiling, not a target or a terminal blocker. Consume
the last saved result, adjudicate findings, run the necessary exact-input checks
and publish supported output. Do not request another review merely to obtain
zero comments, restart history on a new pass, or park a PR solely at the cap.

Local planning gaps, interrupted runnable builds and unused slots are not
external exceptions. If all supportable findings are delivered but a real
external/review-policy decision remains, independently verify and save:

```text
operator_exception:
  lane: review, head_sha, source_updated_at, category (external|review_policy),
  detail, remediation, evidence[] and verified_at
```

The planner parks matching verified exceptions, and revalidates them after
head/activity changes. It checks shape/freshness, not truth. Exceptions remain
incomplete coverage; no unsupported local fallback or fabricated finding.
Unscoped legacy exceptions must be revalidated, not blindly parked. A validation,
assessment, publication or deployment failure cannot suppress cloud processing.
Actual provider refusal to analyze a diff/file count selects the PR skill's
single local pass, not an indefinitely parked exception. A warning alongside
substantive Lite findings is not a refusal. Retain all known findings in either
case; normal quality gates and honest coverage still apply.
Low scores, request-cap exhaustion with usable findings, no zero-comment rerun,
missing broad E2E for a source-only claim, and missing review timestamps are not
reasons to park a supported artifact. Repair ordinary local errors once, preserve
the result, and refill; never require another permission/grant packet.

On cancellation, set owner/ledger `active: false`, stop the requested schedules
and owned observers, and disable automatic resume. Preserve private state and
any genuinely nonterminal lease. Do not recover deliberately stopped watchers
or invent a new wake. A later run requires explicit operator authorization.

Refresh live scope and reconcile every PR with its actual published artifact.
Only use `-FailOnStale` when no unfinished PRs/exceptions remain.
`exhausted_with_exceptions` means INCOMPLETE, never drain success.
Return one coverage table: PR/live head, delivered artifact/action, justified
author wait, excluded state, or private exact remaining exception.

## Schedule handoff

Keep the regular schedule's cadence. With no active drain it runs a bounded
all-area update INCLUDING CmdPal; with a drain it services the same owner/run.
Do not start another drain, issue batch or competing publisher.

Use completion notifications for immediate refill. If needed, keep one
five-minute drain watchdog that executes dispatch and recovers handoffs, not a
passive idle report. Persist the next check and active owner across rollover.
Stop the watchdog after the final reconciled outcome; retain the normal schedule.
Only the owning session changes its schedules.

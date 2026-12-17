# One-pass local fallback

Use only for confirmed cloud technical inability: a live GitHub `changed_files`
count above 500, or an exact matching-head Copilot refusal with no inline
analysis. `Get-CopilotReviewStatus.ps1` retains the refusal identity/body digest
and exhausts its comments. A startup warning with real comments is not a refusal.
Automatic refusal recognition is deliberately limited to an unambiguous refusal
sentence. Quoted warnings or bodies containing other analysis must be assessed,
not silently discarded; retain ambiguous provider output for explicit adjudication.
Other explicit provider limitations need the same actual service evidence and
reviewer adjudication; do not turn an auth/API failure, missing compiler,
ordinary wait, low assessment or inconvenient result into local fallback.

1. Recheck upstream lifecycle/head. Retain all request identities/counts and
   known findings. Reuse an existing valid current-head completed review.
2. Set private `phase: local_review`. Read the full pinned diff and live source,
   complete paginated discussion and scoped agreements. Include every existing
   cloud finding in independent adjudication; do not assume it is true.
3. Perform **one** local review pass covering behavior, correctness, integration,
   tests and relevant resource/security boundaries. No new cloud request,
   iterative fork fixes or repeated local review rounds. Interrupted work
   resumes the same pass. Use the existing clone/pinned source, not a new mirror
   created only to fail the cloud limit again.
4. Save a private coverage audit: upstream head/base, complete changed-file list
   and digest, inspected files/mechanisms, exclusions with reasons, discussion
   cursors and adjudications. For large changes use the complete git diff;
   REST's truncated files response is not full coverage. Generated/vendor files
   may have explicit bounded treatment; unknown omitted source is incomplete.
5. Ground each surviving claim on upstream and apply the normal final literal,
   build/test, EOL, atomic-group and editorial gates. Local provenance never
   waives proof. No build is required merely to produce an assessment.
6. Save `local_review.completed: true`, its upstream `head_sha`, coverage path,
   and exact output digest after the pass; move to validation/finalization.
   One pass per pinned head, not one pass per worker/session. A changed head
   needs a fresh scoped review, not relabeled old coverage.

Use private quality `method: local_single_pass`,
`completion_reason: cloud_unavailable` and `coverage_evidence`. State limitations
honestly in private reporting; do not claim three cloud rounds, convergence,
complete runtime validation or approval. Public comments stay normal,
self-contained author feedback, with no tool/provider diagnostics.

Supported findings may publish as review artifacts after the same quality gates.
A local-only zero-finding result is **not** `review_ready`/human-approve evidence.
Return a completed, grounded no-action disposition without an approval action;
the coordinator acknowledges it once. Incomplete source/validation stays a
specific private hold; never fabricate a defect or silently declare full coverage.
An obsolete provider assignment does not require another local pass or keep a
completed fallback parked: retain the confirmed limitation and same-head local
completion audit alongside the no-action acknowledgment. This exception does
not abandon a genuinely supported, young cloud request.

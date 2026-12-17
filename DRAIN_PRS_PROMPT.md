# Start or resume a PR-only drain

Paste into the owning update session. This is a task request, not another copy
of the skills' policy.

```text
Start/resume one PowerToys PR-only drain using canonical
MuyuanMS/powertoys-pulse-actions main.

Recover the existing owner and useful fork/worker/request state first; do not
duplicate a live run. A NEW run includes all areas, INCLUDING CmdPal.
Preserve an existing explicitly non-CmdPal scope unless I request expansion.

Fast-forward a clean dedicated main checkout, run Install-Skills.ps1 -Update,
then Install-Skills.ps1 -VerifyOnly, and reload the rewritten skill suite.
For an explicitly authorized unpublished trial, use its initializer/source-hash
receipt instead; never overwrite it with canonical-main skills.
Record its revision and update existing workers at a safe checkpoint.

Load powertoys-dashboard-update and follow its PR-only drain path. Execute
dispatch, validate and publish artifacts incrementally, and refill freed slots.
Assessment and cloud review have independent queues and parallel worker pools.
Low/missing scores never stop cloud review. Reuse valid current reviews for
scoring only; publish either lane's result and refill after a completion/wait.
Use powertoys-pr-review for each worker, not inherited old review instructions.
No issue work or nested workers. Confirmed technical cloud limitations use the
skill's single local pass, never convenience substitution or indefinite parking.

Update this session's existing schedules without duplicating them:
the regular schedule keeps its cadence and covers all areas when no drain is
active; otherwise it services this same run. Replace a passive idle monitor
with at most one five-minute drain watchdog that executes dispatch. Stop it
after the final reconciled outcome; keep the regular update schedule.

Finish with verified per-PR delivered-action coverage and Pulse delivery,
not checkpoint counts. Use -FailOnStale only for a genuinely complete scoped
drain; report exact private exceptions separately as incomplete coverage.
Fork review work and authorized artifact publication are allowed.
No writes to microsoft/PowerToys without separate explicit approval.
Explicit cancellation wins: do not recreate cancelled schedules or auto-resume.
```

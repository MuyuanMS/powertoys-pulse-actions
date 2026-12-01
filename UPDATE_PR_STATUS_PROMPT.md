# PR-status-only update

Run this in a separate session every 15 minutes. It is independent of the
six-hour review updater.

```text
Update only the PowerToys Pulse PR inventory. Do not start a review drain,
cloud reviews, builds, issue triage, notifications, or project synchronization.
Include ALL open microsoft/PowerToys PRs, including drafts and CmdPal.

Use a dedicated clean main checkout of
https://github.com/MuyuanMS/powertoys-pulse-actions. Fetch and fast-forward
origin/main without overwriting dirty files or another publisher's work.
Use scoped authentication for the authorized account; never change global
authentication or expose credentials.

Run pwsh -NoProfile -File .\Sync-PrStatus.ps1. This exhaustively paginates
GitHub, verifies completeness, removes closed/merged PRs from the active
inventory, inserts newly opened/reopened PRs, and updates display metadata.
It preserves issue rows, review decisions/drafts, historical artifacts,
private review state, and lifetime cloud-request histories. It does not mark
any review complete or refresh review-evidence timestamps.

If unchanged, do not commit or deploy. Otherwise confirm that ONLY
data/index.json and data/index.js changed and agree, run
git diff --check, stage only those two files, commit and push main:main
without force. Include the required Copilot commit trailers. A normal
fast-forward push is the publication concurrency guard. If the remote
advanced, do NOT rebase or merge the old generated indexes: preserve the
failed attempt, start from clean latest main, collect a fresh snapshot, and
regenerate before retrying (at most three attempts this tick).

Verify the remote main commit and the public raw index content, including
equality of inventory PR numbers with a fresh complete GitHub open-PR set.
On a race, re-run the status refresh rather than fabricating a clean result.
Report open count, inserted/removed counts, publication commit or exact error.
Do not invoke emit.ps1 full mode, sanitizer sweeps, review workers, or Pulse
deployment: the PR page reads the canonical feed directly. Do not post or
modify anything in microsoft/PowerToys. Never alter the six-hour schedule.
Do not launch apps or interact with the shared desktop.
```

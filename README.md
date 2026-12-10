# PowerToys Pulse actions

Public, reusable Copilot skill suite for maintaining the action-oriented layer
inside PowerToys Pulse. This repository is also the canonical static artifact
transport; Pulse is the user-facing dashboard.

The updater is an orchestrator and requires all four checked-in skills:

| Skill | Responsibility |
| --- | --- |
| `powertoys-dashboard-update` | Freshness queue, orchestration, artifact generation, project sync, publication |
| `powertoys-pr-review` | Context review, fork review loop, local build, proposed upstream review |
| `powertoys-issue-to-design` | Bug judgment, investigation, adversary-reviewed implementation design |
| `powertoys-design-to-pr` | Approved design to reviewed and build-verified fork PR |

The installer also includes **`powertoys-pr-auto-post`**, an independent consumer
of current canonical PR drafts. It scores proposals in five dimensions and can
post only high-confidence `COMMENT` reviews under a separately authorized
operator account. It never runs the updater or writes dashboard data. See
[`AUTO_POST_SETUP_PROMPT.md`](./AUTO_POST_SETUP_PROMPT.md) for a copyable
second-machine setup prompt and the skill's evidence and posting boundaries.

## Install

```powershell
git clone https://github.com/MuyuanMS/powertoys-pulse-actions.git
pwsh -NoProfile -File .\powertoys-pulse-actions\Install-Skills.ps1
```

Use `-Update` to replace previously installed copies:

```powershell
pwsh -NoProfile -File .\powertoys-pulse-actions\Install-Skills.ps1 -Update
pwsh -NoProfile -File .\powertoys-pulse-actions\Install-Skills.ps1 -VerifyOnly
```

Updates back up existing installations outside the skills directory and verify
every file of the four producer skills and independent auto-post skill. `-VerifyOnly` refuses stale or extra local
overrides without modifying the installation.

Repository-level use is also supported: copy the skill directories from
`.github/skills` into another repository's `.github/skills`.

## Prerequisites

- GitHub Copilot CLI with skill support
- Git, GitHub CLI, and PowerShell 7
- Read access to `microsoft/PowerToys`
- Write access to the operator's PowerToys fork and dashboard repository
- Copilot code review/coding-agent access on the fork
- Microsoft project permissions when project synchronization is required
- PowerToys local build prerequisites for full PR validation

No token or account-specific local configuration is stored in this repository.

## Publish only selected, validated PR artifacts

`Publish-ScopedActionData.ps1` is an offline alternative to full `emit.ps1` when
unrelated backlog items must not be traversed. It requires PowerShell 7.5+, a
canonical actions `main` checkout, explicit existing non-CmdPal PR numbers,
separate public candidates, pinned eligible live metadata, and private strict
validation receipts. It never calls upstream APIs, reads unselected item files,
or marks a drain complete. See the [scoped publication contract](./.github/skills/powertoys-dashboard-update/references/publication.md#scoped-offline-pr-publication).

```powershell
.\Publish-ScopedActionData.ps1 -Numbers 49276,51102 `
  -CandidateDataPath C:\validated-candidates\data `
  -LiveMetadataPath C:\review-evidence\eligible-live-metadata.json `
  -ValidationReceiptPath C:\review-evidence\publication-receipt.json
```

This generates local data only; commit, push, Pulse sync and upstream posting
remain separate coordinator operations. Focused offline regression tests:
`pwsh -NoProfile -File .\tests\Test-ScopedActionData.ps1`.

If a validated PR has no index row, first use the bounded metadata-only mode:

```powershell
.\emit.ps1 -PrInventoryOnly -Numbers 52291 -LiveMetadataPath C:\review-evidence\pr-inventory.private.json
```

Supply a complete, pinned GraphQL snapshot as specified in the
[inventory insertion contract](./.github/skills/powertoys-dashboard-update/references/publication.md#bounded-pr-inventory-insertion).
Add `-ValidateOnly` for preflight. It reuses the full generator's row factory but
inserts only missing selected PR metadata, without fetching the backlog, touching
item files, or claiming review completion. Then use the scoped publisher above.
Focused tests: `pwsh -NoProfile -File .\tests\Test-PrInventory.ps1`.

## Publish assessments independently

PR readiness lives in `data/assessments/<number>.json`, separate from cloud
review items. Each file retains its own head, discussion timestamp, evidence,
four scores and decision. The index declares `assessment_numbers` and projects
each PR's score summary in `assessment`; old embedded `review_readiness` is a
read-only compatibility fallback.

Use `Set-PrAssessment.ps1` to prepare a public candidate,
`Test-PrAssessment.ps1` to validate it, and
`Publish-ScopedAssessmentData.ps1 -Dashboard <canonical-main>` to publish only
explicitly selected assessments and matching indexes. See the
[independent publication contract](./.github/skills/powertoys-dashboard-update/references/publication.md#scoped-independent-assessment-publication)
for pinned live metadata and private receipts. Preflight publication does not
revalidate or rewrite old review findings; final volume still binds to the
actual matching-head proposal bundle and complete feedback evidence.

A current assessment can coexist with a stale review. Scores never refresh
review evidence or authorize posting, approval or merge. Migration preserves
original assessment pins/timestamps and every review item byte. Updating this
data does not deploy Pulse; its independent reader must also be released.

## Refresh PR status without running reviews

From a clean canonical `main` checkout, run:

```powershell
.\Sync-PrStatus.ps1
```

This reconciles the complete open-PR inventory, including drafts and CmdPal,
using paginated GitHub metadata. It removes closed/merged PRs from the active
index and adds new/reopened PRs without touching any per-number artifact or
issue row. Existing review fields and evidence timestamps remain unchanged.
Incomplete, duplicate, stale, or inconsistent snapshots fail without writing.
`-ValidateOnly` performs a read-only preflight; unchanged snapshots are no-ops.
Only `data/index.json` and `data/index.js` can change. Commit/push and remote
verification remain separate; never rebase stale generated indexes over another
publisher's changes.

Use [`UPDATE_PR_STATUS_PROMPT.md`](./UPDATE_PR_STATUS_PROMPT.md) in a separate
15-minute session/schedule. No review work, upstream writes, or Pulse deployment
is needed: the PR page reads the canonical feed directly. Already-open browser
tabs must reload the feed to see a new snapshot. Focused offline regressions:
`pwsh -NoProfile -File .\tests\Test-PrStatus.ps1`.

## Download a PR CI installer only

The public Azure build service supports individual-file downloads. This helper
downloads the chosen installer and its SHA256 file, **not** the roughly 20 GB
architecture artifact. No Azure or GitHub token is required:

```powershell
.\Get-PrCiInstaller.ps1 -PrNumber 51599 -Architecture x64 -Scope User -Destination C:\Temp\pr51599
```

It resolves the current PR head, selects a successful matching merge build, obtains
the exact filename from that build's staging logs, and verifies the downloaded
hash. `-Scope Machine` selects the all-users installer; `-Architecture ARM64`
selects ARM64. Existing files are never overwritten. For an explicitly pinned
historical build, supply both `-BuildId` and `-ExpectedHead`.

The JSON receipt records the source head, synthetic merge SHA, build URL, file
size, hash and signature status. Integrity is **not** E2E readiness: unsigned CI
packages can fail authenticated Settings IPC and MSIX registration. The helper
does not install, add certificates, or change the dashboard's source-build E2E
workflow.

## Dashboard update prompt

The same prompt is available as
[`UPDATE_DASHBOARD_PROMPT.md`](./UPDATE_DASHBOARD_PROMPT.md) and from the
dashboard's **Copy update prompt** button.

```text
Update the PowerToys maintenance dashboard end-to-end. Work autonomously until
the dashboard data is regenerated, validated, committed, pushed, and the
deployment is verified.

First confirm gh/git/PowerShell and GitHub authentication. Check that
powertoys-dashboard-update, powertoys-pr-review, powertoys-issue-to-design, and
powertoys-design-to-pr exist in `.github/skills` or `$HOME/.copilot/skills`.
On every run, fetch and fast-forward a clean canonical main checkout of
https://github.com/MuyuanMS/powertoys-pulse-actions and run its
Install-Skills.ps1 -Update. Read the current skill entry points and references;
do not reuse an older in-memory prompt. Stop on dirty/divergent state instead
of overwriting work. Follow the complete UPDATE_DASHBOARD_PROMPT.md from that
checkout; production action data always comes from main.

Locate or clone https://github.com/MuyuanMS/powertoys-pulse-actions and the
PowerToys Pulse repository or private preview branch you are authorized to
update. Run powertoys-dashboard-update from the skills repository root as the
orchestrator. Follow all
freshness, dependency, validation, publication, and approval rules. Inventory
every eligible PR, then process a resumable normal-mode batch of at most
sixteen stale PRs with at most three concurrent workers and a 50-minute cap;
judge every new or changed bug issue; run the bounded highest-confidence issue
batch through detailed design;
preserve existing fork work; publish the inventory and completed artifacts,
synchronize them into Pulse, and validate/deploy the approved Pulse preview.

PR workers release their slot when they reach an external Copilot-review wait.
The updater checkpoints that stage in `data/items/<number>.json` and resumes it
on a later scheduler pass instead of spending the session polling. Progress is
published after two stage transitions, eight minutes, or a completed artifact.
When `POWERTOYS_DASHBOARD_DRAIN_QUEUE=1` is explicitly requested, the updater
removes PR and issue-design selection caps, uses up to six PR workers, has no
run deadline, and publishes at least every five minutes while work remains.

Never post or modify anything in microsoft/PowerToys without explicit human
approval. At completion report coverage, issue judgments/designs, workflow
state, board counts, deployment URL, and whether any upstream action occurred.
```

For the complete copyable version, use
[`UPDATE_DASHBOARD_PROMPT.md`](./UPDATE_DASHBOARD_PROMPT.md).

For recovering a stalled PR-only drain outside Command Palette, use
[`DRAIN_PRS_PROMPT.md`](./DRAIN_PRS_PROMPT.md) in the owning session. It also
repairs the schedule handoff: regular updates include CmdPal when no drain is
active; active-drain ticks dispatch existing work without starting a duplicate.

## Feedback

Dashboard action feedback is stored as GitHub Issues in this repository.
Use the dashboard's thumbs-up/down controls or
[open feedback manually](https://github.com/MuyuanMS/powertoys-pulse-actions/issues/new?template=action-feedback.yml).

## Action data

The updater stores the shared dashboard feed in this repository:

- `data/index.json` and `data/index.js` contain the generated manifest.
- `data/items/<number>.json` contains each issue or PR judgment and action.
- `emit.ps1` regenerates the manifest while preserving worker artifacts.
- `Sanitize-ActionData.ps1` removes internal-only fields and local paths before
  publication.

Pulse synchronizes from:
`https://raw.githubusercontent.com/MuyuanMS/powertoys-pulse-actions/main/data`.

## Validation

```powershell
pwsh -NoProfile -File .\Test-SkillSuite.ps1
pwsh -NoProfile -File .\.github\skills\powertoys-pr-review\tests\Test-ReviewPayloads.ps1
```

Generated action data belongs only in the repository-root `data/` directory.
The packaged `.github/skills` directories must not contain generated artifacts,
credentials, approval decisions, or machine-specific run state.

## GitHub Actions automation

The repository includes two deliberately bounded workflows:

- **Refresh dashboard action data** runs a read-only inventory at 05:30 and
  17:30 UTC and can also be dispatched manually. The inventory reports live PR
  and issue counts, recent activity, and current published coverage without
  modifying repository data. Manual **refresh** mode regenerates and sanitizes
  the feed, validates it, and opens or updates
  `automation/dashboard-data-refresh`.
- **Sync an upstream issue mirror** is manual-only. Its default dry-run mode
  demonstrates which mirror would be created or updated without needing a
  cross-repository credential. Selecting **Apply changes** idempotently creates
  or refreshes a fork-side issue. It copies only public source metadata and a
  source link, not the full upstream discussion.

The mirror workflow requires the repository secret `MIRROR_GITHUB_TOKEN`.
Prefer a narrowly installed GitHub App. A fine-grained token is also supported
when it is limited to **Metadata: read** and **Issues: write** on the selected
target repository. Do not use a classic token. The standard workflow
`GITHUB_TOKEN` cannot write to another repository.

Full dashboard publication requires `DASHBOARD_READ_TOKEN`, because the
repository-scoped `GITHUB_TOKEN` cannot reliably enumerate the complete
cross-organization issue history. Configure it as a read-only fine-grained
token for public `microsoft/PowerToys` metadata. Full refresh mode also checks
that generated item and PR counts remain within 80% of the previous published
inventory before it can create a data PR.

AI-assisted judgments can be added as a separate bounded worker after the
deterministic refresh is proven stable. Keep AI output behind
`Test-DashboardArtifacts.ps1`, set explicit batch/time/credit limits, and never
grant that worker permission to post reviews, comments, merges, or CI commands
to `microsoft/PowerToys`.

The inventory workflow runs `Test-SkillSuite.ps1`, which validates the
published manifest, public-action taxonomy, sanitization, and script syntax. A
future AI/review worker must additionally call `Test-DashboardArtifacts.ps1`
with the exact issue or PR numbers it processed. Historical artifacts are not
reclassified as newly processed merely because the sanitizer touched them.

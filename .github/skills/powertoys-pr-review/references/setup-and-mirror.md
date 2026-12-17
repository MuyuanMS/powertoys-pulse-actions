# Setup & Mirror (Steps 0–2c)

The mirroring engine. In **self-check mode** skip Steps 1–2c — you already own the branch; build and review in the author's own worktree.

## Step 0: Resume check

A review may have been interrupted partway through. **Before mirroring, detect whether this skill already ran on PR `N` and pick up from where it stopped** instead of starting over (re-mirroring would clobber commits/replies from the prior run). Skip this step in self-check mode.

Run the bundled read-only discovery first:

Before acting on that discovery, check the original upstream PR with
`Get-UpstreamPrReviewGate.ps1 -PRNumber N -HeadSha <saved-upstream-head>`.
For fresh work, read and pin the original head first. Closed, merged or draft
PRs stop; a changed head is reconciled before continuing the prior fork loop.
This gate applies in self-check mode too. See the per-round lifecycle/head
contract in `copilot-review-loop.md`; preserve consumed request counts.

```powershell
./scripts/Get-ReviewResumeState.ps1 -PRNumber N -AsJson
```

For a batch, pass every number in one call. Discovery is account-independent: it resolves the authenticated teammate's own PowerToys repository and finds durable `pr-iterate/<number>` branches, review PRs, local worktrees, Copilot review timestamps, commits, and unresolved threads. Follow its `resumeAction`; do not re-mirror an existing branch.

Discovery never switches the shared host's global GitHub account. If the
active identity cannot write the chosen personal fork, supply an authorized
process-local `GH_TOKEN` or select a writable `POWERTOYS_FORK_REPO`, then retry
discovery. This is a repairable authentication/configuration error, not a
terminal PR exception or permission to create another mirror automatically.

For a saved outstanding request, also run `Get-CopilotReviewStatus.ps1` with its
fork PR, fork `HeadSha`, original `RequestedAt` and optional `AfterReviewId`.
This read-only check traverses all review pages. Consume an arrived result
before changing the branch or requesting again; an empty assignment is not
proof of absence. See [the review loop](./copilot-review-loop.md#resume-or-request).

**0a. Detect prior artifacts** for PR `N`:

```powershell
# Fork PR mirrored for this PR? (Step 1 creates a "[PR N] ..." PR in the fork)
gh pr list --repo <FORK_REPO> --state all --search "[PR N] in:title" --json number,title,state,headRefName,url

# Fork branch pushed? (Step 1 pushes pr-iterate/N to the fork)
gh api "repos/<FORK_REPO>/git/ref/heads/pr-iterate/N" --jq '.ref' 2>$null

# Local worktree already created for the branch? (Step 2)
git -C <CLONE_PATH> worktree list | Select-String "pr-iterate/N"
```

If a fork PR exists, use [scripts/Get-UnresolvedCopilotThreads.ps1](../scripts/Get-UnresolvedCopilotThreads.ps1) to count all unresolved Copilot threads. Zero is necessary but insufficient for a clean result: require a fresh submitted review on the exact fork head, inspect that review's findings, and validate the build. Cap/architectural drafts follow the worker outcome contract instead.

**0b. Classify the prior state and jump** (state it to the user first, e.g. "Found an existing fork PR 123 for PR N with 2 unresolved Copilot threads — resuming the review loop"):

| Prior state | Evidence | Resume at |
| --- | --- | --- |
| **None** | No `[PR N]` fork PR and no `pr-iterate/N` fork branch | Step 1 (fresh mirror) |
| **Branch pushed, no fork PR** | `pr-iterate/N` ref exists, no `[PR N]` PR | Step 1 (create the fork PR from the existing branch) |
| **Fork PR exists, no local worktree** | `[PR N]` PR exists, `git worktree list` has no `pr-iterate/N` | Step 2 (create worktree), then re-sync per Step 2b and verify scope |
| **Worktree exists, no validation plan** | Worktree is present but the checkpoint has no saved focused commands | Step 2b (re-sync) → Step 2c (verify scope) → Step 3 (derive and save the plan) |
| **Request cap or grounded design exit** | Consumed allowance or current-head `architecture.changes_required` | Consume saved results, validate and draft supported findings; no further cloud requests |
| **Review request pending or loop unfinished** | A saved Copilot request is pending, there are unresolved threads, or newest commit post-dates newest Copilot review | Step 4 (resume/check the saved request) or Step 5/6 (continue the loop); do not build while waiting |
| **Loop clean, not yet built** | Fresh zero-comment review, zero unresolved threads, no passing build for the converged head | Step 7 (run the saved plan under the build lock) |
| **Loop clean and built** | Fresh zero-comment review, zero unresolved threads, passing build for the exact converged head | Step 8–9 (summarize + draft the review) |
| **Cloud findings conclusively disposed** | Substantive matching-head review, per-finding counterevidence, zero unresolved threads, no remaining author correction or unreviewed required fix | Step 7 if exact-upstream validation is missing; otherwise Step 8–9 with a human approval next action. No zero-comment rerun required. |

Across sessions, verify exact-tree validation receipts and retained logs before
drafting; reuse unchanged passing inputs per `build-and-test.md`, otherwise
rebuild. Build claims and old dashboard payloads alone are not durable evidence.
Do not build an obsolete pre-review head just to populate the checkpoint.
Preserve the validation plan and code/review traces, then regenerate
schema-version-2 `review-data.json` from the current head.

**0c. Verify scope before changing the branch.** Check the pinned upstream head
and saved base/scope. Reuse an unchanged valid lane; a resume alone is not a
reason to rebase, invalidate a pending request or rebuild. If the actual
upstream head/base requires mirror recovery, preserve history and use Step 2's
sync/merge/scope checks. The coordinator syncs shared fork main once, not each
worker independently. Do not guess through unresolved merge conflicts.

For teammates migrating from an older skill version, follow [migration-and-resume.md](./migration-and-resume.md). Never publish an old decisions file; regenerate and reapprove the validated public payload.

### Recovery when fork main cannot be safely synchronized

If fork `main` has private/divergent history or policy forbids changing it,
do not turn base synchronization into a permanent operator-approval loop.
The normal-main instructions below apply only when that synchronization is
safe and authorized. Otherwise, use isolated review feature branches with
an exact upstream base, leaving remote main and dirty shared worktrees intact.

Under the operator's fork-work authorization, fetch the pinned upstream base
and head, preserve the existing fork branch, create a uniquely named
`review-base/<N>-<sha>` branch at the upstream base and a corresponding
review head in a clean worktree. Carry forward only adjudicated review fixes;
do not replace existing history or transfer old-head validation. Push these
feature refs normally, without force, and reuse an existing compatible review
PR or create one isolated recovery PR when necessary. Sanitize references.
Verify the fork base/head and changed-file scope before requesting review.
Avoid changing the base and head of a live PR in separate steps that briefly
expose a broad unrelated diff to automation. Record the superseded lane and
request identities so subsequent resumes do not duplicate it. Ask only for
genuine ambiguous product/conflict decisions or missing permissions, not for
ordinary feature-branch creation already authorized by the operator.

## Step 1: Mirror the PR

Given PR number `N` from `microsoft/PowerToys`:

1. Fetch PR details: `gh pr view N --repo microsoft/PowerToys --json title,body,headRefName,headRepository,headRepositoryOwner,number,commits,files`
2. Fetch linked issue(s): parse issue references from the body, then `gh issue view <issue_number> --repo microsoft/PowerToys --json title,body`.
3. Create the same branch in the fork:
   ```powershell
   git fetch origin pull/N/head:pr-iterate/N
   git push <FORK_REMOTE> pr-iterate/N
   ```
4. Create a PR in the fork (`<FORK_REPO>`):
   - **Title**: `[PR N] <sanitized title>` (number without `#`); sanitize the original title too.
   - **Description**: a sanitized summary of the original description and linked issue(s). Replace hash/GH references and qualified shorthand with plain text like "PR 12345"; replace upstream links/autolinks with plain descriptions. Do not copy raw bodies. Add `> Mirrored from microsoft/PowerToys PR N for review iteration`.
   - Base branch: `main`.
   - **Label**: apply `pr-review` so this skill's fork PRs are distinguishable from those created by other skills (e.g. `powertoys-issue-to-pr`) in the same fork. Ensure the label exists first (idempotent):
   ```powershell
   $referenceGuard = '<dashboard-update-skill>\scripts\Assert-NoUpstreamReferences.ps1'
   $mirrorTitle = '[PR N] <sanitized title>'
   $mirrorBody = '<sanitized description>'
   & $referenceGuard -Title $mirrorTitle -Body $mirrorBody
   gh label create pr-review --repo <FORK_REPO> --color 1D76DB --description "Fork PR created by the powertoys-pr-review skill" --force
   gh pr create --repo <FORK_REPO> --head pr-iterate/N --base main --title $mirrorTitle --body $mirrorBody --label pr-review
   ```

> Never use `#<number>` in a fork PR title/body — it notifies the upstream thread. Use plain numbers.

This boundary also applies to fork comments, commit messages and auxiliary
publication PRs. Before writing or pushing, run the sibling dashboard-update
skill's `scripts/Assert-NoUpstreamReferences.ps1` on the final title,
body/comment and commit messages. It rejects numeric hash references,
`GH-<number>`, qualified upstream commit shorthand and upstream URLs
(including API links and autolinks). A source URL belongs in private
evidence or the canonical artifact, not auxiliary GitHub metadata.
Guard the exact final values at every write, including later title/body edits,
replies, close comments and each newly authored topic commit message. This
does not authorize rewriting inherited author commits: retain their messages
and history unchanged. Do not amend/rebase inherited history to remove references.

## Step 2: Create local worktree

1. `cd <CLONE_PATH>`
2. Sync the clone's main with upstream first, then push it to the fork using
   [scripts/Sync-ForkMain.ps1](../scripts/Sync-ForkMain.ps1). It stops on each
   failed native operation; do not continue a failed fetch/checkout/fast-forward
   with an unconditional push:
   ```powershell
   & '<review-skill>\scripts\Sync-ForkMain.ps1' -ClonePath <CLONE_PATH> -ForkRemote <FORK_REMOTE>
   ```
3. Create the worktree with the repo's existing script:
   ```powershell
   .\tools\build\New-WorktreeFromBranch.ps1 -Branch pr-iterate/N
   ```
4. Note the worktree path from the output (typically `C:\PowerToys-XXXX`).
5. Initialize submodules in the new worktree:
   ```powershell
   cd <worktree-path>
   git submodule update --init --recursive
   ```

## Step 2b: Safely synchronize a stale PR branch

Before a new lane's build or review, verify its base and changed-file scope.
Reuse an unchanged valid lane on resume; do not invalidate an outstanding
request just to refresh main. When synchronization is actually required,
preserve inherited author history and all existing review commits.

1. Fetch and merge in the worktree, using a guarded new merge message:
   ```powershell
   cd <worktree-path>
   git fetch origin main
   if ($LASTEXITCODE -ne 0) { throw 'Fetch failed; do not merge or push.' }
   $syncMessage = 'Synchronize review branch with upstream main'
   & $referenceGuard -CommitMessages @($syncMessage)
   git merge origin/main -m $syncMessage
   if ($LASTEXITCODE -ne 0) { throw 'Merge incomplete; resolve before pushing.' }
   ```
2. If the merge conflicts:
   - **Resolve if confident** — you understand both sides and can preserve the PR's intent plus main's changes, regardless of file count.
   - **Stop if uncertain** — if any conflict needs a design decision you cannot make confidently, **stop and ask the user**, explaining the conflict and the decision needed.
   - Guard the final merge message before completing the merge commit.
3. Update submodules after merge: `git submodule update --init --recursive`.
4. Push normally; never force-push or rewrite inherited author history:
   ```powershell
   git push <FORK_REMOTE> pr-iterate/N
   ```
   If the remote advanced, fetch and reconcile without discarding its commits.
   Use an isolated recovery lane above if shared main cannot be updated safely.
5. **Re-sync the fork's main** if its base remains stale and the update is safe:
   ```powershell
   cd <CLONE_PATH>
   git push <FORK_REMOTE> main
   ```
   Without this, the fork PR diff includes every commit between old-main and new-main as "changed files".

## Step 2c: Validate the fork PR diff matches the original scope

Prevents meaningless Copilot reviews caused by diff bloat. After synchronization and push, the fork PR diff may include hundreds of unrelated files if the fork's `main` is behind upstream.

1. Get the original PR's changed files (ground truth): `gh pr view N --repo microsoft/PowerToys --json files --jq '.files[].path'`.
2. Get the fork PR's changed files: `gh pr view <fork_pr_number> --repo <FORK_REPO> --json files --jq '.files[].path'`.
3. The fork PR should contain **only** files from the original PR (possibly fewer if conflicts were resolved differently, but never MORE unrelated files).
4. **If the fork PR has significantly more files** (e.g., 10+ extra files not in the original):
   a. Sync the fork's main (run [Sync-ForkMain.ps1](../scripts/Sync-ForkMain.ps1)).
   b. If replacement is required, guard the final close comment with `& $referenceGuard -Body $closeComment`, then close the stale fork PR with `gh pr close <fork_pr_number> --repo <FORK_REPO> --comment $closeComment`.
   c. Preserve the existing branch; push the synchronized branch normally or use a new isolated recovery branch. Never force-push inherited history.
   d. Create a new fork PR against the now-synced main (Step 1's `gh pr create`, including `--label pr-review`).
   e. Re-validate: repeat 1–3.
5. Once the diff is validated, derive and checkpoint the focused validation
   plan (Step 3), then request Copilot (Step 4) without a pre-review build.

**Why this matters:** Copilot reviews ALL files in the PR diff. If the fork PR shows 110 files changed when the original touches 3, Copilot wastes its review capacity on unrelated code and produces useless comments.

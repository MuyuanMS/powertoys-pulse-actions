# Drafting & Posting (Steps 9–10)

Everything here is **drafted only** and posted only after Step 10 approval.

## Step 9: Draft the review (context + code)

Immediately before finalizing drafts, run `Get-UpstreamPrReviewGate.ps1`
against the original PR and pinned upstream head. Stop if closed/merged/draft;
reconcile and revalidate new commits instead of exporting old-head findings.
This also applies to architectural early exit and request-cap drafts.

The drafted review combines the **Phase 0 context/process findings** and the **code findings** into the set of actions a maintainer would take. Depending on Phase 0's disposition (0e), the review may be primarily a request for missing context (demo/CLA/validation), a close/redirect (duplicate/superseded/compound-quality), a code-suggestion set, or a combination.

> **Gate — adjudicated completion or a grounded exit.** Approval-ready requires substantive matching-head cloud evidence, all findings conclusively disposed (which may be a zero-comment review), zero unresolved threads and required exact-upstream validation. Do not require another zero-comment request once existing findings are conclusively disposed. The request cap, architectural exit and confirmed-cloud-unavailable [single local pass](./local-review.md) permit independently grounded drafts without cloud convergence, never invented approval or discarded findings. Literal suggestions still require exact-patch validation.

**9a. Draft the context actions (from Phase 0), community PRs only.** Use the per-gate reply templates in [phase0-context-review.md](./phase0-context-review.md#reply-templates-per-gate). Batch multiple asks into one comment, lead with thanks, and only ask for things the author actually owes (0b). For members/collaborators/bots, skip 9a.

**9b. Draft the code suggestion comments.** These will be posted publicly on the original PR and seen by the author, maintainers, and community. They must be clear, professional, and educational.

Quality guidelines:
- First complete [upstream finding grounding](./finding-grounding.md). Every
  claimed defect needs exact upstream evidence and a contradiction check,
  including when expanding an old general comment. Do not promote a
  review-introduced regression, optional optimization or already-fixed behavior.
- Write as a senior reviewer helping a contributor improve their PR.
- Explain the *reasoning*, not just what to change.
- Mention the observable symptom or user-facing impact (e.g., "users would see '1 minutes ago', which is grammatically incorrect").
- If the fix removes code, explain why it is safe. If it is structural, briefly explain the design choice.
- Keep a respectful, collaborative tone.
- Keep public comments self-contained. Never mention a fork repository, fork PR, worktree, internal review loop, or private validation provenance.
- Complete [final quality adjudication](./review-quality.md), including exact
  literal command receipts. Revalidate edits to final prose or context before
  publication; a dashboard edit cannot inherit the original wording's proof.
- Retain valid optional/low-severity cloud comments in the proposed review.
  Label them nonblocking and request a concrete improvement without inventing
  product harm or repeating unsupported mandatory wording. The operator decides
  whether to post the draft or approve the PR; do not suppress it as neutral.

### Format for each suggestion comment

````markdown
### <Concise title of the issue>

**Severity:** `low` | `medium` | `high` | `critical`

<2-4 sentences: (1) what the problem is, with user-facing symptom if applicable;
(2) why it happens (root cause); (3) what the fix does.>

```suggestion
<corrected code lines>
```

<Optional: 1 sentence noting related changes needed in other files.>
````

**Severity definitions:**
- **`critical`** — proven security-boundary violation, unrecoverable data loss, or widespread unavailability; explain reachable preconditions and broad impact, not merely a plausible crash.
- **`high`** — a common crash or major regression, a significant logic error, or a substantial resource leak with demonstrated impact.
- **`medium`** — a correctness issue in edge cases, missing validation, or poor error handling.
- **`low`** — style, naming, minor optimization, or defensive coding.

### Confidence for each finding

Store confidence as review metadata beside each public item, never inside its
author-facing `body`:

```jsonc
"confidence": {
  "score": 92,
  "rationale": "The failing branch is directly exercised by the changed code and the replacement matches the existing lifetime pattern."
}
```

- Score **85–100**: high confidence — direct code-path evidence, reproducible
  behavior, or an established repository invariant.
- Score **70–84**: medium confidence — strong evidence with one meaningful
  assumption or environment-dependent edge.
- Score **50–69**: low confidence — plausible concern that needs maintainer
  confirmation before posting.
- Below **50**: do not propose it publicly; keep it only in `internalEvidence`
  or investigate further.

Confidence answers “how likely is this finding valid and necessary to
address?” Severity answers “how harmful is the problem if valid?” Do not
inflate confidence merely because severity is high. Keep the rationale
specific and evidence-based. The approval dashboards may display confidence,
but the publisher must send only the author-facing body so the PR author never
sees the score or rationale.

### Good example

````markdown
### Singular/plural forms for relative time labels

**Severity:** `medium`

When the count is exactly 1, the current code produces grammatically incorrect
output like "1 minutes ago" because the format strings are unconditionally plural.
This adds a branch for the singular case, using dedicated resource strings that
avoid the `{0}` placeholder entirely.

```suggestion
<code>
```

> Note: this suggestion requires matching singular resource strings in the resource
> files — see companion suggestions on those files.
````

A one-line "Add singular form." with a bare suggestion block is **too terse** — always explain the why.

### Multi-suggestion line-shift safety

When posting **multiple suggestions on the same file**, applying them one at a time shifts line numbers, so a later suggestion can target stale lines and produce broken code. To prevent this:

1. **Combine only interdependent edits.** Proximity alone is not a reason to
   span the lines between two fixes. Keep nearby independent edits separate so
   each suggestion shows one understandable change. Combine them only when
   applying either one alone would be invalid or behaviorally incomplete.
2. **If fixes must be separate:** post suggestions targeting **later lines first**, and add an application note: `> If applying multiple suggestions individually, use "Commit suggestion" from bottom to top, or batch them with "Add suggestion to batch" then "Commit suggestions" to apply atomically.`
3. **When suggestions add/remove lines**, include the smallest complete
   syntactic replacement, not the surrounding syntax that remains unchanged.
   A missing brace may be a one-line repair. A control-flow rewrite may span a
   complete `if`/loop/`try` block when its delimiters or structure change, but
   unchanged declarations and braces at either edge must be trimmed.
4. **Self-contained test:** apply each suggestion independently on the pinned
   original head; if any produces invalid syntax alone, expand it to include
   the needed context.
5. **Exact-patch build gate:** apply all proposed suggestion blocks verbatim to
   a clean worktree at the pinned upstream head, then run the smallest
   syntax/build check that compiles every affected source file. This candidate
   worktree—not the hand-edited review fork—is the evidence that GitHub's
   apply button cannot produce malformed code.
6. **Raw-blob line-ending gate:** before exposing an apply button, run
   `Test-SuggestionLineEndings.ps1` against the pinned upstream head and every
   suggestion target path. A blob containing more than one line-ending style
   is unsafe even when it keeps the same BOM and a local candidate build
   passes: GitHub's server-side Apply suggestion can reconstruct the complete
   file with the `.gitattributes` working-tree EOL and create an all-lines
   diff. Replace the suggestion block with exact inline prose, or use a
   detailed companion comment when no current RIGHT-side anchor exists. Do not
   normalize the file as part of an unrelated fix.

Shorter is safer only when the shorter replacement remains a complete
syntactic unit. The goal is the **smallest independently valid patch**, not the
smallest possible line range.

### Minimal-range pass

Before the first exact-patch build, perform the minimal-range pass:

1. Compare the selected original lines with the suggestion replacement.
2. Remove their longest identical prefix and suffix.
3. Repeat until the first and last selected lines both materially change.
4. The only exception is a pure insertion, where GitHub requires one unchanged
   anchor line; retain exactly one nearby anchor, preferably the closing line
   immediately after the insertion.
5. Apply and validate this final minimized set. If an already-validated patch
   changes, reapply and check the final literal result; do not intentionally
   build a context-heavy intermediate version first.

Example — avoid replacing an unchanged block:

````markdown
```suggestion
foreach (...)
{
    UpdatedCall();
}
```
````

when only the call changes. Target the call line and suggest only:

````markdown
```suggestion
    UpdatedCall();
```
````

The prose above the block explains the surrounding method and control flow.
The suggestion itself should make the actual edit visually obvious.

When a localized replacement is safe, use the exact ` ```suggestion ` format,
reference the correct file/line range, make it self-contained so the author can
click "Commit suggestion", and cross-reference related suggestions in other
files. Classify every public item as:

- **`inline`** — explanatory prose with zero or one apply-ready suggestion,
  targeting the current RIGHT-side diff.
- **`companion`** — readable review-body guidance only when no current
  RIGHT-side anchor exists. Include a concrete `outOfDiffReason`. The body must
  contain `Affected code`, `Problem`, `Why it matters`, `Suggested change`, and
  `Verification` sections. Name repository paths and symbols, describe ordered
  implementation steps, and include illustrative pseudo-code when it makes the
  intended control flow clearer. It must stand alone as a prompt the author can
  give to Copilot without access to the review fork.
- **obsolete** — omit it from `publicPayload`; keep any audit note under `internalEvidence`.

Do not group localized, apply-ready fixes into a companion item merely because
the overall finding spans several files. Split each exact current-diff edit
that can be safely applied on its own into an `inline` item, and keep only the
truly out-of-diff remainder as a companion. After convergence, perform a
mandatory line-mapping pass against the live head: try a safe apply-ready
suggestion first, otherwise emit exact inline prose, otherwise use a companion
with `outOfDiffReason`. If no inline item is possible, label the approval
action clearly as general review notes with no inline suggestions.

Small edits are suggestion-first, including optional/low-severity feedback:
test-method renames, single test rows, local conditions, include additions
and comment wording should retain a native block when the actual replacement
is in the current diff and can be safely validated. Optional severity is not
a reason to downgrade a concrete edit to prose. Do not invent extra edits
merely to obtain an apply button.

Missing compiler receipts, an occupied build slot, an unavailable toolchain,
a deadline or an artifact/schema validator rejecting missing evidence are
**pending validation**, not a failed/unsafe patch. Preserve the exact minimal
candidate and focused command privately; return `needs_validation` with the
next operation so the coordinator can queue it. Do not finalize that finding
as prose merely to avoid its compiler gate, or recategorize it as nonlocal.
Independently validated findings may still be delivered without waiting for
this candidate. Genuine mixed-EOL, out-of-diff or nonlocal remedies may remain
concrete prose with their evidence; do not hide valid feedback.

For **each** mapped inline finding, inspect the converged fix alongside the
exact upstream lines. Extract the smallest localized replacement and attempt
to validate it on the pinned upstream tree, including a single-line call or
condition change even if the full fix also needs tests or out-of-diff edits.
Do not use "cross-file" or "the build would take too long" as an untested reason
to default to prose. Check raw-blob endings, apply the literal block, minimize
its range and run the focused build/syntax check; for dependent edits use an
atomic group and test the group together. If validation cannot be completed,
checkpoint the draft as in progress rather than silently declaring an
unverified candidate unsafe.
If an inline comment has no suggestion block, record
`suggestion_assessment` on its **private finding-grounding record** with a
specific `reason` and `detail`: `mixed_line_endings` (cite the checked blob),
`replacement_outside_diff` (name the actual target), `nonlocal_rewrite`
(explain why no localized replacement exists),
`atomic_patch_not_safe` (explain why the coordinated edits cannot form a
safe complete group), or `exact_patch_validation_failed` (retain `attempted_items`
and an actual failed `command_receipt` as specified in
[finding-grounding.md](./finding-grounding.md)). An evidence-gate rejection is
not such an execution. This is not public comment text. An unexplained
prose-only inline item fails the processed-review gate. Do not invent a
failure or label an unattempted patch as failed; finish its validation instead.
When the same root-cause fix requires two or more independently line-addressable
edits, emit one suggestion per location and bind them with an atomic
`selectionGroup`. Number the public headings `(1/N)` through `(N/N)`, keep the
shared explanation concise rather than duplicating a long preamble, and make
each member identify its local role. The dashboard and publisher must allow
only all-or-none selection, and the exact-patch build must apply the complete
group together. Do not use a group when any member is optional, out of diff,
unsafe to apply, or independently meaningful.
Before emission, merge overlapping companion findings by root cause and
implementation. One underlying fix should produce one coherent author-facing
comment, not separate comments for each module, symptom, or suppressed review
observation unless those changes are independently actionable.

Store author-facing text only in `publicPayload`. Store fork links, worktrees, build evidence, internal thread URLs, and convergence notes only in `internalEvidence`. Never concatenate internal evidence into a public body.

Do not create a standalone `post_review` action for a qualified assessment,
validation-scope report, or no-change summary. With no actionable finding and
incomplete approval-readiness evidence, retain the assessment privately and
return neutral pending metadata, not an approval or an author wait. When all
cloud findings are conclusively disposed and exact-upstream validation, thread
resolution and context are complete, recommend human `approve` using
`stage: review_ready`; a zero-comment rerun is not required. Keep the actual
nonzero cloud result and its counterevidence in private receipts. A standalone
code finding must use the five companion sections above with concrete change
steps; `review.body_prefix` is not an escape hatch for operational prose.

Before presenting the dashboard, run:

```powershell
./scripts/Test-ReviewData.ps1 -DataPath <path>\review-data.json -AllowIncomplete -RequireFindingGrounding
```

Before marking a PR `ready`, also run with `-CheckGitHub` so every pinned head,
inline range and grounding excerpt is checked against upstream. The live
publisher requires grounding; its offline dry-run is not publication evidence.

For a payload containing suggestion blocks, also record:

```jsonc
"internalEvidence": {
  "validation": {
    "suggestionPatch": {
      "headSha": "<pinned upstream head>",
      "result": "passed",
      "appliedItemIds": ["missing-loop-brace"],
      "minimalRangesReviewed": true,
      "commands": ["dotnet build <smallest affected project>"]
    },
    "lineEndingSafety": {
      "headSha": "<pinned upstream head>",
      "result": "passed",
      "checkedItemIds": ["missing-loop-brace"],
      "files": [
        {
          "path": "src/Module/File.cs",
          "result": "passed",
          "lineEndings": "lf"
        }
      ]
    }
  }
}
```

The applied item IDs must exactly match every public item containing a
suggestion block. Run the commands after applying the literal suggestion text,
not after manually recreating the intended fix. `minimalRangesReviewed` is set
only after trimming unchanged edges and rebuilding the final minimized patch.
The line-ending result must come from the raw Git blobs, not from checked-out
files whose EOLs may already have been converted by Git.

For a clean result with no public items, record:

```jsonc
"internalEvidence": {
  "validation": {
    "upstreamHead": {
      "headSha": "<pinned upstream head>",
      "result": "passed",
      "commands": ["dotnet build <smallest affected project>"]
    }
  }
}
```

This prevents a passing divergent fork build from being reported as a clean
upstream review.

## Step 10: Wait for approval — MANDATORY STOP

**You must stop here and wait. Do not proceed without explicit user approval.**

1. Present all drafted actions to the user. Show:
   - **Author type & the resulting bar** (full Phase 0 for community, skipped for members/bots).
   - **Phase 0 verdict** — which gates (P1–P9) tripped, the disposition (proceed / ask / align-first / recommend-close), and who owes the next action.
   - **Drafted context messages** (batched asks, redirect/close text) for community PRs.
   - Summary of code changes made and number of review iterations.
   - List of all suggested code fixes with **severity**, **confidence score**, confidence rationale, and file/line references.
   - The worktree path and **end-to-end testing instructions** (Step 7b) so the user can verify.
   - A **multi-suggestion warning** if there are 2+ suggestions on the same file.

   For a **single PR**, presenting this inline as text is fine. For a **multi-PR session** (2+ PRs drafted), prefer the **approval dashboard** — build a schema-version-2 `review-data.json` and launch [scripts/Show-ReviewDashboard.ps1](../scripts/Show-ReviewDashboard.ps1). The dashboard validates ready payloads, renders public items, and binds decisions to the exact data hash. Full flow and schemas: [approval-dashboard.md](./approval-dashboard.md).
2. **Stop. Do not execute any further commands against the original repo.** (When using the dashboard, launch it, tell the user the URL, and end the turn.)
3. **Wait for the user to explicitly say** "post it", "go ahead", "submit", or "approve these comments" — or, with the dashboard, to submit their decisions and type the resume phrase `pr-review: actions ready`. Then validate `review-decisions.json` and act on each PR per its `action`, selected `items`, and `instructions`.
   - "Looks good" without an explicit post instruction → ask "Shall I post this review to the original PR now?"
   - If the user asks for changes, revise and present again.
   - "Skip" / "don't post" → post nothing.
4. **Re-check the PR for new activity before posting (MANDATORY).** Between drafting and approval the PR may have moved. Re-fetch and compare against what you reviewed:
   ```powershell
   gh pr view N --repo microsoft/PowerToys --json headRefOid,commits,updatedAt
   gh api repos/microsoft/PowerToys/pulls/N/comments   # review threads
   gh api repos/microsoft/PowerToys/issues/N/comments   # conversation
   ```
   Decide by what changed:
   - **No new commits and no new threads** → post as approved.
   - **New commits (small / localized)** → re-verify each drafted suggestion against the new code (keep the old version as reference). Update the `line`/`start_line` and suggestion block where lines moved; drop any finding the author already fixed; reword where the change partially addresses a point.
   - **New commits (large / overlapping the reviewed areas)** → the reviewed diff is stale. Re-run the loop (Steps 4–7) against the new head — you can still reuse still-valid findings and the previous fork branch for reference — then re-present.
   - **New comments or review threads (no code change)** → check overlap with your drafts; drop or reword to avoid duplicating or contradicting a maintainer/author, and fold in anything that changes the disposition.
   - If anything material changed, tell the user what moved and re-confirm before posting — never silently post stale comments.
5. **Only after explicit approval AND passing the freshness re-check**, publish through the bundled safe publisher:
   ```powershell
   ./scripts/Test-ReviewData.ps1 `
     -DataPath <path>\review-data.json `
     -DecisionsPath <path>\review-decisions.json `
     -CheckGitHub

   ./scripts/Publish-ApprovedReview.ps1 `
     -DataPath <path>\review-data.json `
     -DecisionsPath <path>\review-decisions.json
   ```

   The publisher:
   - rejects stale heads, new activity, invalid diff ranges, placeholders, serialization artifacts, and any public fork/internal reference;
   - creates a **pending** review containing the approved context, companion notes, and inline suggestions;
   - reads every rendered body and target back from GitHub;
   - deletes the pending review on any mismatch;
   - submits only after exact verification; and
   - records an idempotency ledger so an interrupted run resumes without duplicate comments.

   `close` and `custom` remain explicit manual maintainer actions. The safe publisher intentionally handles only `comment`, `request-changes`, and `hold`.

**Never auto-post, auto-label, or auto-close on the original PR.** The user may want to edit the review, skip some actions, or decide not to act at all. This decision is always theirs. Closing in particular is a maintainer action — only on explicit instruction.

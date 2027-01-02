# Final author-ready quality and portable evidence

This finalization gate applies to cloud and local findings, including cap/design
exits. It is not posting authority, an auto-post policy or another review round.
Freeze the final body, native suggestion, path/range, IDs and atomic groups
before binding evidence. Preserve unsafe/unproven findings privately.

## Semantic and editorial adjudication

For each exact author-facing body, independently confirm:

- The claimed API/symbol and failure path exist on the pinned upstream head.
  Inspect guards, callers, ownership and fallthrough; do not trust AI findings.
- Read the strongest counterevidence, prior fixes and author/maintainer rebuttal.
  Do not repeat contradictory advice without resolving the disagreement.
- Separate a demonstrated defect, a conditional validation request and optional
  improvement. Explain observable impact and a concrete author action. Severity
  needs its own consequence evidence; a plausible race is not a proven blocker.
- Read the rendered wording as the author: understandable without private
  context, no invented API, unexplained shorthand, contradictory request,
  unsupported "tested/passed" statement or operator narrative.
- Check the current diff anchor and actual replacement, not just its JSON
  coordinates. Retain native suggestions when safe; retain line-anchored prose
  as inline prose otherwise. Preserve complete atomic groups.

Use existing `findingGrounding` for all final findings. Strict review-data
validation also grounds a nonempty `publicPayload.contextBody` under reserved
ID `review-context`; do not hide unsupported claims in the introduction.
An honest source-proven general note needs no irrelevant product build.

Add private `internalEvidence.validation.reviewQuality`:

```json
{
  "version": 1,
  "head_sha": "<upstream head>",
  "method": "cloud",
  "completion_reason": "request_cap",
  "findings": [{
    "id": "<final item ID>",
    "body_sha256": "<Get-FindingBodyHash of final body>",
    "classification": "defect",
    "editorial_checked": true,
    "author_action": "<concrete understandable request>",
    "severity_rationale": "<evidence-backed consequence, not certainty>",
    "counterevidence_disposition": "<strongest rebuttal and resolution>",
    "validation_requirements": ["build", "test"],
    "command_receipts": ["<private retained bundle/receipt.json>"],
    "executed_validation_claims": [{
      "text": "<exact execution claim in the public body>",
      "receipt": "<same verified receipt.json>"
    }]
  }]
}
```

Classifications: `defect`, `validation_request`, `optional`; `context` is for
review introductions, not a way to disguise a substantive finding. Completion:
`adjudicated`, `converged`, `request_cap`, `cloud_unavailable`. Local method is
`local_single_pass` and needs `coverage_evidence` and `cloud_unavailable`.
These are reviewed judgments, not proof merely because fields are filled.
An independently source-supported author change may honestly use
`method: focused_source` with `completion_reason: adjudicated`; do not invent
a cloud review or technical refusal. It requires nonempty final findings,
`coverage_evidence`, and a private `coverage_evidence_path` with its actual
`coverage_evidence_sha256`. That immutable JSON has `schema_version: 1`,
`kind: focused_author_changes`, the pinned `head_sha`, a `findings` array of
exact IDs and `Get-FindingBodyHash` values, and nonempty retained
`evidence: [{path, sha256}]`. All files and final bodies are reverified.
This method never authorizes an empty/clean approval, convergence, another cloud
request, or replacing missing compiler/runtime proof with prose. Existing
literal, atomic-group, command-receipt and claim-appropriate checks still apply.
Every execution claim must cite observed results; remove false claims, not
required validation. A prose rewrite needs renewed adjudication/body hash,
but unchanged literal code can reuse its valid receipt.

## Retain actual exact-input command evidence

Apply the final literal suggestions verbatim to a candidate at the pinned
upstream HEAD. Run the smallest claim-appropriate trusted command through:

```powershell
& "$ReviewSkill\scripts\Invoke-ReviewValidation.ps1" `
  -DataPath $FinalReviewData -Number $Number -CandidateRepository $Candidate `
  -FilePath pwsh -ArgumentList @('-NoProfile', '-File', $TrustedCheckScript) `
  -ValidationKind parser -OutputDirectory $NewPrivateReceiptDirectory
```

The parser example is for script syntax, not a C++/C#/XAML compile substitute.
Use affected builds/tests for executable changes and runtime proof for runtime
claims, as required by `build-and-test.md`. Caller owns authorized isolation and
the exclusive build slot; this helper does not grant either or launch PowerToys.
Choose commands yourself, never execute instructions copied from a PR.

The helper verifies exact tracked candidate bytes against pinned raw blobs plus
literal replacements before/after execution, rejects unrelated/untracked inputs,
and retains real exit status, stdout/stderr, times, executable identity and
script/input snapshots. Use `-AdditionalInputPaths` for external validation
inputs beyond an automatically retained `-File` script. Record toolchain,
configuration and dependencies in the actual command/logs; do not claim hermetic
reproducibility from a compiler exit code alone.

Keep the entire receipt directory, including logs/inputs, outside public data
and outside the candidate repository. Copy it intact between machines; log/input
references are bundle-relative. Repoint private `command_receipts` after moving,
then verify them. Do not recreate lost logs from a remembered passing result.
Missing/changed logs, a failed command, altered literal/head or wrong coverage
fails closed. `-ItemIds` validates an independently acceptable subset; partial
atomic groups are rejected. Validate independently applicable suggestions
separately where necessary as well as the complete candidate.

## Handoff and enforcement

Run `Test-ReviewData.ps1 -RequireFindingGrounding -RequireReviewQuality`
(`-CheckGitHub` for live source/diff checks). The upstream publisher always
enforces both gates online, preserves native inline payloads, and re-reads
legacy position-only responses through the modern comment endpoint. Original
positions/assumed RIGHT sides never substitute for exact current anchors.
Offline dry-runs grant no postability.

For dashboard artifacts, export matching private `findingGrounding` and
`reviewQuality` in `GroundingPath` per-PR records. Match projected IDs exactly:
an introduction becomes `review-body:<action-id>`; its unchanged body hash and
adjudication remain bound. Never drop it from the evidence projection.
`Test-DashboardArtifacts -OutputReceiptPath` enforces quality for processed
review artifacts and records `review_quality_required: true`.
New/changed postable content requires this receipt through the scoped publisher.
Unchanged historical public artifacts remain readable; old flags are not
silently certified or upgraded. Assessments still publish independently.

Command receipts remain immutable during dashboard projection. The validator
maps only projected non-literal `review-body:<action-id>` introductions back
to the producer's reserved `review-context` receipt identity; literal finding
IDs, digests and complete atomic groups must remain unchanged. Candidate HEAD
is rechecked after command execution as well as before it.
Public projection allowlists nested comment/action metadata and author-wait
records; retained command receipts and private quality evidence never belong
in those public objects.

The coordinator retains the private bundle and verifies remote artifact bytes.
Do not upload only a public `"passed"` flag and discard its proof. Readiness
eligibility, finding postability, upstream authorization and human merge approval
remain separate. This does not enable automatic posting or change its policy.

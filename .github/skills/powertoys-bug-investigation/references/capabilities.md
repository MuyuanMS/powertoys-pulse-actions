# Capability menu

An agent chooses useful combinations; there is no obligatory root-cause ->
request-information -> approve-design sequence.

| Draft capability | Effect | Legacy Pulse support | Conditions |
| --- | --- | --- | --- |
| `share_findings` | One selected portion of the combined public comment | Generic `post_comment` exists; selectable composition is new | Cite verified new information; select finding IDs explicitly. |
| `request_info` | Selected questions in that same comment | Standalone `request_info` exists | Question IDs reference real gaps with collection method and decision changed; no repeated outstanding request. |
| `rename_issue` | Change title; optionally acknowledge successful change in comment | New | Exact old/new titles; meaningful accurate translation/clarification; preserve original body. |
| `add_labels` | Add only specified existing labels | New | Labels verified in repository; explain evidence. Never replace the whole label set. |
| `remove_labels` | Remove only specified labels | New | Exact current labels; no stale bulk replacement. Never remove author-feedback merely because a reply exists. |
| `close_duplicate` | Close as not planned with a human-verified duplicate link | New | Confirmed same defect/coverage, current target state and owner; explicit confirmation; no competing fix; conflict with fix and reporter asks. |
| `reproduce` | Copy a bounded local reproduction prompt | Existing display-only reproduction/setup prompt | Never runs by selecting/copying. Clear setup, expected/actual, safety and stop. |
| `fix_handoff` | Copy a local-agent investigation/fix prompt | Existing Copy fix prompt is tied to design approval; independent handoff is new | State evidence, uncertainty, ownership, tests and stop; no fabricated approved design. |
| `announce_fix` | Add "I'll try to draft a fix." to combined comment | New explicit commitment control | Requires selected fix handoff AND operator commitment; unchecked by default. |

This is a **proposal contract**, not an executable API allowlist. No capability
in this skill can mutate GitHub, including ones whose underlying effect already
exists in Pulse.

## Selection semantics

- Nothing is selected merely because the agent recommends it.
- Investigation cards retain all findings. Checked `share_findings` actions
  explicitly select the finding IDs offered for the public message; producers
  can offer separate actions for independent findings.
- Dependencies and atomic groups must be selected completely. Pulse visibly
  checks prerequisites and atomic peers together; this never executes anything.
  Unknown actions and conflicts block preview.
- Selecting an action does not select an unchosen finding. Local prompts never
  leak into comments. Pure metadata changes can have no public comment.
- The historical offline preview uses prospective title/label wording. The
  production preview shows the successful plan, explicitly conditional on its
  effects succeeding. Pulse executes confirmed metadata changes first and uses
  successful receipts. Failed/unchecked mutations must never be described as
  completed. Per-effect receipts prevent redoing successful effects on retry.
- All effects, including the final combined comment, need fresh evidence and
  human confirmation at execution. A generated artifact cannot provide execution
  safety through a generated timestamp alone.

## Duplicate safeguards

Text similarity and common product labels only nominate candidates. Record
shared symptoms AND distinguishing environment/trigger/behavior. A closed
target may be an obsolete version, a rejected feature, or an incomplete fix.
Potential duplicates can be shown as findings; they are not closable actions.
Never infer a confirmed duplicate from another automated triage result.

For a duplicate action, its confirmation must
display both issues, proof of coverage, target status and the exact message.
Do not silently remove Needs-Author-Feedback, reassign, lock, or close related
issues as secondary effects.

# Unpublished bug-update examples

LOCAL PREVIEWS ONLY. No comment, metadata edit, assignment, fix or publication was performed.
Selections below illustrate recommendations; an actual user session starts with nothing checked.

| Bug | What this example demonstrates | Recommended selection |
| --- | --- | --- |
| [52886](https://github.com/microsoft/PowerToys/issues/52886) | A concrete date/counter offset interaction is worth testing; share the lead with the existing volunteer instead of requesting generic logs or starting competing work. | Share counter/date investigation lead |
| [53004](https://github.com/microsoft/PowerToys/issues/53004) | The attached configuration and logs corroborate a scheduled transition; investigate how already-open Explorer reacts, without assuming the notifications are missing or closing as a Task Manager duplicate. | Share attachment-backed investigation; Add Product-LightSwitch; Copy Explorer theme reproduction |
| [52976](https://github.com/microsoft/PowerToys/issues/52976) | Translate and clarify the title ourselves, and ask for the mapping and launch-versus-activation distinction rather than making English translation a blocker. | Share related launch/activation distinction; Ask mapping and launch-versus-activation behavior; Clarify and translate title |
| [53007](https://github.com/microsoft/PowerToys/issues/53007) | There is already a specific unanswered maintainer request. Do not repeat it, pick a culprit from the report's speculation, or promise a fix. | Wait; no upstream action |

## 52886: PowerRename v0.102.3290: Enumeration variables fail when combined with date variables

**Why this combination:** Recommend sharing actionable code evidence for the volunteer. Do not assign, promise a fix, ask for already sufficient reproduction details, or infer ownership permission.

**Exact prospective comment:**

I checked the replacement pipeline in the reported release and current source: counter placeholders are removed and their insertion positions saved before date expansion, then the counters are inserted afterward. That gives the investigation a specific date/counter interaction to test, rather than requiring a generic diagnostic ZIP.

One possibility is that expanding date tokens changes the positions expected by the counter stage. This is a code-supported hypothesis, not a confirmed root cause. A small regression case combining dates and counters should distinguish it from a parsing problem.

**Separate effects (not executed):**

```json
[]
```

Copy-only prompts available: local-repro.

## 53004: Light Switch causes existing File Explorer windows to display mixed light/dark themes

**Why this combination:** Recommend sharing new attachment/code findings, adding the verified product label, and preparing a local reproduction. A fix handoff is available but not automatically committed to.

**Exact prospective comment:**

I inspected the Light Switch settings and the relevant service logs in your attached report. They confirm that both themes are enabled with a 01:47 dark-mode schedule, and record a dark-theme notification at 01:47:09. This supports investigating what happens to already-open Explorer windows after the scheduled transition, rather than asking you to upload another report.

The current theme helper already sends the Windows theme-change notifications. That does not prove Explorer received or fully processed them, so a missing-notification diagnosis would be premature. A maintainer can compare the scheduled transition with the Windows Settings transition using the reproduction you supplied.

I also checked the related Task Manager report (https://github.com/microsoft/PowerToys/issues/42463) and earlier mixed-theme reports grouped under it. A later investigation there explicitly does not establish the same cause for Explorer. Your persistent white content pane therefore still needs comparison before treating this as a confirmed duplicate.

I also propose adding the label(s): Product-LightSwitch.

**Separate effects (not executed):**

```json
[
  {
    "id": "tag-light-switch",
    "type": "add_labels",
    "labels": [
      "Product-LightSwitch"
    ],
    "verified_existing": true
  }
]
```

Copy-only prompts available: local-repro, local-fix.

## 52976: 将快捷键映射为运行程序时容易失效

**Why this combination:** Recommend a meaningful English title and two discriminating questions. Preserve the Chinese body, keep Needs-Author-Feedback, and do not close as a duplicate or claim an established root cause.

**Exact prospective comment:**

I found a related Keyboard Manager report (https://github.com/microsoft/PowerToys/issues/46442) where bringing an already-open application forward works but launching a closed one fails. Your lock/unlock recovery does not yet establish that this is the same defect, but that distinction gives us a focused next check. You do not need to translate the report before we investigate it.

**Next information that would help**

1. What exact shortcut, Run program target and arguments are configured? Copy the relevant mapping fields from Keyboard Manager; redact private paths, tokens and command arguments. This will identify the configured launch path without guessing at your command.
2. When it stops working, does the shortcut still bring an already-open PowerShell window forward, or does it fail both when PowerShell is open and when it is closed? Check those two states during the same failure before locking/unlocking, and reply with the result. This will distinguish a launch-only problem from a broader shortcut-handling failure.

I also propose updating the title to: "Keyboard Manager: shortcut mapped to PowerShell intermittently stops working; lock/unlock restores it".

**Separate effects (not executed):**

```json
[
  {
    "id": "rename-title",
    "type": "rename_issue",
    "before": "将快捷键映射为运行程序时容易失效",
    "after": "Keyboard Manager: shortcut mapped to PowerShell intermittently stops working; lock/unlock restores it"
  }
]
```

Copy-only prompts available: none.

## 53007: Mouse input gets locked during gameplay when PowerToys is running in the background

**Why this combination:** Waiting is the best action now. A second investigation-summary comment adds no verified new information.

**Exact prospective comment:**

(None. Do not post a placeholder.)

**Separate effects (not executed):**

```json
[]
```

Copy-only prompts available: none.

## Title selection and failure behavior (simulation only)

With title unchecked, the title proposal/acknowledgment is absent from both effects and comment.
If the proposed title edit succeeds, this sentence can be included in the eventual combined comment:

> I also changed the title to make it more descriptive: "Keyboard Manager: shortcut mapped to PowerShell intermittently stops working; lock/unlock restores it".

If it fails or is not started, that sentence is omitted. No real title edit occurred in this pilot.

## Fix handoff

Copying 53004-fix-prompt.txt proposes local investigation; it neither starts a fix nor posts a promise.
Only explicitly selecting the separate announcement and committing to it would add:

> I'll try to draft a fix.

See previews.json for exact independent selections and simulated outcome compositions.
See ../references/contract.md for the proposed dashboard experience and missing consumer work.

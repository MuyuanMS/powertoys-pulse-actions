# Findings people can understand

Write for the reporter and a maintainer reading this issue for the first time.
Do not make either reader reconstruct the conclusion from file names and logs.
Read this guide for new findings and wording-only revisions.

## Two levels, one supported conclusion

- `investigation.plain_language_summary`: one or two sentences, normally under
  60 words. Name the visible problem, the useful conclusion and the main unknown
  or next step. This is the dashboard's first screen, not an evidence inventory.
- Finding `title`: a descriptive headline, normally 6-12 words, at most 120
  characters. Prefer "The schedule ran, but Explorer's theme is still unexplained"
  over "Archive correlation supports notification-path execution."
- Finding `text`: a slightly technical explanation, normally 2-4 sentences.
  State what you inspected, what you observed, what that supports and its limit.
  Define unfamiliar terms when first used. Exact references belong in the
  finding's evidence entries.
- Finding `public_text`: the short, public-safe technical explanation to share
  with the author. Use paragraphs rather than a wall of clauses or a raw log
  dump. Include a useful source link or a short filename when needed to make the
  observation traceable; leave full paths, line ranges and excerpts in evidence.
- Finding `plain_language`: one or two sentences, normally under 60 words,
  explaining what the result means for the reported experience and what it
  does not settle. Do not just substitute synonyms for technical words.

The composer formats each selected finding as **short title**, technical
explanation, then **In plain language:** and its takeaway. Do not append that
section manually to `public_text`, or it will be repeated. The dashboard can
show the overall takeaway first and keep individual explanations collapsed.

These fields are optional in schema v1 only so existing published investigations
remain readable. Supply all of them for every newly authored or revised finding.
Never silently invent a simpler explanation for an old artifact at render time.
Action labels should also use short, everyday verbs: "Share the investigation
findings" or "Ask for the shortcut setup and app state", not "Share related
launch/activation distinction". Keep the supporting rationale in the action's
details; preserve its ID, dependencies and actual effects.

## Example: a scheduled theme change

Avoid:

> The report corroborates configured timing and PowerDisplay notification-path
> execution; pinned source broadcasts do not establish receiver repaint.

**Title:** The schedule ran, but Explorer's theme is still unexplained

**Technical explanation:** The saved settings enable both theme options. The
service log records a theme-change signal at the configured time. That shows
the scheduled task reached this step, but not that Windows applied the theme
or Explorer updated its window.

**In plain language:** The timer does not appear to be the missing step. We still
need to find out why Explorer kept showing part of the old theme.

Keep the exact settings keys, timestamps and quoted log lines in evidence.
Do not upgrade this to "Explorer ignored the notification": receipt was not
observed. Likewise, a source-code inspection is not proof of what ran on the
reporter's computer.

## Example: a possible filename-renaming defect

**Title:** Adding the date may shift where the counter is inserted

**Technical explanation:** The inspected code saves the counter's position before
replacing the date placeholder. If that replacement changes the text length, the
saved position might no longer point to the intended location. This needs a
focused reproduction; the code ordering alone does not prove the reported bug.

**In plain language:** Combining a date and a number may put the number in the
wrong place. This is a lead to test, not a confirmed cause.

## Final writing check

Read only the headline and plain-English takeaway. Can a first-time reader say
what we learned, why it matters and what remains uncertain? Then read the
technical explanation and evidence: do they support exactly the same claim?

Avoid unexplained phrases such as "pinned source", "coverage", "corroborates",
"notification path", "receiver repaint", and "launch-versus-activation matrix".
Prefer "the code version we inspected", "the other report does not establish
the same cause", "the log shows", "a message asking Windows to change the theme",
and "compare opening a closed app with bringing an open app to the front".
Do not write "obviously", "simply", or "just" to dismiss the reporter's problem.

Preserve evidence IDs, action dependencies and qualification when editing wording.
Wording-only changes still require a new artifact revision and current discussion
validation before publication. Never renew a stale judgment by rephrasing it.

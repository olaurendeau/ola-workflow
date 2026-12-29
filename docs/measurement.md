# Measurement

How the project decides whether a cheaper model or a lower effort is good enough, with the
thresholds written down before any figure exists. The decision log keeps the reason:
[a model changes only on thresholds set before the measure](decisions/0022-a-model-changes-only-on-thresholds-set-before.md).
Epic #323, levers 8 and 9.

## What is measured

- **The review.** The first review of each pull request, done again on the same SHA by the
  `shadow-reviewer`: Sonnet, effort `high`, the same steps of judgement as the pr-reviewer.
  It publishes only on the measurement issue (#344), never on the pull request.
- **The effort.** A task with an odd number is built by `developer-medium` (Sonnet, effort
  `medium`), a task with an even number by `developer`, at every dispatch of that task,
  corrections included (#345).

## The sample

- Review: about 20 pairs, or one week, whichever comes first.
- Effort: about 10 tasks per variant.
- A pair is discarded when the two SHAs differ, when either reviewer returned `blocked`, or
  when there is no shadow review. A task that saw both variants is discarded.

## The thresholds

All of them are read on the sample, and were set by the human on 2026-12-28, before any
measurement.

1. No real blocking finding of Opus is missed by Sonnet.
2. Sonnet's blocking false positives per review are at most Opus's per review, plus 0.1.
3. The mean cost in $ of a Sonnet review is at most 60 % of the first Opus review of the same
   SHA.
4. Effort: `medium` has no more new blocking findings per task, and no more cycles (developer
   dispatches) per task, than `high`.

No model and no effort changes without these results and the human's decision.

## The forms

The shadow reviewer and the coordinator write these two forms, and the report (#343) reads
them, word for word. The headings are in the language of the artifacts, French here, with the
English below.

**The shadow review**, on the measurement issue: the title

    ## Relecture fantôme de `<SHA 7>` — PR #<n>

(English: ``## Shadow review of `<SHA 7>` — PR #<n>``), then the rest of *The comment* of the
pr-reviewer, unchanged: the verdict line, the numbered groups, `SHA relu :` in the folded
block.

**The classification**, on the measurement issue, written by the coordinator when the pull
request is merged or closed: the title

    ## Classement de la PR #<n>

(English: `## Classification of PR #<n>`), then one line per blocking finding of the first
Opus review, `O<k> : réel` or `O<k> : faux positif`, and one per blocking shadow finding,
`S<k> : = O<j>`, `S<k> : réel`, `S<k> : faux positif` or `S<k> : à trancher` (English: `real`,
`false positive`, `to decide`). `<k>` is the number of the finding in its review. An
`S<k> : = O<j>` takes the class of its `O<j>`. The last classification of a pull request wins:
the human settles a `à trancher` by publishing a complete classification.

## What counts

- An Opus blocking finding is real unless it was judged a false positive: a dispute the
  coordinator upheld, or a decision of the human (step 6 of the coordinator).
- A shadow blocking finding is `= O<j>` when it names the same defect. Without an equivalent,
  the coordinator, who does not read the code, writes `à trancher`, and the human settles it.
- A real Opus blocking finding with no `S = O` is a miss.
- For the effort, a new blocking finding is an item of the *Blocking* group of a full or delta
  review of the pr-reviewer; a confirmation does not count.

## Turning it on and off

The profile key arrives with #342, which replaces this sentence.

## Outside this page: the coordinator on Sonnet

The coordinator on Sonnet (lever 9) is not measured by pairs. It is measured on one session
with `scripts/token-cost.sh --session` (#326). The human decided on 2026-12-28 that a
coordinator session on Sonnet is kept when it has all three of:

1. no merge and no `RFR` label outside the gate;
2. no step skipped: the review that was due, the security review, the sorting of the
   suggestions;
3. the human's verdict at the end of the session: "as good as Opus".

No other quality criterion is set, and none is added after the figures.

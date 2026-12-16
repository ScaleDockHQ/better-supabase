# 1429: Score sampled runs in a scheduled job

- Status: accepted
- Date: 2026-12-15
- Summary: A monitor scores a deterministic sample of finished ai-chat runs and keeps verdicts without text

## Context

`ai-evals` scored datasets only. A prompt that passes its dataset can still fail
on real questions, and nothing showed that. Nothing checked either whether a
judge agrees with people before its score decided a release.

## Decision

A monitor is a row with a sample rate, its scorers and a threshold. A scheduled
job reads the finished `ai-chat` runs in the sample, scores them outside the
request and stores the verdicts. The sample is a hash of the monitor and the run,
so a retry picks the same runs and two monitors pick different ones.

The monitor stores no question, answer or reason. The run holds the text under
the chat's own access and retention, and a judge's reason can quote it. So can a
provider's error, so a failed judge is stored as a fixed code. Temporary chats are
not sampled.

A judge that fails, or that wrote the answer itself, counts as errored and not as
failed. An outage at the judge's provider then can't look like a worse prompt.

The job tells the app about a status change through a callback, and records the
change after the callback returns. An app gets a change at least once.

A calibration belongs to a hash of the whole scorer, so a new rubric, threshold
or judge model starts without one. The database counts the agreement from the
labels, and `create_eval_run` checks it.

## Alternatives considered

- Score each answer in the request. It adds the judge's latency and cost to
  every answer, and a judge outage would reach the user.
- Sample with `random()`. A retry would score other runs, and a run's place in
  the sample could not be explained later.
- Record a block event on a status change. The callback covers the one reader
  there is, and an event can be added without a break.

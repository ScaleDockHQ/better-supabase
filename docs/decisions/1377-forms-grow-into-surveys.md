# 1377: Forms grow into surveys with scale and matrix questions, time limits and results

- Status: accepted
- Date: 2026-12-11
- Summary: Forms grow into surveys with scale and matrix questions, time limits and per-question results, not a second engine

## Context

BS-N18 asks for surveys with scoring and conditional questions. The `forms`
block already has the hard parts: versioned definitions, `showIf` conditions on
steps and fields, a draft-07 schema checked in Postgres, scoring against an
answer key respondents cannot read, token access through share links and an NPS
rollup. What Odoo surveys have and forms lack is a rating scale and a grid
question, a time limit, and a per-question summary of the answers. A second
survey engine would repeat the schema, the answer key and the public link.

## Decision

- Two field types. `scale` is an integer from `min` to `max` (1 to 5 unless set)
  and can carry a `correct` answer within its bounds. `matrix` takes `rows` and
  `options` (the columns), and its answer is an object from a row value to a
  column value. A matrix is never scored, because one point per grid has no
  agreed grading rule. Both come with the TypeScript and SQL twins of the field
  schema, the definition checks and `form_correct_fits`.
- A definition takes `timeLimit` (10 to 86,400 seconds). A draft is the start of
  an attempt: its `created_at` is the clock. `form_submission_save` refuses a
  final submission to a timed form that has no draft (`FORM_TIME_NOT_STARTED`)
  and one that arrives later than the limit plus five seconds
  (`FORM_TIME_EXPIRED`). `start_public_form(token)` saves the draft for a public
  respondent, and `submit_public_form` takes its `submission_id`. No column is
  added, so existing installs need no upgrade step.
- `form_results(form_id, since, until)` summarizes the submitted and accepted
  answers of the current version for `forms.review`: counts per value for
  choice and scale fields, per column for each matrix row, and the average,
  minimum and maximum for numeric fields. Text answers are counted, not read
  out. It is not part of the custom-mode contract, as `form_nps` is not.
- Certification, lead creation from chosen answers and the CSAT trigger after a
  ticket closes stay outside the block. Handlers already turn a submission into
  a record, and the CSAT flow is a form linked to the ticket through the
  submission's subject, started by a workflow.

## Alternatives considered

A separate `surveys` block would duplicate versions, the schema and the answer
key. Storing `started_at` on the submission would make the clock exact for a
direct submit, but adds a column that every adopter's table would need; the
draft's creation time says the same thing for the same price. Scoring a matrix
by comparing the whole grid is easy to build and rarely what a quiz author
wants.

## Consequences

A timed form cannot be submitted in one call; the app saves a draft first. A
respondent who opens the form and waits starts the clock at the first save, not
at the first render, so the app saves the draft when the form is shown. Results
read every submission in the range in one statement, which is fine for the
survey sizes forms see and would need a rollup table past a few hundred
thousand answers.

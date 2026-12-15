# 1418: Say when the budget picks a cheaper model

- Status: accepted
- Date: 2026-12-15
- Summary: A budget tier returns the cheaper model with a downgrade record, tags the call and drops the old fallbacks, so no answer changes model in silence

## Context

`createGatewayBudget` could only allow or refuse a call. An organization at 100
percent of its budget loses its assistant, although a cheaper model would still
fit. The AI Gateway has no setting for this, because it has no budget per
organization and no rule that looks at spend.

A cheaper model can give worse answers. If the app does not know that the model
changed, users report a quality problem that nobody can explain.

## Decision

`tiers` hold a share of the budget in basis points and a model. `check` gets the
requested model and returns the model to call. It changes the model only in its
result, and the app makes the call.

The result has a `downgrade` with both models. `governedGatewayOptions` and the
assistant turn it into the gateway tag `downgraded-from:<model>`, and the GenAI
spans read that tag, as they already do for the tenant and the chat. The
assistant also gives it to `run`, `onFinish` and the message metadata.

A budget with tiers refuses a check without a model, because a downgrade that
can't name the replaced model would be silent.

A downgraded call loses its fallback models. The gateway tries `models` when the
first one fails, so an expensive fallback would undo the downgrade without a
trace.

A tier knows no prices. `replaces` lists the models it may replace, and `allowed`
keeps it inside the organization's catalog. When a tier's model is not allowed,
the next tier applies, and the requested model stays when none is.

## Rejected

- Ask the gateway for the cheapest provider (`sort: "cost"`). It picks a provider
  for the same model, so it saves little.
- Compare prices from the gateway's model list. Prices differ for input, output
  and cached tokens, and the list would have to be fetched on every check.
- Set only `models` in the gateway options. That list is for failures, so the
  call would still start with the expensive model.

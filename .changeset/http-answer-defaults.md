---
"better-supabase": minor
---

Every error answer is Problem Details, answers that depend on the caller are never cached, and the built-in problem types have a docs page.

The routes `gen` writes, `bsb.fetchHandler`, the embeddings worker, the channel, inbox and eve webhooks, the telephony and mail webhooks, the security event receiver and the A2A handler answered some errors as plain text or as `{ error }`. They now answer `application/problem+json`. A validation problem also lists `errors` with the `detail` and the JSON Pointer of each value, next to `issues`. Every built-in `type` URI opens its entry on the new [Problem types](https://bettersupabase.com/docs/problem-types) page.

`bsb.route()`, `bsb.handler()`, the REST resources and the other server adapters send `Cache-Control: private, no-store` with data and with errors. A handler that returns its own `Response` keeps its own header.

**Breaking.** Check clients that read these answers:

| Before                                                                              | After                                                                                                                              |
| ----------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `{ "error": "no_organization" }` from a generated list or export route              | A 403 problem with `code: "TENANT_REQUIRED"`                                                                                       |
| `{ "issues": [...] }` at 400 from a generated list route                            | A 400 problem with `code: "LIST_QUERY_INVALID"`, and `issues` and `errors` in it                                                   |
| Plain text or `{ "error": "..." }` from a webhook, worker or RPC handler            | A problem with the same status. Read `code`, or `detail` for the text                                                              |
| A 401 or 405 from `createA2AHandler` as plain text                                  | A problem with the same status and headers                                                                                         |
| A 403 from `authorizeSkill` as plain text                                           | HTTP 403 with the JSON-RPC error `-32000`, and `PERMISSION_DENIED` and the skill in its data                                       |
| `2026-01-05T09:00:00+00:00` for a `timestamptz` in a JSON answer                    | `2026-01-05T09:00:00Z`. The instant and its fraction digits are the same                                                           |
| The read-your-writes cookie `bsb-primary-until`                                     | `__Host-bsb-primary-until`. A pin set before the upgrade is ignored, so a replica may serve one stale read in the seconds after it |
| A browser or CDN could cache an answer of `bsb.route()` that had no `Cache-Control` | It can't. Return a `Response` with your own `Cache-Control` from a route whose answer is public                                    |

Run `better-supabase gen` to update the generated routes.

# 1357: Blocks follow the ScaleDock standards by default

- Status: accepted
- Date: 2026-12-10
- Summary: Blocks follow the ScaleDock standards by default; data conventions are ratcheted over the rendered SQL, and the remaining deviations are listed

## Context

Apps that install a block get its tables, functions, events, HTTP and MCP
surfaces as they are. When a block departs from the ScaleDock standards (the
`scaledock-*` skills and the spec skills they bundle in
`ScaleDockHQ/scaledock-skills`, and the LLM skills in `ScaleDockHQ/llm-skills`),
every app that installs it departs with it, and the app can't fix that without
forking the block. An audit of the blocks against those standards found gaps in
four groups:

- Data conventions: fractional `numeric` columns for money and percentages,
  foreign keys that relied on the default `on delete`, lists that paged by
  `offset`, `updated_at` columns that only the block's own functions kept
  current, emails and code-list columns without checks.
- HTTP APIs: problem details that carried raw Postgres messages and the
  SQLSTATE as `code`, 429 responses without the RateLimit fields, adapters that
  answered some errors as plain JSON or text.
- MCP and agents: tools without a permission, agents with every tool when no
  delegation was set, approvals an agent token could decide for its own user.
- Enterprise identity: SSO links and SSO enforcement that did not check which
  tenant's identity provider signed the user in, deprovisioning that did not
  end sessions or pending approvals.

## Decision

A block follows the ScaleDock standards by default, and a departure is either
fixed or listed below. The pull request that introduced this record changed the
blocks in one breaking release; its description lists each block with the
standards it follows and what changed.

The data conventions are enforced over every block's rendered SQL by
`tests/sql/practices.test.ts`, whose counts may only go down (ADR 1399):
`fractional-number-column`, `percent-column`, `foreign-key-without-on-delete`,
`email-column-not-lowercased`, `table-without-created-at`,
`tenant-table-without-tenant-index` and `offset-paging`. The render adds the shared `bsb_updated_at` trigger to
every block table with an `updated_at` column when the `updated-at` module is
installed (`src/sql/updated-at-triggers.ts`), so a new block gets it without
asking.

A foreign key that must not cascade and must not block a tenant purge in the
same statement says `on delete no action` explicitly. `restrict` checks at once,
so a purge that cascades through both tables in one statement would fail.

Lists page by keyset only. No block function or client takes an `offset`, and
the old overloads are dropped, because an offset rereads every skipped row and
shifts when rows are inserted between pages.

The render also adds the approval guard (`src/sql/actor-guard.ts`): every
security-definer approval function (`decide_*`, `approve_*`, `reject_*`,
`sign_off_*`, `countersign_*`) granted to signed-in users refuses a caller that
is not the principal, such as an agent or OAuth client acting for the user,
with `ACTOR_APPROVAL_FORBIDDEN`. A function that must allow it checks the actor
itself and names that hint, which the post-pass then leaves alone.

Hashes that someone else must recompute, such as signature evidence and agent
checkout request bodies, hash RFC 8785 canonical JSON (`src/core/jcs.ts`).
Token verifiers accept `RS256`, `PS256`, `ES256` and `Ed25519` (`EdDSA`) by
default. Tracking, people enrichment and similar processing of personal data
are off until the app supplies the consent or objection source the GDPR needs.

## Deviations that stay

- Measured quantities, durations in hours or days, doses, scores, ratings,
  coordinates, exchange rates and average unit costs keep `numeric`. Their unit
  is not countable, and rounding them to integers would lose precision the
  domains need. The `fractional-number-column` ceiling holds their count.
- Money travels in JSON as a string of minor units, as ADR 0037 records,
  because an `int8` amount can exceed the safe integer range.
- Ids default to `gen_random_uuid()` while the supported Postgres major is 17;
  `uuidv7()` arrives with Postgres 18, and `database.sql.postgresMajor: 18` renders it.
- The `workflow-sdk` block keeps the `bigserial` columns of the Workflow world
  schema. That DDL is the SDK's own, and the world's migrations expect it.
- A service principal is a row in `auth.users` that can't sign in, not a kind of
  its own. Memberships, `created_by` columns and `auth.uid()` all reference
  `auth.users`, so a separate kind would need a second key in each of them. The
  row carries `app_metadata.bsb_service_principal`, which tells it apart from a
  person.

## Alternatives considered

- One ADR per block. That repeats the same reasoning dozens of times, and a
  reader can't see the standard as a whole.
- Compatibility shims for each renamed option and column. The blocks are
  pre-1.0, and the shims would keep the old, non-conforming behaviour reachable.

## Consequences

Apps get the standards without extra work, and a new block can't regress on
the ratcheted rules. The upgrade is breaking: renamed columns and options are
listed in the changeset's rename table, and module upgrade steps convert stored
rows. Revisit the `numeric` deviations if a domain needs exact integer units,
and the id default when Postgres 18 is the floor.

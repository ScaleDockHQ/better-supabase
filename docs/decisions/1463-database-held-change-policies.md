# 1463: The database holds the policy on how it may change

- Status: accepted
- Date: 2026-12-26
- Summary: A database records its change policy and data protection policy in `better_supabase.database_policies`; every CLI command that changes a database obeys it, `db diff` gates access widening as its own class, and optional event triggers refuse forbidden changes from raw SQL.

## Context

`db diff` stopped on data loss, and `--allow-data-loss` let it through. The flag is typed by whoever runs the command, so production had no say in what was planned for it, and an agent could add the flag. Nothing gated a change that opens rows: dropping a policy, turning row level security off or granting to `anon` passed as an ordinary change. A migration written by hand, `supabase db push` and the dashboard's SQL editor met no check at all.

Prisma 8 keeps a policy per database with a change strategy and a level for data loss. We add access widening, which matters more on Supabase, where the Data API serves every table a role can read.

## Decision

1. **The policy is a row in the database.** The `database-policies` block adds a one-row table in `better_supabase`: `change` (`migrate`, `reconcile`), `data_loss` and `access_widening` (`forbidden`, `consent`, `permitted`). No API role has a grant on it. A row, not a comment, a GUC or a config key: a schema diff ignores rows, a check constraint holds the values, and the config file describes the checkout, not the database. Without the table or the row the old behaviour holds (both strategies, `consent`).
2. **The CLI reads it from the target before it changes anything** (`src/cli/database-policy.ts`). A command declares its strategy: `db diff` plans a migration (`migrate`); `db reset`, `baseline apply`, `db partition` and DDL through `db query` and `doctor --yes` are direct changes (`reconcile`). `forbidden` throws `policy_forbids` whatever the flags are. A table that can't be read throws `policy_unreadable`. `db diff` plans on the local stack, so `--policy-url-stdin` names the database the migration is for and the stricter policy wins.
3. **Access widening is classified from the planner's deltas** (`src/create/access-widening.ts`), the structured before and after of each object, never from SQL text. A change that can't be proved to narrow counts, such as a rewritten `using`. An object the plan creates does not, because nobody could read it before, except a view that reads past row level security. It has its own flag, `--allow-access-widening`.
4. **SQL files are classified from the parse tree** (`src/cli/sql-effects.ts`), only for a database with a recorded policy. The parser can't look into a `do` block, so opaque statements are refused while a level is `forbidden`.
5. **`options.enforce` adds four event triggers.** `ddl_command_start` stores what is open in a transaction-local setting and `ddl_command_end` compares, because the catalog holds only the new state and a `grant` reports no object. `sql_drop` and `table_rewrite` see the loss. Objects created in the same transaction are exempt, and so are extension scripts, Supabase's service logins and schemas, and expired monthly partitions. It is off by default: a trigger on every DDL statement is a cost and a surprise the app should choose.
6. **Loosening a policy goes through `requireConsent`**, also on a local database, so an agent has to ask.

## Alternatives considered

- **A policy in `better-supabase.config.ts`.** Rejected because the person who runs the command can edit it, and two checkouts can disagree about one database.
- **Storing it as `alter database ... set` or a comment.** Rejected because any role can read the first, neither checks its values, and a declarative sync may plan the comment.
- **Letting `--allow-data-loss` cover access widening.** Rejected because the two need different reviewers and different evidence.
- **Classifying widening with regular expressions over the plan's SQL.** Rejected because `alter policy` and `grant` say nothing about the state before them.
- **`rls-guard` as the enforcement.** It undoes `disable row level security` silently and sees neither drops nor grants. It stays what it is; both can be installed.
- **Refusing data changes too, with triggers on every table.** Rejected: `truncate` and `delete` fire no event trigger, and a trigger per table is a different feature.

## Consequences

`db diff` stops on widening plans that passed before, and `PlanLike` requires `deltas`. The triggers do not stop the owner: it can edit the row, drop the triggers or set `session_replication_role`. The docs list these bypasses and an integration test pins them. A `revoke` followed by a column `grant` is refused, though together they narrow. Planning again after an accepted rename now uses a new shadow database, because the first one already holds the platform schemas; before, that failed on every Supabase stack, and a rename hint is one of the ways out a refusal names.

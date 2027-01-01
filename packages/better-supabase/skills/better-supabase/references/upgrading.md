# Upgrade better-supabase

A breaking change ships in a minor release, and each release that has one ships
a step in `upgrades/<from>-to-<to>/instructions.md`. Walk the steps in order. A
release without a step asks for nothing beyond the commands below.

## Find the version you come from

Take the first of these that answers, before you change the package:

1. The version in `node_modules`: `pnpm better-supabase --version`.
2. When the package is already updated, the installed skill copies that are not
   synced yet: `pnpm better-supabase skills list` shows a version for each.
3. The old line in the diff of the lockfile or `package.json`:
   `git log -p -- package.json`. A range such as `^0.114.0` counts as 0.114.

Below 0.95, move to 0.95 first with that release's CLI
(`npx better-supabase@0.95 upgrade`) and apply its migrations. Then start here
with `--from 0.95.0`.

## Walk the steps

1. Start from a clean git tree with passing tests, so each step is its own
   commit.
2. Update the package, then run `pnpm better-supabase skills install`, so the
   steps you read come from the release you go to. Do not run `upgrade` or
   `gen` yet: some steps ask for a check on the old files first.
3. Run `pnpm better-supabase skills steps --from <version> --json`. It lists
   each step with its `file`, a one-line summary per change under `breaking`,
   and the `codemods` to run. `--to <version>` stops earlier.
4. For each step, oldest first: open the file and read the section of every id
   under `breaking`. Skip one whose block or API the app does not use, after a
   search for the names in it. Run the step's codemods with `--dry-run` first,
   make the change, and commit.
5. After the last step, run `pnpm better-supabase upgrade` once. It brings
   block SQL from any release since 0.95 to this one. Then generate and apply
   the migration, as in the schema workflow of [SKILL.md](../SKILL.md); under
   the `migrations` workflow, `upgrade` writes it.
6. Run `pnpm better-supabase gen`, then `pnpm better-supabase doctor`, the
   typecheck and the tests, and commit the generated files. BS607 means
   `node_modules`, the lockfile and the block SQL name different releases: run
   the install command it prints. BS653 means a skill copy is stale.

Done when `gen --check`, `upgrade --check`, `doctor`, the typecheck and the
tests pass, and every id in the list was handled or skipped for a reason you
can name. Report the skipped ids to the user.

Stop and ask when a step changes who may do something, or asks for data work
before the migration. Those are the user's decisions, not a mechanical edit.

## Steps

| Step                                                         | Asks for                                                                                                                                                                                                                                                                  |
| ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [0.132 to 0.133](../upgrades/0.132-to-0.133/instructions.md) | `block-manifests`, `database-policies`, `one-hashed-contract`                                                                                                                                                                                                             |
| [0.130 to 0.131](../upgrades/0.130-to-0.131/instructions.md) | `retire-lifecycle-tag`                                                                                                                                                                                                                                                    |
| [0.129 to 0.130](../upgrades/0.129-to-0.130/instructions.md) | `knowledge-search-gaps`                                                                                                                                                                                                                                                   |
| [0.128 to 0.129](../upgrades/0.128-to-0.129/instructions.md) | `workflow-and-chat-sdk-runtime`                                                                                                                                                                                                                                           |
| [0.127 to 0.128](../upgrades/0.127-to-0.128/instructions.md) | `cli-error-format`                                                                                                                                                                                                                                                        |
| [0.124 to 0.125](../upgrades/0.124-to-0.125/instructions.md) | `optional-document-numbers`                                                                                                                                                                                                                                               |
| [0.122 to 0.123](../upgrades/0.122-to-0.123/instructions.md) | `custom-field-value-write-check`, `subject-export-permission`                                                                                                                                                                                                             |
| [0.119 to 0.120](../upgrades/0.119-to-0.120/instructions.md) | `approvals-tenant-scope`, `personal-api-key-scope`, `oauth-client-scopes`, `custom-field-write-permission`                                                                                                                                                                |
| [0.117 to 0.118](../upgrades/0.117-to-0.118/instructions.md) | `payment-provider-3`, `embedder-2`, `purge-aliases-removed`, `missing-tenant-error`, `agent-runtime-permissions`, `exact-number-codecs`, `comments-page-cursor`, `snapshot-3`, `generator-api-3`                                                                          |
| [0.116 to 0.117](../upgrades/0.116-to-0.117/instructions.md) | `purchase-invoice-approvals`, `stripe-payments-v3`                                                                                                                                                                                                                        |
| [0.115 to 0.116](../upgrades/0.115-to-0.116/instructions.md) | `durable-harness-route`, `connected-tools-watch`, `peer-ranges`                                                                                                                                                                                                           |
| [0.114 to 0.115](../upgrades/0.114-to-0.115/instructions.md) | `status-state-machines`, `outbox-event-keys`, `outbox-tenant-isolation`, `stock-count-variance`, `order-payment-cancelled`, `supabase-cli-3-6`, `typegen-0-11`                                                                                                            |
| [0.113 to 0.114](../upgrades/0.113-to-0.114/instructions.md) | `document-links`, `event-catalog`, `outbox-causation`, `state-machine-events`                                                                                                                                                                                             |
| [0.112 to 0.113](../upgrades/0.112-to-0.113/instructions.md) | `unused-table-grants`                                                                                                                                                                                                                                                     |
| [0.111 to 0.112](../upgrades/0.111-to-0.112/instructions.md) | `problem-details-answers`, `person-only-functions`, `json-ld-graph`, `mcp-tool-permission`, `critical-observation-alerts`, `openapi-3-2`, `pass-holder-email`, `basis-points`, `ratelimit-header`, `scim-group-roles`, `xaf-4`, `ubl-spec-pin`, `warranty-asset-optional` |
| [0.108 to 0.109](../upgrades/0.108-to-0.109/instructions.md) | `keyset-paging`, `problem-details`, `tool-permissions`, `actor-approvals`, `identity-defaults`, `data-conventions`, `consent-defaults`, `purge-renames`, `funding-claim-approval`, `shift-assignee-optional`                                                              |
| [0.107 to 0.108](../upgrades/0.107-to-0.108/instructions.md) | `configuration-error-kind`                                                                                                                                                                                                                                                |
| [0.105 to 0.106](../upgrades/0.105-to-0.106/instructions.md) | `organization-attribute-keys`, `import-chunk-waiting`                                                                                                                                                                                                                     |
| [0.103 to 0.104](../upgrades/0.103-to-0.104/instructions.md) | `provider-record-type-keys`, `reorder-supplier`, `extension-filled-columns`                                                                                                                                                                                               |
| [0.102 to 0.103](../upgrades/0.102-to-0.103/instructions.md) | `block-permission-keys`, `membership-client-writes`                                                                                                                                                                                                                       |
| [0.101 to 0.102](../upgrades/0.101-to-0.102/instructions.md) | `ended-session-tokens`, `approval-outcome-fields`, `inventory-read-fields`, `json-schema-draft-07`, `mcp-table-operations`, `mcp-result-budget`, `pg-net-http-post`, `realtime-join-guard`, `request-concurrency`                                                         |
| [0.100 to 0.101](../upgrades/0.100-to-0.101/instructions.md) | `mcp-default-features`, `tenant-policy-array-form`, `usage-and-audit-options`, `bucket-root`                                                                                                                                                                              |
| [0.97 to 0.98](../upgrades/0.97-to-0.98/instructions.md)     | `upgrade-floor`, `block-method-aliases`, `api-key-scopes`, `auth-and-adapter-aliases`, `stripe-sync-engine-1`                                                                                                                                                             |

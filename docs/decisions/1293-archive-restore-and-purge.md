# 1293: Define archive, restore and purge in one living record

- Status: accepted (living record)
- Date: 2026-12-06
- Summary: Archive, restore and purge for block records, with the per-block outcomes (living record)
- Absorbs: 0346, 0839, 0851, 1024, 1025, 1026, 1028, 1040, 1041, 1042, 1043,
  1044, 1045, 1046, 1047, 1048, 1049, 1050, 1051, 1052, 1053, 1054, 1078, 1079,
  1080, 1081, 1082, 1083, 1084, 1085
- Summarizes, still active: 1027

## Context

The block consistency audit found two gaps. EX-1206 counted 37 blocks that
archive and only 16 that restore, and EX-1207 counted 58 blocks that delete,
most with no archive, so the name `delete` told a caller nothing about whether
the record could come back. Lanes I and Y2 answered both in 31 ADRs between
0346 and 1085: one ADR set each rule, and one ADR per block or slice applied
it. Most of each slice ADR is a migration note that the 0.66 to 0.67 guide
already holds.

This record states the lifecycle contract once and records what each block
got. Thirty of the 31 ADRs move to `docs/decisions/archive/` and keep their
numbers; 1027, whose closed list of ending verbs governs every event type,
stays active. Every code comment, docs page and changeset that cites one of
them still resolves, and the Ledger below says what each number decided.

## Decision

### The record lifecycle contract

- **The column.** A block row that is hidden but kept carries `archived_at`
  (timestamptz, null while active), the name ADR 0246 gives the state. The
  `drive_nodes`, `memories` and `messages` tables renamed `deleted_at` to
  `archived_at` through `column` rows in `api/naming.json`; their logical
  field stays `deletedAt`. `deleted_at` stays for `auth.users`, the
  organizations block's `deleteMode: 'soft'` (a deletion the data-lifecycle
  module purges, not an archive) and the column an app table gets from
  `softDelete`
  ([0346](archive/0346-soft-deleted-block-rows-carry-archived-at.md)). A
  block that adds an archive to an adoptable table makes the column optional:
  a custom table that does not map `archivedAt` gets no archive functions and
  keeps the list signature it had
  ([1051](archive/1051-archive-and-restore-a-form-submission.md),
  [1053](archive/1053-archive-and-restore-a-score-model.md)). Where the entity
  already has an `archived` status (products, variants, courses), the archive
  sets that status and adds no column
  ([1045](archive/1045-archive-restore-and-purge-for-meetings-and-courses.md),
  [1048](archive/1048-archive-restore-and-purge-for-products.md)).
- **Every archive pairs with a restore.** `restore` clears the archive under
  the same permission key as `archive`; there is no separate restore key
  ([0839](archive/0839-pair-every-archive-with-a-restore.md)). A block whose
  SQL archive already takes an `archived` flag keeps the flag, and its client
  `restore` calls it with `archived: false`
  ([1024](archive/1024-restore-aliases-for-archive-flags.md)). Archive and
  restore are idempotent: archiving an archived record or restoring an active
  one returns it unchanged and records nothing
  ([1025](archive/1025-restore-for-blocks-without-one.md),
  [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md)).
  A restore never puts a record back into force on its own: a care plan, a
  content entry and a course come back as drafts, a pipeline is not the
  default again, a score model or care rule keeps its `enabled` or `active`
  flag, and a restored child needs an active parent
  ([1026](archive/1026-restore-for-the-remaining-archive-blocks.md),
  [1040](archive/1040-restore-a-care-plan-as-a-draft.md)).
- **What an archive does.** The archived record leaves the default list and
  every derived read (totals, schedules, evaluations, storefronts), and the
  list takes `includeArchived` or an `archived` filter to show it. A read by id
  still returns it, so links and history keep working. Writes that would
  change it or hang new work on it fail with an `<BLOCK>_ARCHIVED` code
  (SQLSTATE 55000) until it is restored. An archive is refused while the
  record still holds something live, such as a shipment in transit, an
  upcoming booking, a running timer or a locked note
  ([1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md),
  [1046](archive/1046-archive-restore-and-purge-for-time-entries.md),
  [1047](archive/1047-archive-restore-and-purge-for-activities.md)).
- **Purge is the hard delete of a record that has an archive.** Where an
  entity has `archive`, its hard delete is named `purge` (client method,
  `purge_*` SQL function, `<entity>.purged` event). It needs
  `permissions.purge`, which falls back to the key the delete used (the
  block's `manage` key, or the author, owner or creator rule), so no role
  migration is needed. `delete` stays the name only for records with no
  archive
  ([0851](archive/0851-purge-is-the-hard-delete-of-a-record-with-an-archive.md)).
  Where a purge removes other people's data (a drive's content, a program's
  enrollments, an agent's installs), it needs the record to be archived first
  or the moderate key even for the owner
  ([1080](archive/1080-archive-and-restore-an-agent.md),
  [1084](archive/1084-archive-and-restore-a-drive.md),
  [1085](archive/1085-archive-and-restore-an-enrollment-program.md)).
- **Events and audit.** Each archive and restore records `<entity>.archived`
  and `<entity>.restored` once, with an audit row in the same transaction
  ([0839](archive/0839-pair-every-archive-with-a-restore.md)). Event verbs
  that end a record are a closed vocabulary: ADR 0699 fixes `cancelled`,
  `voided`, `closed`, `withdrawn`, `revoked` and `rejected`, domain verbs
  with their own meaning (`expired`, `disabled`, `ended`, `retired` and
  others) stay, and `check:naming` fails on the `bannedEnding` keys of
  `api/naming.json` (`aborted`, `abandoned`, `dismissed`, `discarded`,
  `deactivated`, `invalidated`, `finished`, `stopped`, `terminated`). The
  `endingExceptions` list names `lease.terminated` and
  `medication_order.stopped`, fails when a listed type no longer exists, and
  only shrinks
  ([1027](1027-closed-vocabulary-for-event-verbs-that-end-a-record.md)).

### Which records get an archive

An entity gets an archive and a restore when it holds a record that a person
entered or an outside party relies on, and a user can delete it by mistake. An
archive costs a column, two functions, two events, a list filter, a migration
and golden SQL, so the other entities keep `delete`
([1041](archive/1041-where-delete-stays-and-where-archive-comes-first.md)).
The 33 delete-only entities of EX-1207 fall into three groups.

1. **Archive comes first.** Records a person enters get archive, restore and
   purge, each after a review of every read path that must hide the archived
   row: announcements, maintenance plans, funding claims, meetings, courses,
   time entries, activities, products, product variants and posts
   ([1042](archive/1042-archive-restore-and-purge-for-announcements.md) to
   [1049](archive/1049-archive-restore-and-purge-for-product-variants.md),
   [1078](archive/1078-archive-restore-and-purge-for-posts.md)).
2. **A lifecycle state already ends the record.** The archive must hide the
   same rows the state hides, and a second way to hide a record would disagree
   with the state. Employees keep offboarding, calendar events keep
   `cancelled` and expenses keep their terminal statuses as the archive; each
   renames its delete to `purge` and adds no `archive` or `restore`
   ([1079](archive/1079-purge-an-employee-and-keep-offboarding-as-the-archive.md),
   [1081](archive/1081-purge-a-calendar-event-and-keep-cancelled-as-the-archive.md),
   [1082](archive/1082-purge-an-expense-and-keep-its-status-as-the-archive.md)).
   A form submission's status does not hide the row, so it gets an archive
   ([1050](archive/1050-group-two-lifecycle-states-and-delete.md),
   [1051](archive/1051-archive-and-restore-a-form-submission.md)).
3. **Configuration and credentials.** The lifecycle verb is revoke or
   disable, and a delete is the purge. A credential, hostname or OAuth client
   gets no archive, because a hidden secret that a restore turns back on is a
   secret nobody decided to reactivate. Six configuration entities whose
   delete destroys records with their dependents get archive, restore and
   purge: score models, care rules, agents, field definitions, drives and
   enrollment programs
   ([1052](archive/1052-group-three-configuration-and-credentials.md)). The
   revoke semantics are tested in
   `supabase/tests/database/credential_hostname_oauth_revoke.test.sql`.

**Where delete stays.** Twenty-eight entities keep `delete` with no archive,
by decision. From ADR 1041: `reaction`, `saved_view`,
`acknowledgement_assignment`, `team_member` (a join row) and `field_value`.
From ADR 1050: `review` (`rejected` already hides it), `inspection_finding`
(locked by a closed inspection), `case_action` (a link row), `message`
(already a tombstone that sets `archived_at`), `version` (an immutable
snapshot) and `organization` (`deleteMode` picks soft, lifecycle or hard).
From ADR 1052: `flag`, `automation`, `segment`, `sequence`, `tag`,
`approval_policy`, `connector`, `credential`, `ai_provider_key`,
`oauth_client`, `incoming_webhook`, `hostname`, `ssf_stream`, `sso_domain`,
`scim_user`, `scim_group` and `marketplace_installation`. A draft (an unissued
invoice, a draft form submission or funding claim) is also deleted or purged,
not archived.

### Rule for new work

A new block with records follows this record: it decides which group each
entity is in, gives an entity in group one an optional `archived_at`, an
idempotent `archive` and `restore` under one key with their events, and names
its hard delete `purge` behind `permissions.purge`. A per-block rollout is a
commit, a changeset and a row in the Per-block outcomes table below, not a new
ADR. A new ADR is for a change to the contract itself, such as a new group, a
new ending verb that needs an exception, or a purge that needs a new key.

## Per-block outcomes

| Block                       | Archive                                    | Restore                            | Purge                                     | Notes                                                                             | ADR                                                                                                                                                                                                        |
| --------------------------- | ------------------------------------------ | ---------------------------------- | ----------------------------------------- | --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `drive`                     | `archiveDrive`; nodes carry `archived_at`  | `restoreDrive`                     | `purgeDrive`, needs an archived drive     | A legal hold still blocks a purge (`DRIVE_HELD`); archiving a drive is not a lock | [0346](archive/0346-soft-deleted-block-rows-carry-archived-at.md), [1084](archive/1084-archive-and-restore-a-drive.md)                                                                                     |
| `memory`, `messages`        | `archived_at` (renamed from `deleted_at`)  | none                               | none                                      | The column marks a soft delete; a deleted message is a tombstone                  | [0346](archive/0346-soft-deleted-block-rows-carry-archived-at.md), [1050](archive/1050-group-two-lifecycle-states-and-delete.md)                                                                           |
| `leave`                     | `archiveType`                              | `restoreType`                      | none                                      | `leave_type`                                                                      | [0839](archive/0839-pair-every-archive-with-a-restore.md)                                                                                                                                                  |
| `qualifications`            | `archiveType`                              | `restoreType`                      | none                                      | `qualification_type`                                                              | [0839](archive/0839-pair-every-archive-with-a-restore.md)                                                                                                                                                  |
| `donations`                 | `archiveFund`                              | `restoreFund`                      | none                                      | `donation_fund`                                                                   | [0839](archive/0839-pair-every-archive-with-a-restore.md)                                                                                                                                                  |
| `expenses`                  | category: `archiveCategory`; expense: none | category: `restoreCategory`        | `purgeExpense`                            | The expense status is the archive; `deleteSubmitted` keeps its name               | [0839](archive/0839-pair-every-archive-with-a-restore.md), [1082](archive/1082-purge-an-expense-and-keep-its-status-as-the-archive.md)                                                                     |
| `teams`                     | `archive`                                  | `restore`                          | `purge`, `purge_team`                     | First rename of `delete` to `purge`; `team_member` keeps `delete`                 | [0851](archive/0851-purge-is-the-hard-delete-of-a-record-with-an-archive.md)                                                                                                                               |
| `legal-entities`            | `archive` (not the default entity)         | `restore` (before lane I)          | none                                      | Unchanged by lane I                                                               | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `deals`                     | `archive_deal(archived)`                   | `restore`                          | `purge`, `purge_deal`                     | `delete_deal` and `remove` are deprecated aliases (1341)                          | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `tasks`                     | `archive_task(s)(archived)`                | `restore` (id or ids)              | `purge` (id or ids), `purge_task(s)`      | `delete_task(s)` and `remove` are deprecated aliases (1341)                       | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `messaging`, `channels`     | `archive_conversation`, `archive_channel`  | `restore`                          | none                                      | Both record `conversation.restored`                                               | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `collections`               | `archive_collection(archived)`             | `restore`                          | none                                      |                                                                                   | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `accounting`                | `archive_accounting_account(archived)`     | `restoreAccount`                   | none                                      | Records `accounting_account.archived` and `.restored`                             | [1024](archive/1024-restore-aliases-for-archive-flags.md)                                                                                                                                                  |
| `cases`                     | `archiveKind`                              | `restoreKind`                      | none                                      | `case_action` keeps `delete`                                                      | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `lims`                      | `archiveMethod`                            | `restoreMethod`                    | none                                      |                                                                                   | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `contacts`                  | `archive_company`, `archive_person` (flag) | `restoreCompany`, `restorePerson`  | none                                      |                                                                                   | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `consents`                  | `archivePurpose`                           | `restorePurpose`                   | none                                      | Records `consent_purpose.updated`, not `archived` or `restored`                   | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `shifts`                    | `archiveTemplate`                          | `restoreTemplate`                  | none                                      | Records `shift_template.archived` and `.restored`                                 | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `observations`              | `archiveDefinition`                        | `restoreDefinition`                | none                                      | Records `observation_definition.updated`                                          | [1025](archive/1025-restore-for-blocks-without-one.md)                                                                                                                                                     |
| `assets`                    | `archiveLocation`                          | `restoreLocation`                  | none                                      | A restored location needs an active parent                                        | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `medications`               | `archiveMedication`                        | `restoreMedication`                | none                                      | Records `medication.archived` and `.restored`                                     | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `compliance`                | `archivePolicy`                            | `restorePolicy`                    | none                                      | Records `compliance_policy.archived` and `.restored`                              | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `content`                   | `archive`                                  | `restore`, as a draft              | none                                      |                                                                                   | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `option-sets`               | `archiveItem`                              | `restoreItem`                      | none                                      |                                                                                   | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `pipelines`                 | `archive`, `archiveStage`                  | `restore`, `restoreStage`          | none                                      | A restored pipeline is not the default; moved records stay moved                  | [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                                                                                                                                           |
| `invoices`                  | `archive`, any status                      | `restore`                          | none; `delete` removes a draft only       | Opt-in `archivedAt`; unmapped fails with `INVOICE_ARCHIVE_UNSUPPORTED`            | [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md)                                                                                                                          |
| `risks`                     | `archive`                                  | `restore`                          | none                                      |                                                                                   | [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md)                                                                                                                          |
| `shipments`                 | `archive`, finished shipments only         | `restore`                          | none                                      | `SHIPMENT_ACTIVE` while in transit                                                | [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md)                                                                                                                          |
| `bookings`                  | `archive`, cancelled or ended only         | `restore`                          | none                                      | `BOOKING_ACTIVE` for an upcoming booking; `includeArchived` lists them            | [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md)                                                                                                                          |
| `care-plans`                | `archive` (ends open actions)              | `restore`, as a draft              | none                                      | Ended actions stay ended                                                          | [1040](archive/1040-restore-a-care-plan-as-a-draft.md)                                                                                                                                                     |
| `announcements`             | `archive`                                  | `restore`                          | `purge`                                   | `active_announcements` never returns an archived row                              | [1042](archive/1042-archive-restore-and-purge-for-announcements.md)                                                                                                                                        |
| `maintenance`               | `archivePlan`                              | `restorePlan`                      | `purgePlan`                               | An archived plan is never due                                                     | [1043](archive/1043-archive-restore-and-purge-for-maintenance-plans.md)                                                                                                                                    |
| `funding`                   | `archiveClaim`, answered claims only       | `restoreClaim`                     | `purgeClaim`, drafts                      | `invoice_funding_claim` refuses an archived claim                                 | [1044](archive/1044-archive-restore-and-purge-for-funding-claims.md)                                                                                                                                       |
| `meetings`                  | `archive`, held or cancelled               | `restore`                          | `purge`, planned or cancelled             | `get_meeting` still reads an archived meeting                                     | [1045](archive/1045-archive-restore-and-purge-for-meetings-and-courses.md)                                                                                                                                 |
| `courses`                   | `archive`, the `archived` status           | `restore`, as a draft              | `purge`                                   | No column                                                                         | [1045](archive/1045-archive-restore-and-purge-for-meetings-and-courses.md)                                                                                                                                 |
| `time-entries`              | `archive`                                  | `restore`, rechecks overlap        | `purge`                                   | Partial overlap constraint; `archived_at` is a locked column                      | [1046](archive/1046-archive-restore-and-purge-for-time-entries.md)                                                                                                                                         |
| `activities`                | `archive`, not a locked note               | `restore`                          | `purge`                                   | Search reads `archivedAt` as `deletedAt`                                          | [1047](archive/1047-archive-restore-and-purge-for-activities.md)                                                                                                                                           |
| `catalog`                   | `archiveProduct`, `archiveVariant`         | `restoreProduct`, `restoreVariant` | `purgeProduct`, `purgeVariant`            | Status based; variants need `columns.variants.status`                             | [1048](archive/1048-archive-restore-and-purge-for-products.md), [1049](archive/1049-archive-restore-and-purge-for-product-variants.md)                                                                     |
| `forms`                     | `archive_form_submission`, not a draft     | `restore_form_submission`          | `purge_form_submission`                   | `form_nps` leaves archived answers out                                            | [1050](archive/1050-group-two-lifecycle-states-and-delete.md), [1051](archive/1051-archive-and-restore-a-form-submission.md)                                                                               |
| `scores`                    | `archive_score_model`                      | `restore_score_model`              | `purgeModel`                              | `SCORES_MODEL_ARCHIVED`                                                           | [1053](archive/1053-archive-and-restore-a-score-model.md)                                                                                                                                                  |
| `clinical-decision-support` | `archive_care_rule`                        | `restore_care_rule`                | `purgeRule`                               | An archived rule raises no new alert                                              | [1054](archive/1054-archive-and-restore-a-care-rule.md)                                                                                                                                                    |
| `posts`                     | `archive`, author or moderator             | `restore`                          | `purge`                                   | Moderation states are separate from the archive                                   | [1078](archive/1078-archive-restore-and-purge-for-posts.md)                                                                                                                                                |
| `employees`                 | offboarding is the archive                 | none (a rehire is a new employee)  | `purge`                                   | Hooks renamed to `before_employee_purge`, `after_employee_purge`                  | [1079](archive/1079-purge-an-employee-and-keep-offboarding-as-the-archive.md)                                                                                                                              |
| `agents`                    | `archive_agent`                            | `restore_agent`                    | `purge`, needs the moderate key           | `AGENT_ARCHIVED`; uninstalling stays possible                                     | [1080](archive/1080-archive-and-restore-an-agent.md)                                                                                                                                                       |
| `calendar`                  | `cancelled` is the archive                 | none                               | `purge`                                   | `permissions.delete` is still read when `purge` is unset                          | [1081](archive/1081-purge-a-calendar-event-and-keep-cancelled-as-the-archive.md)                                                                                                                           |
| `custom-fields`             | `archive_field_definition`                 | `restore_field_definition`         | `purgeDefinition`                         | Values stay readable; `field_value` keeps `delete`                                | [1083](archive/1083-archive-and-restore-a-field-definition.md)                                                                                                                                             |
| `enrollments`               | `archive_enrollment_program`               | `restore_enrollment_program`       | `purgeProgram`, needs an archived program | Existing enrollments keep their progress                                          | [1085](archive/1085-archive-and-restore-an-enrollment-program.md)                                                                                                                                          |
| 28 delete-only entities     | none                                       | none                               | `delete` stays                            | Listed under "Where delete stays"                                                 | [1041](archive/1041-where-delete-stays-and-where-archive-comes-first.md), [1050](archive/1050-group-two-lifecycle-states-and-delete.md), [1052](archive/1052-group-three-configuration-and-credentials.md) |

## Ledger

| ADR                                                                               | Decision                                                                                                                                                      |
| --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [0346](archive/0346-soft-deleted-block-rows-carry-archived-at.md)                 | Renamed `deleted_at` to `archived_at` on `drive_nodes`, `memories` and `messages`, and listed the `deleted_at` columns that stay.                             |
| [0839](archive/0839-pair-every-archive-with-a-restore.md)                         | Paired every archive with a restore under the same key, with `archived` and `restored` events, starting with four reference types.                            |
| [0851](archive/0851-purge-is-the-hard-delete-of-a-record-with-an-archive.md)      | Named the hard delete of a record with an archive `purge`, behind `permissions.purge` falling back to `manage`, starting with `teams`.                        |
| [1024](archive/1024-restore-aliases-for-archive-flags.md)                         | Gave blocks whose archive takes an `archived` flag a client `restore` and a `restored` event, with no new SQL function.                                       |
| [1025](archive/1025-restore-for-blocks-without-one.md)                            | Added restores to cases, lims, contacts, consents, shifts and observations (slice 4a).                                                                        |
| [1026](archive/1026-restore-for-the-remaining-archive-blocks.md)                  | Added restores to assets, medications, compliance, content, option-sets and pipelines, and deferred care plans and four blocks without an archive (slice 4b). |
| [1027](1027-closed-vocabulary-for-event-verbs-that-end-a-record.md)               | Renamed no event and closed the ending vocabulary with `bannedEnding` and a shrinking `endingExceptions` list in `check:naming`.                              |
| [1028](archive/1028-archive-methods-for-invoices-risks-shipments-and-bookings.md) | Gave invoices, risks, shipments and bookings an archive and a restore, refusing records that still hold stock or a slot.                                      |
| [1040](archive/1040-restore-a-care-plan-as-a-draft.md)                            | Restored an archived care plan as a draft whose ended actions stay ended.                                                                                     |
| [1041](archive/1041-where-delete-stays-and-where-archive-comes-first.md)          | Set the test for which entities get an archive, kept `delete` for five, and ordered the rest into three groups.                                               |
| [1042](archive/1042-archive-restore-and-purge-for-announcements.md)               | Gave announcements archive, restore and purge, replacing `remove`.                                                                                            |
| [1043](archive/1043-archive-restore-and-purge-for-maintenance-plans.md)           | Gave maintenance plans archive, restore and purge; an archived plan is never due.                                                                             |
| [1044](archive/1044-archive-restore-and-purge-for-funding-claims.md)              | Gave funding claims an archive for answered claims and a purge for drafts.                                                                                    |
| [1045](archive/1045-archive-restore-and-purge-for-meetings-and-courses.md)        | Gave meetings an `archived_at` archive and courses a status archive that restores as a draft, both with purge.                                                |
| [1046](archive/1046-archive-restore-and-purge-for-time-entries.md)                | Gave time entries archive, restore and purge, removed archived entries from every total, and put `archived_at` under the week lock.                           |
| [1047](archive/1047-archive-restore-and-purge-for-activities.md)                  | Gave activities archive, restore and purge, refusing a locked note.                                                                                           |
| [1048](archive/1048-archive-restore-and-purge-for-products.md)                    | Wrapped the product `archived` status in archive and restore, and renamed `delete_product` to `purge_product`.                                                |
| [1049](archive/1049-archive-restore-and-purge-for-product-variants.md)            | Wrapped the variant status in archive and restore, refused archived variants in the cart, and renamed the delete to purge.                                    |
| [1050](archive/1050-group-two-lifecycle-states-and-delete.md)                     | Kept `delete` for six entities whose state or guard already ends the record, and gave form submissions an archive.                                            |
| [1051](archive/1051-archive-and-restore-a-form-submission.md)                     | Gave form submissions archive, restore and purge, refusing drafts.                                                                                            |
| [1052](archive/1052-group-three-configuration-and-credentials.md)                 | Kept `delete` for seventeen configuration and credential entities and gave six an archive in their own slices.                                                |
| [1053](archive/1053-archive-and-restore-a-score-model.md)                         | Gave score models archive, restore and purge; an archived model computes nothing.                                                                             |
| [1054](archive/1054-archive-and-restore-a-care-rule.md)                           | Gave care rules archive, restore and purge; an archived rule raises no new alert.                                                                             |
| [1078](archive/1078-archive-restore-and-purge-for-posts.md)                       | Gave posts archive, restore and purge, open to the author and moderators, separate from moderation states.                                                    |
| [1079](archive/1079-purge-an-employee-and-keep-offboarding-as-the-archive.md)     | Kept offboarding as the employee archive and renamed the delete to purge.                                                                                     |
| [1080](archive/1080-archive-and-restore-an-agent.md)                              | Gave agents archive, restore and purge, with purge behind the moderate key for the owner too.                                                                 |
| [1081](archive/1081-purge-a-calendar-event-and-keep-cancelled-as-the-archive.md)  | Kept `cancelled` as the calendar event archive and renamed the delete to purge.                                                                               |
| [1082](archive/1082-purge-an-expense-and-keep-its-status-as-the-archive.md)       | Kept the expense status as the archive and renamed the delete to purge.                                                                                       |
| [1083](archive/1083-archive-and-restore-a-field-definition.md)                    | Gave field definitions archive, restore and purge, keeping their values readable.                                                                             |
| [1084](archive/1084-archive-and-restore-a-drive.md)                               | Gave drives archive, restore and purge, with purge only for an archived drive.                                                                                |
| [1085](archive/1085-archive-and-restore-an-enrollment-program.md)                 | Gave enrollment programs archive, restore and purge, with purge only for an archived program.                                                                 |

## Open items

- Done on 2026-12-10 ([1341](1341-renamed-lifecycle-names-keep-a-deprecated-alias.md)):
  `deals`, `tasks` and initiatives name their hard delete `purge`, with
  `purge_deal`, `purge_task`, `purge_tasks`, `purge_initiative` and the events
  `deal.purged`, `task.purged` and `initiative.purged`. The old functions,
  events and the `remove` method stay as deprecated aliases for one minor
  release. `initiative.restored` was already recorded, and the projects block
  gained `archiveInitiative`, `restoreInitiative` and `purgeInitiative`.
- Done on 2026-12-10: shift templates, the medication catalog, compliance
  policies and accounting accounts record `<entity>.archived` and
  `<entity>.restored`, and an archive or restore that changes nothing records
  nothing. Consents and observations still record `<entity>.updated` for both.
  ADRs 1024 to 1026 accepted this per block; it falls short of the event rule
  of ADR 0839 and is the one open archive-event gap.
- ADR 1024 listed a facilities restore (`maintenance_request.restored`). The
  facilities block is gone, and leases now holds maintenance requests, so the
  row no longer applies.
- `blocks/name-registry.generated.ts` still lists the old `delete_*` names next
  to the `purge_*` ones for several blocks (agents, care rules, field
  definitions, enrollment programs, form submissions, score models, teams).
  The modules no longer name them, so `pnpm catalog` drops them; run it.
- `tests/sql/purge-names.test.ts` fails on a record with an archive that
  defines `delete_<x>` and no `purge_<x>`. `invoices.delete_invoice` is the one
  listed exception, because a draft is deleted, not purged.
- Remove the deprecated `delete_deal`, `delete_task`, `delete_tasks` and
  `remove_initiative` functions, the `deal.deleted`, `task.deleted` and
  `initiative.deleted` events and the `remove` methods in the next minor
  release.

## Alternatives considered

Keep one ADR per block rollout: every new block would add a number that
repeats the contract, and the contract would stay scattered across 31 files.
Delete the absorbed ADRs: code comments, docs pages and changesets cite their
numbers, so they stay readable in `archive/`.

## Consequences

The lifecycle contract has one place to read and one table to update. A new
block's rollout lands as a commit and a row here. A change to the contract
itself, such as closing one of the open items differently from ADR 0851, still
needs its own ADR, which then amends this record.

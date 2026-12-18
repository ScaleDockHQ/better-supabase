import type { RelationKindOptions } from "../blocks/relations/options.ts";
import type { BlockSqlContext } from "./context.ts";

/**
 * What a block adds to a generic block's SQL through `contributes`, keyed by
 * the generic block. The generic block reads the contributions of every
 * installed instance whose `uses` names it, so it never names its consumers.
 */
export interface BlockContributions {
  readonly "access-requests": AccessGrantContribution;
  readonly accounting: AccountingContribution;
  readonly acknowledgements: AcknowledgementContribution;
  readonly approvals: ApprovalContribution;
  readonly "bulk-actions": BulkActionContribution;
  readonly consents: ConsentPurposeContribution;
  readonly "document-links": DocumentContribution;
  readonly "field-encryption": FieldCipherContribution;
  readonly housekeeping: HousekeepingContribution;
  readonly imports: ImportTargetContribution;
  readonly numbering: NumberingContribution;
  readonly "option-sets": OptionSetContribution;
  readonly periods: PeriodContribution;
  readonly pipelines: PipelineContribution;
  readonly relations: RelationContribution;
  readonly "share-links": ShareLinkContribution;
  readonly "state-machine": StateMachineContribution;
  readonly subjects: SubjectContribution;
  readonly templates: TemplateContribution;
}

/** `BlockSql.contributes`: one function per generic block it adds to. */
export type BlockContributes = {
  readonly [K in keyof BlockContributions]?: (
    own: BlockSqlContext,
    target: BlockSqlContext,
  ) => readonly BlockContributions[K][];
};

/**
 * A purpose the contributing block sends under. The `consents` block renders it
 * as a system purpose (no organization), so an app can name it on a send and
 * the `requires_consent` gate holds the send back until the record consented.
 */
export interface ConsentPurposeContribution {
  /** The purpose key, such as `outreach_email`. */
  readonly key: string;
  readonly title: string;
  readonly description?: string;
  /** Defaults to `consent`; any other basis never gates a send. */
  readonly legalBasis?:
    | "consent"
    | "contract"
    | "legal_obligation"
    | "vital_interest"
    | "public_task"
    | "legitimate_interest";
}

/**
 * A document type the contributing block owns (ADR 1422): where its rows and
 * lines are, what reading one needs, which statuses cancel it, and the lineage
 * the block kept before `document-links` was the store. The `document-links`
 * block links these types without an entry in `blocks.document-links.on`, whose
 * settings win over these.
 */
export interface DocumentContribution {
  /** The document type, after the instance's entity names. */
  readonly type: string;
  /** The type before any rename, when lineage was stored under it. */
  readonly was?: string;
  /** `"schema"."table"`, quoted. */
  readonly table: string;
  /** Column names, unquoted. */
  readonly id: string;
  readonly tenant: string;
  /** The permission key that reads the type, as a SQL literal. */
  readonly read: string;
  readonly lines?: {
    /** `"schema"."table"`, quoted. */
    readonly table: string;
    readonly id: string;
    readonly parent: string;
    readonly quantity: string;
  };
  /** The statuses that cancel the document. */
  readonly cancel?: {
    readonly column: string;
    readonly values: readonly string[];
  };
  /**
   * Queries over the lineage the block's own columns hold, copied into
   * `document_links` once. Each returns the columns of `STORED_LINK_COLUMNS`,
   * in that order.
   */
  readonly stored?: readonly string[];
}

/**
 * A column the contributing block writes ciphertext to with the
 * field-encryption block's keys. `rotate_field_key` encrypts its values again
 * under the new key, and `field_key_status` counts the encrypted fields.
 */
export interface FieldCipherContribution {
  /** The table, qualified and quoted. */
  readonly table: string;
  /** The ciphertext column, quoted. */
  readonly column: string;
  /** The key owner of row `x` as text, such as `'tenant:' || x.tenant_id::text`. */
  readonly owner: string;
  /**
   * How many encrypted fields owner `owner` (a text expression) has here, as
   * SQL.
   */
  readonly fields: (owner: string) => string;
}

/**
 * A recurring cleanup the contributing block asks the maintenance dispatcher to
 * run: `better_supabase.maintenance()` calls `function` when `every` has passed
 * since the job last ran.
 */
export interface HousekeepingContribution {
  /** The job's name, unique across the installed blocks. */
  readonly job: string;
  /**
   * The qualified function to call with no arguments, such as
   * `better_supabase.purge_webhooks`. Its arguments all need defaults.
   */
  readonly function: string;
  /** How long to wait between runs, as a Postgres interval such as `15 minutes`. */
  readonly every: string;
}

/**
 * A kind of document the contributing block books in the accounting block.
 * `accounting_post_source` calls `lines` with the document's id and books what
 * it returns once per document.
 */
export interface AccountingContribution {
  /** The source type entries carry, such as `invoice`. */
  readonly source: string;
  /** The journal type the entry goes to unless the document names one. */
  readonly journal: "sales" | "purchase" | "bank" | "cash" | "general";
  /**
   * The qualified function `(source_id text) returns jsonb` that describes the
   * entry: `{ organizationId, entryDate, currency, reference, memo, journal?,
   * journalId?, lines: [{ role | accountId | accountCode, debit | credit,
   * currency?, taxRateBps? | taxCode?, partyId?, dimensions?, description? }]
   * }`, with amounts in the document's currency, or `null` when there is
   * nothing to book. `journalId` picks one journal of the organization over the
   * first journal of the type.
   */
  readonly lines: string;
}

/**
 * A subject type of the contributing block whose current version is a column on
 * its row, for when the app doesn't set
 * `blocks.acknowledgements.on.<type>.versionColumn` itself.
 */
export interface AcknowledgementContribution {
  /** The subject type, after the instance's entity names. */
  readonly subject: string;
  /** The column that holds the current version's id (a `versions` row). */
  readonly versionColumn: string;
  /**
   * The record's table, for when neither `on` nor `config.recordTypes` names
   * the type: `{ table, idType?, tenant?, permission? }` as in `on.<type>`.
   */
  readonly record?: {
    readonly table: string;
    readonly idType?: string;
    readonly tenant?: string;
    readonly permission?: string;
  };
}

/**
 * The `accessGrant` contribution: how a record access request on `subject`
 * grants access, instead of a `subject_members` row. `grant` is the qualified
 * name of a function `(subject_id text, user_id uuid, action text, ends_at
 * timestamptz)`, such as `drive_grant_access`. Access requests call it when a
 * request is approved or an emergency opens, and again with `ends_at = now()`
 * when the access ends early; it grants until `ends_at` and replaces the grant
 * it made before for the same user.
 */
export interface AccessGrantContribution {
  /** The subject type, which also declares `subjects.<type>.team`. */
  readonly subject: string;
  readonly grant: string;
  /**
   * A function `(subject_id text) returns uuid[]`: who approves a request on a
   * record that has no team lead, before the holders of `subjects.manage`.
   */
  readonly approvers?: string;
}

/** SQL expressions for the approval request being decided. */
export interface ApprovalRequestSql {
  /** The request's id. */
  readonly id: string;
  /** The request's subject id, as text. */
  readonly subjectId: string;
  /** The decision's comment. */
  readonly comment: string;
  /** The user whose decision this is, as uuid. */
  readonly approver: string;
}

/**
 * A kind of period the contributing block takes part in closing (ADR 0197). The
 * `periods` block lists the kind in `period_for`, asks `blockers` before
 * `close_period` closes it and calls `onClose` once it does.
 */
export interface PeriodContribution {
  /** The period kind rows carry, such as `fiscal_period` or `leave_year`. */
  readonly kind: string;
  /** The calendar unit `period_for` creates a missing period of this kind in. */
  readonly cadence?: "week" | "month" | "quarter" | "year";
  /**
   * The qualified function `(tenant, starts_on date, ends_on date) returns
   * text[]` that names what keeps the range from closing, or an empty array.
   */
  readonly blockers?: string;
  /**
   * The qualified function `(tenant, starts_on date, ends_on date)` that runs
   * in the closing transaction, such as carrying balances forward. Its result
   * is ignored.
   */
  readonly onClose?: string;
}

/** Requests of one subject type the contributing block files with approvals. */
export interface ApprovalContribution {
  readonly subject: string;
  /**
   * `declared`: whoever reads the organization's requests reads these.
   * `linked`: the contributing block decides them, so only the requester and
   * eligible approvers read them, they can't be delegated, and
   * `approval_settle` closes them.
   */
  readonly access: "declared" | "linked";
  /**
   * `"block"`: only the contributing block files requests of this subject type,
   * so `request_approval` refuses them from anyone but the service role.
   */
  readonly filedBy?: "block";
  /**
   * The contributing block's default policy snapshot (JSON), used by
   * `approval_requirement` so callers can preview who must approve before
   * submitting a block-filed record.
   */
  readonly policy?: string;
  /** The approval action the block files under. Defaults to `"approve"`. */
  readonly action?: string;
  /** Statements `approval_finalize` runs once a request is approved. */
  readonly approve: (request: ApprovalRequestSql) => string;
  /** Statements `decide_approval` runs when a request is rejected. */
  readonly reject?: (request: ApprovalRequestSql) => string;
  /**
   * Statements `cancel_approval` runs when the requester or a manager cancels a
   * pending request; `approver` is the caller.
   */
  readonly cancel?: (request: ApprovalRequestSql) => string;
  /** Statements `expire_approvals` runs when a pending request expires. */
  readonly expire?: (request: ApprovalRequestSql) => string;
  /** A boolean expression: whether the request can still be decided. */
  readonly approvable?: (request: ApprovalRequestSql) => string;
  /**
   * A boolean expression: whether `approver` (the caller) decides the request
   * for a step whose approvers set `decider: true`, such as an app function the
   * block's options name.
   */
  readonly decides?: (request: ApprovalRequestSql) => string;
  /**
   * The set form of `decides`: a `uuid[]` expression of the subject ids in
   * `subjectIds` (a `uuid[]` expression) the caller decides, answering what
   * `decides` answers for each id. `approval_eligible_ids_in` asks it once for
   * every pending request of the subject type whose step sets `decider: true`,
   * instead of once per request.
   */
  readonly decidesMany?: (subjectIds: string) => string;
  /**
   * A boolean expression: whether the requester (the caller) may decide their
   * own request although the policy has no `selfApproval`, such as when nobody
   * else can. The step's approvers must still match them.
   */
  readonly selfDecides?: (request: ApprovalRequestSql) => string;
  /**
   * The set form of `selfDecides`: a `uuid[]` expression of the subject ids in
   * `subjectIds` (a `uuid[]` expression) the caller decides as their requester.
   * `approval_eligible_ids_in` asks it once for all of the caller's own pending
   * requests of the subject type instead of once per request.
   */
  readonly selfDecidesMany?: (subjectIds: string) => string;
}

/**
 * A kind of record the contributing block takes in imports (ADR 0141).
 * \`import_upsert_batch\` calls \`write\` for each item of \`entity\` whose
 * content is new or changed, and maps the key to the subjects it returns.
 */
export interface ImportTargetContribution {
  /** The entity name callers pass to \`import_upsert_batch\`, such as \`party\`. */
  readonly entity: string;
  /** Entities that must finish before this one. A cycle fails at render. */
  readonly dependsOn?: readonly string[];
  /** The subject type of the primary row the write creates. */
  readonly subjectType: string;
  /**
   * The table the subject's rows live in, or the tables when a row is in one of
   * several, for a subject type that is no record type. The key is `id` unless
   * a record type on the table says otherwise. `options.revert` can undo a
   * subject with a table only.
   */
  readonly table?: string | readonly string[];
  /**
   * The qualified function `(run uuid, item jsonb, subject_id text) returns
   * jsonb\`. \`item\` is \`{ key, scope, data, refs, tenant }\`; \`subject_id\`
   * is the primary subject of an earlier import, or \`null\` for an insert. It
   * writes one row (or several) and returns \`{ subjectId, role?, subjectType?,
   * updatedAt? }\` for each subject it touched, as an array or a single object;
   * \`role\` defaults to \`primary\`. It raises with a hint to report the item
   * as an error and leave the run going.
   */
  readonly write: string;
  /**
   * The qualified function \`(run uuid, items jsonb) returns jsonb\` that
   * writes the items of one batch that need a write in one set-based statement.
   * \`items\` is an array of what \`write\` receives as \`item\`, plus
   * \`subjectId\` (\`null\` for an insert); it returns an array with one answer
   * per item, in order: what \`write\` returns, or \`{ "error": { code, message
   * } }\` for an item it refused and did not write. When it raises, each item
   * runs through \`write\` on its own, so one bad row costs only its own
   * error.
   */
  readonly batch?: string;
  /**
   * The qualified function \`(subject_id text) returns timestamptz\` that reads
   * the row's last change. Without it a changed hash always overwrites. With
   * it, a row changed after the last import is \`conflicted\` and left alone.
   */
  readonly updatedAt?: string;
  /** `(subject_id text) returns text` over the columns the importer writes. */
  readonly ownedHash?: string;
  /**
   * `(tenant, item jsonb) returns text`. The subject to adopt when no import
   * record exists.
   */
  readonly naturalKey?: string;
  /**
   * Ref field to the entity it points at, resolved in one query before the
   * write.
   */
  readonly refs?: Readonly<Record<string, string>>;
  /**
   * When true, this target replaces a block contribution of the same entity
   * instead of being refused as a duplicate.
   */
  readonly replaces?: boolean;
  /**
   * `(run uuid, item jsonb, subject_id text) returns jsonb`, merged into the
   * item before `write`.
   */
  readonly before?: string;
  /**
   * `(run uuid, result jsonb, subject_id text) returns jsonb`, replacing the
   * `write` result.
   */
  readonly after?: string;
}

/** A bulk action the contributing block runs on one row. */
export interface BulkActionContribution {
  /** The action name callers pass, such as `tags.set`. */
  readonly name: string;
  /**
   * PL/pgSQL statements for one row, reading `bulk_row.tenant`,
   * `bulk_row.subject_type`, `bulk_row.subject_id` and `bulk_row.args`.
   */
  readonly run: string;
  /** Variables the statements declare, such as `v_tag uuid;`. */
  readonly declare?: string;
}

/**
 * A number sequence the contributing block draws from, for when the app doesn't
 * configure `blocks.numbering.options.entities.<entity>` itself.
 */
export interface NumberingContribution {
  /** The entity name, after the instance's entity names. */
  readonly entity: string;
  /** The default entry: `{ period, format }` and the other entity keys. */
  readonly entry: Readonly<Record<string, unknown>>;
}

/** A record table of the contributing block with fields that run on option sets. */
export interface OptionSetContribution {
  /** The subject type, after the instance's entity names. */
  readonly type: string;
  /** The qualified table its records live in. */
  readonly table: string;
  /** Its tenant column, unquoted, as the block names it. */
  readonly tenant: string;
  /** One binding per field; an app's own `on` entry is merged over each. */
  readonly fields: Readonly<Record<string, Readonly<Record<string, unknown>>>>;
}

/** A record table of the contributing block that runs on pipelines. */
export interface PipelineContribution {
  /** The subject type, after the instance's entity names. */
  readonly type: string;
  /** The qualified table its records live in. */
  readonly table: string;
  /** Its tenant column, unquoted, as the block names it. */
  readonly tenant: string;
  /** The binding; an app's own `on` entry is merged over it. */
  readonly entry: Readonly<Record<string, unknown>>;
}

/**
 * A kind of link the contributing block needs, for when the app doesn't
 * configure `blocks.relations.options.kinds.<kind>` itself. Name subject types
 * in `types` after the instance's entity names.
 */
export interface RelationContribution extends RelationKindOptions {
  readonly kind: string;
  /**
   * A boolean expression over the link's `data` (a jsonb expression) that every
   * link of this kind must pass, or `link` raises `RELATION_DATA_INVALID`. An
   * app kind of the same name drops it.
   */
  readonly data?: (data: string) => string;
}

/** SQL expressions for the subject a new share link names. */
export interface ShareLinkSubjectSql {
  readonly id: string;
  readonly tenant: string;
  /** The link's role, `view` when the caller names none. */
  readonly role: string;
}

/** A subject type the contributing block owns and share links can name. */
export interface ShareLinkContribution {
  readonly subject: string;
  /**
   * A boolean expression: the subject exists in the tenant, and the caller may
   * share it.
   */
  readonly exists: (subject: ShareLinkSubjectSql) => string;
  /** Statements share-links adds for this subject type, such as wrappers. */
  readonly sql?: string;
  /**
   * Statements for the block's data file: rows a schema diff doesn't carry,
   * such as links copied from the tables a block replaced.
   */
  readonly data?: string;
  /**
   * One live link per record and creator: a new link revokes the creator's
   * earlier ones, such as a feed whose old address should stop working.
   */
  readonly single?: boolean;
  /**
   * The roles a link to this subject type may carry. `create_share_link`
   * refuses any other with `SHARE_LINK_ROLE_INVALID`. Default: `["view"]`.
   */
  readonly roles?: readonly string[];
}

/**
 * A status machine on a table of the contributing block, for when the app
 * doesn't configure `blocks.state-machine.options.machines.<name>` itself. The
 * table must render before the state-machine block.
 */
export interface StateMachineContribution {
  /** The machine name: the subject type its approvals and history use. */
  readonly name: string;
  /** The machine entry: `table`, `column`, `transitions` and the other keys. */
  readonly entry: Readonly<Record<string, unknown>>;
  /**
   * The status may stay null: an insert keeps it null, and a null status may
   * only move to `initial`. For tables where only some rows run the machine.
   */
  readonly optional?: boolean;
  /**
   * The block guards and records the column itself (`BlockMachine`), so the
   * `state-machine` block only reads its history.
   */
  readonly declared?: true;
  /**
   * The block's functions record the event of a declared machine, with fields
   * of their own, instead of its trigger.
   */
  readonly inFunctions?: true;
  /** The name of each move, by `from>to`, for the event's `transition`. */
  readonly moves?: Readonly<Record<string, string>>;
}

/** One section `record_summary` counts. */
export interface SummarySection {
  readonly name: string;
  /** The `from` clause; rows are aliased `x`. */
  readonly from: string;
  readonly subjectType: string;
  readonly subjectId: string;
  /** The row's time, for the unread check. */
  readonly latest: string;
  /** Extra conditions a counted row meets, such as not being deleted. */
  readonly live?: string;
  /**
   * When the caller last read the section, as a SQL expression; the `seen_at`
   * argument is the fallback.
   */
  readonly readAt?: string;
}

/**
 * A template type the contributing block owns. `storage: "rows"` keeps the
 * content as rows of `table` whose template column points at `templates`. ADR 0244.
 */
export interface TemplateContribution {
  readonly type: string;
  readonly storage: "body" | "rows";
  readonly subject?: string;
  /** Qualified `clone(source uuid, overrides jsonb) returns jsonb`. */
  readonly clone?: string;
  /** Qualified table of the root row, for `rows`. */
  readonly table?: string;
  /** The template column of `table`, unquoted. */
  readonly templateColumn?: string;
  /** The id column of `table`. Defaults to `id`. */
  readonly idColumn?: string;
  /**
   * The tenant column of `table` (and of its children), which an unpack sets to
   * the fork's tenant. Defaults to the templates table's tenant column name.
   */
  readonly tenantColumn?: string;
  /** `schema.table` of a 1:1 extension keyed by `template_id`. */
  readonly extension?: string;
  /**
   * Render restrictive policies on `table`: a template row also needs
   * `templates.read` to be read and `templates.manage` to be written. For an
   * app table in `options.types`; a block that contributes a type renders its
   * own.
   */
  readonly policies?: boolean;
  /** JSON Schema for `templates.settings` of this type. */
  readonly settings?: Readonly<Record<string, unknown>>;
  readonly rules?: TemplateRules;
  /** Child tables a pack copies, each referencing the root by `parent`. */
  readonly children?: readonly TemplateChildTable[];
}

/** A child table packed and unpacked with a rows template. */
export interface TemplateChildTable {
  readonly table: string;
  /**
   * The column that references the root row. Left out, the one foreign key the
   * schema files declare from the child to the root table names it.
   */
  readonly parent?: string;
}

/** Dates and `{{variables}}` applied when a template becomes a live record. */
export interface TemplateRules {
  readonly dates?: readonly {
    readonly column: string;
    /** `"now"`, or the name of another column on the new row. */
    readonly from: string;
    readonly days: string;
  }[];
  /** Text columns whose `{{name}}` placeholders `overrides.variables` fills. */
  readonly variables?: readonly string[];
}

/** What the contributing block adds to the subject functions. */
export interface SubjectContribution {
  /** A section `record_summary` counts. */
  readonly summary?: SummarySection;
  /**
   * A `my_work` branch selecting `kind, subject_type, subject_id, ref, title,
   * at`; `my_work.tenant` filters by organization and `v_me` is the caller.
   */
  readonly work?: string;
  /** Statements the subjects block adds ahead of `my_work`. */
  readonly sql?: string;
}

/**
 * `contributions`, after checking that no two share a `key`: two instances of
 * one block that both contribute to the same generic block would.
 */
export function uniqueContributions<T>(
  generic: string,
  contributions: readonly T[],
  key: (contribution: T) => string | undefined,
): readonly T[] {
  const seen = new Set<string>();

  for (const contribution of contributions) {
    const name = key(contribution);

    if (name === undefined) {
      continue;
    }

    if (seen.has(name)) {
      throw new TypeError(
        `Two blocks contribute "${name}" to ${generic}. Point one instance's \`uses\` at another ${generic} instance.`,
      );
    }

    seen.add(name);
  }

  return contributions;
}

/**
 * A subject id as uuid, or null when it isn't one, so a hook's cast never
 * raises on a request filed with another kind of id.
 */
export const subjectUuid = (subjectId: string): string =>
  `(case when ${subjectId} ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then ${subjectId}::uuid end)`;

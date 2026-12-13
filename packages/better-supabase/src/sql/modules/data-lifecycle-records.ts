import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { SERVICE_CALLER, fail, lockTable } from "../shared.ts";
import { registeredSubjects } from "../subject-registry.ts";
import {
  ANONYMIZE_IDENT,
  anonymizeValueSql,
} from "./data-lifecycle-anonymize.ts";
import { optIn } from "./hiring-adoption.ts";

/**
 * The evidence table: one row per record a retention rule anonymized or
 * deleted.
 */
export const RECORD_RETENTION_TABLES: Readonly<
  Record<string, BlockSqlTableSpec>
> = {
  retentionLog: {
    name: "retention_log",
    columns: {
      id: "id",
      tenant: "tenant_id",
      kind: "kind",
      subjectType: "subject_type",
      subjectId: "subject_id",
      action: "action",
      referenceAt: "reference_at",
      keep: "keep",
      details: "details",
      appliedAt: "applied_at",
    },
    lifecycle: { tenant: "tenant", export: false },
    app: {},
  },
};

export const RECORD_RETENTION_CONTRACT: readonly BlockSqlContractFunction[] = [
  { name: "apply_record_retention", args: ["integer"], returns: "jsonb" },
];

const KIND = /^[a-z][a-z0-9_]{0,62}$/;

/** One `options.recordRetention` rule, resolved against the record type. */
interface RecordRule {
  readonly type: string;
  readonly kind: string;
  /** The interval text a tenant without a policy falls back to. */
  readonly keep: string | undefined;
  readonly action: "anonymize" | "delete";
  readonly table: string;
  readonly id: string;
  readonly tenant: string;
  /** The reference date as an expression on the record row `r`. */
  readonly from: string;
  /** The record type's legal hold end column, quoted. */
  readonly held: string | undefined;
  readonly unless: string | undefined;
  readonly set: readonly (readonly [column: string, value: string])[];
  /** PL/pgSQL that clears or removes the rows other blocks keep about it. */
  readonly attached: readonly AttachedStep[];
}

/** A table of another block that holds personal data about the record. */
interface AttachedStep {
  /** `schema.table`, unquoted, for the evidence. */
  readonly name: string;
  readonly mode: "blanked" | "removed";
  /** A statement that ends `returning 1`, over the record in `v_rec`. */
  readonly sql: string;
}

/** The record's tenant and id expressions. */
interface RowRef {
  readonly tenant: string;
  readonly id: string;
}

/** The record the loop of `apply_record_retention` is at. */
const LOOP_RECORD: RowRef = { tenant: "v_rec.tenant", id: "v_rec.id" };

/** Whether the record type is hiring's candidate type on a managed hiring. */
function hiringCandidateOf(ctx: BlockSqlContext, type: string): boolean {
  if (!ctx.installed("hiring")) {
    return false;
  }

  const hiring = ctx.of("hiring");

  return (
    hiring.manages &&
    hiring.hasTable("applications") &&
    hiring.text("candidate", "person") === type
  );
}

/** Whether the record type is the contacts block's person on its own table. */
function contactsPersonOf(ctx: BlockSqlContext, type: string): boolean {
  if (!ctx.installed("contacts")) {
    return false;
  }

  const contacts = ctx.of("contacts");

  return (
    contacts.manages &&
    contacts.owns("people") &&
    contacts.naming.rename("person") === type
  );
}

/** The candidate's applications: tenant, type and id of the record in `v_rec`. */
function applicationMatch(
  ctx: BlockSqlContext,
  type: string,
  row: string,
  record: RowRef = LOOP_RECORD,
): string {
  const hiring = ctx.of("hiring");
  const a = (column: string): string => hiring.col("applications", column);

  const typed = hiring.has("applications", "candidateType")
    ? ` and ${row}.${a("candidateType")} = ${sqlString(type)}`
    : "";

  return `${row}.${a("tenant")}::text = ${record.tenant}::text${typed} and ${row}.${a("candidateId")}::text = ${record.id}::text`;
}

/**
 * The candidate's reference date: the last change of its latest application,
 * and none while an application is active or hired, so the candidate is never
 * due during a process or after it led to a hire.
 */
function applicationsFrom(
  ctx: BlockSqlContext,
  type: string,
  record: RowRef,
): string {
  const hiring = ctx.of("hiring");
  const t = hiring.table("applications");
  const a = (column: string): string => hiring.col("applications", column);

  const at = hiring.has("applications", "updatedAt")
    ? `x.${a("updatedAt")}`
    : `x.${a("createdAt")}`;

  return `(select case when bool_or(${hiring.is("applications", "state", `x.${a("state")}`, ["active", "hired"])}) then null else max(${at}) end
      from ${t} x where ${applicationMatch(ctx, type, "x", record)})`;
}

/**
 * The latest activity linked to the record, and the record's own last change
 * when it is a contacts person: the time a contact was last in touch.
 */
function activityFrom(
  ctx: BlockSqlContext,
  type: string,
  record: RowRef,
  where: string,
): string {
  const parts: string[] = [];

  if (contactsPersonOf(ctx, type)) {
    parts.push(`r.${ctx.of("contacts").col("people", "updatedAt")}`);
  }

  if (ctx.installed("activities")) {
    const activities = ctx.of("activities");

    if (activities.hasTable("activities") && activities.hasTable("links")) {
      const v = (column: string): string =>
        activities.col("activities", column);

      const l = (column: string): string => activities.col("links", column);

      parts.push(`(select max(coalesce(a.${v("doneAt")}, a.${v("createdAt")}))
      from ${activities.table("links")} s
      join ${activities.table("activities")} a on a.${v("id")} = s.${l("activity")}
      where s.${l("tenant")}::text = ${record.tenant}::text and s.${l("subjectType")} = ${sqlString(type)} and s.${l("subjectId")}::text = ${record.id}::text)`);
    }
  }

  if (parts.length === 0) {
    throw new TypeError(
      `${where}.from "activity" needs the activities block or a contacts person record type`,
    );
  }

  return parts.length === 1 ? parts[0]! : `greatest(${parts.join(", ")})`;
}

/** The contacts person's columns an anonymization sets by default. */
function contactsPersonSet(
  ctx: BlockSqlContext,
): readonly (readonly [string, string])[] {
  const contacts = ctx.of("contacts");
  const has = (logical: string): boolean => contacts.has("people", logical);
  const col = (logical: string): string => contacts.col("people", logical);

  const nulls = [
    "givenName",
    "lastName",
    "initials",
    "infix",
    "email",
    "phone",
    "title",
    "avatarUrl",
  ].filter(has);

  return [
    [col("name"), sqlString("Anonymized")],
    ...nulls.map((logical) => [col(logical), "null"] as const),
    ...(has("metadata") ? [[col("metadata"), "'{}'::jsonb"] as const] : []),
  ];
}

/**
 * The contacts tables that hold a person's addresses and identifiers: their
 * rows go with the person's name, whichever the action.
 */
function contactsPersonAttached(ctx: BlockSqlContext): AttachedStep[] {
  const contacts = ctx.of("contacts");
  const steps: AttachedStep[] = [];

  const add = (
    logical: string,
    match: (c: (column: string) => string) => string,
  ): void => {
    if (!contacts.hasTable(logical)) {
      return;
    }

    const { schema, name } = contacts.tableName(logical);
    const c = (column: string): string => contacts.col(logical, column);

    steps.push({
      name: `${schema}.${name}`,
      mode: "removed",
      sql: `delete from ${contacts.table(logical)} x where x.${c("tenant")}::text = v_rec.tenant::text and ${match(c)} returning 1`,
    });
  };

  add("identities", (c) => `x.${c("person")} = v_rec.id`);
  add(
    "channels",
    (c) => `x.${c("party")} = v_rec.id and x.${c("partyKind")} = 'person'`,
  );
  add("locations", (c) => `x.${c("party")} = v_rec.id`);
  add("bankAccounts", (c) => `x.${c("party")} = v_rec.id`);

  return steps;
}

/**
 * The hiring rows about a candidate: an anonymization clears the rejection
 * reasons and the reviewers' notes, a deletion removes the applications with
 * their scorecards and interviews.
 */
function hiringAttached(
  ctx: BlockSqlContext,
  type: string,
  action: "anonymize" | "delete",
): AttachedStep[] {
  const hiring = ctx.of("hiring");
  const a = (column: string): string => hiring.col("applications", column);
  const applications = hiring.tableName("applications");
  const match = applicationMatch(ctx, type, "x");

  if (action === "delete") {
    return [
      {
        name: `${applications.schema}.${applications.name}`,
        mode: "removed",
        sql: `delete from ${hiring.table("applications")} x where ${match} returning 1`,
      },
    ];
  }

  const steps: AttachedStep[] = [];

  if (hiring.has("applications", "rejectionReason")) {
    steps.push({
      name: `${applications.schema}.${applications.name}`,
      mode: "blanked",
      sql: `update ${hiring.table("applications")} x set ${a("rejectionReason")} = null where ${match} and x.${a("rejectionReason")} is not null returning 1`,
    });
  }

  if (hiring.hasTable("scorecards") && hiring.has("scorecards", "notes")) {
    const s = (column: string): string => hiring.col("scorecards", column);
    const { schema, name } = hiring.tableName("scorecards");

    steps.push({
      name: `${schema}.${name}`,
      mode: "blanked",
      sql: `update ${hiring.table("scorecards")} y set ${s("notes")} = null
        from ${hiring.table("applications")} x
        where y.${s("application")} = x.${a("id")} and ${match} and y.${s("notes")} is not null returning 1`,
    });
  }

  if (
    optIn(hiring, "scorecardScores") &&
    hiring.has("scorecardScores", "notes")
  ) {
    const s = (column: string): string => hiring.col("scorecards", column);
    const p = (column: string): string => hiring.col("scorecardScores", column);
    const { schema, name } = hiring.tableName("scorecardScores");

    steps.push({
      name: `${schema}.${name}`,
      mode: "blanked",
      sql: `update ${hiring.table("scorecardScores")} z set ${p("notes")} = null
        from ${hiring.table("scorecards")} y, ${hiring.table("applications")} x
        where z.${p("scorecard")} = y.${s("id")} and y.${s("application")} = x.${a("id")} and ${match} and z.${p("notes")} is not null returning 1`,
    });
  }

  return steps;
}

function rulesOf(ctx: BlockSqlContext): readonly RecordRule[] {
  const where = "blocks.data-lifecycle.options.recordRetention";
  const value = ctx.option("recordRetention");

  if (value === undefined) {
    return [];
  }

  if (!Array.isArray(value)) {
    throw new TypeError(
      `${where} must be a list of { recordType, action, from?, keep?, kind?, set?, unless? }`,
    );
  }

  const registered = registeredSubjects(ctx.subjects, ctx.naming);
  const kinds = new Set<string>();

  return value.map((rule: unknown, index): RecordRule => {
    const at = `${where}[${String(index)}]`;

    if (!isRecord(rule) || typeof rule["recordType"] !== "string") {
      throw new TypeError(
        `${at} must be { recordType: "<config.recordTypes key>", action: "anonymize" | "delete", from?, keep?, kind?, set?, unless? }`,
      );
    }

    const type = rule["recordType"];
    const subject = registered.find((item) => item.type === type);

    if (subject === undefined) {
      throw new TypeError(
        `${at}.recordType "${type}" is not a record type in config.recordTypes`,
      );
    }

    if (subject.tenant === undefined) {
      throw new TypeError(
        `${at}.recordType "${type}" has no tenant column; retention policies and holds are per tenant`,
      );
    }

    const action = rule["action"];

    if (action !== "anonymize" && action !== "delete") {
      throw new TypeError(`${at}.action must be "anonymize" or "delete"`);
    }

    const kind = rule["kind"] ?? type.replaceAll("-", "_");

    if (typeof kind !== "string" || !KIND.test(kind)) {
      throw new TypeError(
        `${at}.kind must be lowercase letters, digits and underscores, starting with a letter`,
      );
    }

    if (kinds.has(kind)) {
      throw new TypeError(`${at}.kind "${kind}" is used by an earlier rule`);
    }

    kinds.add(kind);

    const keep = rule["keep"];

    if (keep !== undefined && (typeof keep !== "string" || keep === "")) {
      throw new TypeError(`${at}.keep must be an interval such as "6 months"`);
    }

    const unless = rule["unless"];

    if (
      unless !== undefined &&
      (typeof unless !== "string" || !unless.includes("{row}"))
    ) {
      throw new TypeError(`${at}.unless must be a condition on {row}`);
    }

    const hiring = hiringCandidateOf(ctx, type);
    const person = contactsPersonOf(ctx, type);
    const record = { tenant: `r.${subject.tenant}`, id: `r.${subject.id}` };

    const from = fromOf(
      ctx,
      at,
      { type, record, hiring, person },
      rule["from"],
    );

    const set =
      action === "anonymize" ? setOf(ctx, at, rule["set"], person) : [];

    if (action === "delete" && rule["set"] !== undefined) {
      throw new TypeError(`${at}.set only applies to action "anonymize"`);
    }

    return {
      type,
      kind,
      keep,
      action,
      table: subject.qualified,
      id: subject.id,
      tenant: subject.tenant,
      from,
      held:
        subject.config.held === undefined
          ? undefined
          : sqlIdent(subject.config.held),
      unless: unless?.replaceAll("{row}", "r"),
      set,
      attached: [
        ...(hiring ? hiringAttached(ctx, type, action) : []),
        ...(person ? contactsPersonAttached(ctx) : []),
      ],
    };
  });
}

function fromOf(
  ctx: BlockSqlContext,
  at: string,
  of: {
    readonly type: string;
    readonly record: RowRef;
    readonly hiring: boolean;
    readonly person: boolean;
  },
  value: unknown,
): string {
  const { type, record, hiring, person } = of;

  const from =
    value ?? (hiring ? "applications" : person ? "activity" : undefined);

  if (from === "applications") {
    if (!hiring) {
      throw new TypeError(
        `${at}.from "applications" needs a managed hiring block whose options.candidate is "${type}"`,
      );
    }

    return applicationsFrom(ctx, type, record);
  }

  if (from === "activity") {
    return activityFrom(ctx, type, record, at);
  }

  if (typeof from === "string" && ANONYMIZE_IDENT.test(from)) {
    return `r.${sqlIdent(from)}`;
  }

  if (isRecord(from) && typeof from["sql"] === "string") {
    return `(${from["sql"].replaceAll("{row}", "r")})`;
  }

  throw new TypeError(
    `${at}.from must be a timestamp column, { sql: "<expression on {row}>" }, "applications" or "activity"`,
  );
}

function setOf(
  ctx: BlockSqlContext,
  at: string,
  value: unknown,
  person: boolean,
): readonly (readonly [string, string])[] {
  if (value === undefined) {
    if (person) {
      return contactsPersonSet(ctx);
    }

    throw new TypeError(
      `${at}.set must name the columns an anonymization sets: { column: value }`,
    );
  }

  if (!isRecord(value)) {
    throw new TypeError(`${at}.set must be { column: value }`);
  }

  const set = Object.entries(value).map(([column, item]) => {
    if (!ANONYMIZE_IDENT.test(column)) {
      throw new TypeError(
        `${at}.set.${column} must be a lowercase column name`,
      );
    }

    return [
      sqlIdent(column),
      anonymizeValueSql(`${at}.set.${column}`, item),
    ] as const;
  });

  if (set.length === 0) {
    throw new TypeError(`${at}.set must name at least one column`);
  }

  return set;
}

/**
 * The loop over one rule's due records. A record that fails is counted as
 * skipped and tried again next run, and the loop goes on past it until the
 * batch is applied, so failing records never hold back the ones behind them.
 */
function ruleSql(ctx: BlockSqlContext, rule: RecordRule): string {
  const fn = (name: string): string => ctx.fn(name);
  const log = ctx.table("retentionLog");
  const cl = (logical: string): string => ctx.col("retentionLog", logical);
  const kind = sqlString(rule.kind);
  const type = sqlString(rule.type);

  const keep =
    rule.keep === undefined
      ? `${fn("retention_for_memo")}(${kind}, r.${rule.tenant}::text)`
      : `coalesce(${fn("retention_for_memo")}(${kind}, r.${rule.tenant}::text), ${sqlString(rule.keep)}::interval)`;

  const held =
    rule.held === undefined
      ? ""
      : `\n        and not coalesce(r.${rule.held} > now(), false)`;

  const unless =
    rule.unless === undefined
      ? ""
      : `\n        and not coalesce((${rule.unless}), false)`;

  const columns =
    rule.action === "anonymize"
      ? `array[${rule.set.map(([column]) => sqlString(column.replaceAll('"', ""))).join(", ")}]::text[]`
      : "'{}'::text[]";

  const act =
    rule.action === "anonymize"
      ? `update ${rule.table} r set ${rule.set.map(([column, value]) => `${column} = ${value}`).join(", ")} where r.${rule.id} = v_rec.id;`
      : `delete from ${rule.table} r where r.${rule.id} = v_rec.id;`;

  const attached = rule.attached.map(
    (
      step,
    ) => `with done as (${step.sql}) select count(*) into v_count from done;
        if v_count > 0 then
          v_${step.mode} := v_${step.mode} || jsonb_build_object(${sqlString(step.name)}, coalesce((v_${step.mode} ->> ${sqlString(step.name)})::bigint, 0) + v_count);
        end if;`,
  );

  // A deletion removes the rows other blocks keep before the record, so a
  // foreign key to it doesn't stop it.
  const steps =
    rule.action === "delete" ? [...attached, act] : [act, ...attached];

  return `
  v_applied := 0;
  v_failed := 0;
  if ${rule.keep === undefined ? `${fn("retention_floor")}(${kind}) is not null` : "true"} then
    for v_rec in
      select r.${rule.id} as id, r.${rule.tenant} as tenant, f.at, f.keep
      from ${rule.table} r
      cross join lateral (select ${rule.from} as at, ${keep} as keep) f
      where r.${rule.tenant} is not null
        and f.keep is not null
        and f.at is not null
        and f.at <= now() - f.keep
        and not ${fn("is_held_memo")}(${kind}, r.${rule.tenant}::text)${held}
        and not ${fn("is_subject_restricted")}(r.${rule.tenant}::text, ${type}, r.${rule.id}::text)${unless}
        and not exists (
          select 1 from ${log} l
          where l.${cl("tenant")}::text = r.${rule.tenant}::text and l.${cl("kind")} = ${kind}
            and l.${cl("subjectType")} = ${type} and l.${cl("subjectId")} = r.${rule.id}::text
        )
      order by f.at, r.${rule.id}
    loop
      exit when v_applied >= v_batch;
      v_blanked := '{}'::jsonb;
      v_removed := '{}'::jsonb;
      begin
        ${steps.join("\n        ")}
        insert into ${log} (${cl("tenant")}, ${cl("kind")}, ${cl("subjectType")}, ${cl("subjectId")}, ${cl("action")}, ${cl("referenceAt")}, ${cl("keep")}, ${cl("details")})
        values (v_rec.tenant, ${kind}, ${type}, v_rec.id::text, ${sqlString(rule.action === "anonymize" ? "anonymized" : "deleted")}, v_rec.at, v_rec.keep,
          jsonb_build_object('columns', to_jsonb(${columns}), 'blanked', v_blanked, 'removed', v_removed));
        v_applied := v_applied + 1;
      exception when integrity_constraint_violation then
        v_failed := v_failed + 1;
      end;
    end loop;
  end if;
  v_done := v_done || jsonb_build_object(${type}, v_applied);
  if v_failed > 0 then
    v_skipped := v_skipped || jsonb_build_object(${type}, v_failed);
  end if;`;
}

/**
 * `retention_log` and `apply_record_retention(batch)`: retention bound to a
 * record type of `config.recordTypes` (`options.recordRetention`). Each rule
 * anonymizes or deletes the tenant's records whose reference date is older than
 * the tenant's retention policy for the rule's kind, skips the records a legal
 * hold, the record type's `held` column or a restriction of processing keeps,
 * and writes one evidence row per record it changed.
 */
export function recordRetentionSql(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const log = ctx.table("retentionLog");
  const cl = (logical: string): string => ctx.col("retentionLog", logical);
  const fn = ctx.fn("apply_record_retention");
  const rules = rulesOf(ctx);

  const declares =
    rules.length === 0
      ? ""
      : `
  v_batch integer := greatest(1, least(coalesce(apply_record_retention.batch, 1000), 10000));
  v_rec record;
  v_count bigint;
  v_applied bigint;
  v_failed bigint;
  v_blanked jsonb;
  v_removed jsonb;`;

  return `
-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table if not exists ${log} (
  ${cl("id")} uuid primary key default gen_random_uuid(),
  ${cl("tenant")} ${id} not null,
  ${cl("kind")} text not null check (${cl("kind")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${cl("subjectType")} text not null,
  ${cl("subjectId")} text not null,
  ${cl("action")} text not null check (${cl("action")} in ('anonymized', 'deleted')),
  ${cl("referenceAt")} timestamptz not null,
  ${cl("keep")} interval not null,
  ${cl("details")} jsonb not null default '{}'::jsonb,
  ${cl("appliedAt")} timestamptz not null default now()
);
create unique index if not exists ${ctx.naming.rename("retention_log_subject_idx")} on ${log} (${cl("tenant")}, ${cl("subjectType")}, ${cl("subjectId")}, ${cl("kind")});
${lockTable(log)}

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function ${fn}(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare${declares}
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_RETENTION_FORBIDDEN", "Only the service role applies record retention")}
  end if;${rules.map((rule) => ruleSql(ctx, rule)).join("")}
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function ${fn}(integer) from public, anon, authenticated;
grant execute on function ${fn}(integer) to service_role;
`;
}

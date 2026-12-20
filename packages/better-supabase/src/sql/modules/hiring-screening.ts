import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlNames,
} from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { sessionLiveCheck } from "./hiring-adoption.ts";
import { asText, lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The hiring tables screening and retention add. */
export const SCREENING_TABLES: BlockSqlNames["tables"] = {
  knockoutQuestions: {
    name: "job_knockout_questions",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      id: "id",
      tenant: "tenant_id",
      job: "job_id",
      position: "position",
      question: "question",
      accepted: "accepted",
      createdAt: "created_at",
    },
  },
  knockoutAnswers: {
    name: "application_knockout_answers",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      tenant: "tenant_id",
      application: "application_id",
      question: "question_id",
      answer: "answer",
      passed: "passed",
      answeredAt: "recorded_at",
    },
  },
  retention: {
    name: "application_retention",
    app: {},
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      application: "application_id",
      tenant: "tenant_id",
      retainUntil: "retain_until",
      consentAt: "consent_at",
      askedAt: "asked_at",
      createdAt: "created_at",
    },
  },
};

/** The functions screening and retention add to the hiring contract. */
export const SCREENING_CONTRACT: readonly BlockSqlContractFunction[] = [
  {
    name: "save_knockout_questions",
    args: ["uuid", "jsonb"],
    returns: "jsonb",
  },
  { name: "knockout_questions", args: ["uuid"], returns: "jsonb" },
  {
    name: "answer_knockout_questions",
    args: ["uuid", "jsonb"],
    returns: "jsonb",
  },
  {
    name: "applications_due_for_retention",
    args: ["{id}", "integer", "integer"],
    returns: "jsonb",
  },
  {
    name: "set_application_retention",
    args: ["uuid", "timestamptz", "boolean"],
    returns: "jsonb",
  },
  { name: "erase_expired_applications", args: ["{id}"], returns: "integer" },
];

/**
 * Screening and retention for hiring: the applications past their stage's time
 * limit (the pipeline stage's rottingAfterDays), knockout questions per job
 * that reject on a wrong answer, and how long a closed application is kept,
 * with the consent that extends it.
 */
export function screeningSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const t = (table: string): string => ctx.table(table);
  const a = (column: string): string => ctx.col("applications", column);
  const j = (column: string): string => ctx.col("jobs", column);
  const q = (column: string): string => ctx.col("knockoutQuestions", column);
  const w = (column: string): string => ctx.col("knockoutAnswers", column);
  const r = (column: string): string => ctx.col("retention", column);
  const idType = ctx.idType;
  const keys = moduleOperations("hiring");
  const read = ctx.permission("read", keys.read);
  const write = ctx.permission("write", keys.write);
  const manage = ctx.permission("manage", keys.manage);
  const entered = ctx.has("applications", "stageEnteredAt");
  const sessionLive = sessionLiveCheck(ctx);

  const state = (row: string): string =>
    asText(ctx, "applications", `${row}.${a("state")}`);

  const allowed = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const index = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const readPolicy = (table: string, tenant: string): string => `
drop policy if exists ${index(table, "read")} on ${t(table)};
${renderPolicy(makePolicy({ table: t(table), name: index(table, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: t(table) })}`;

  const forbidden = fail(
    "HIRING_FORBIDDEN",
    "not allowed to do this with hiring",
  );

  const invalid = (message: string): string =>
    fail("HIRING_SCREENING_INVALID", message, "22023");

  const missing = fail(
    "HIRING_APPLICATION_NOT_FOUND",
    "no such application you can change",
    "P0002",
  );

  const pipelines = ctx.installed("pipelines")
    ? ctx.of("pipelines")
    : undefined;

  const rotting =
    entered &&
    pipelines !== undefined &&
    ctx.has("applications", "pipeline") &&
    pipelines.has("stages", "rottingAfterDays");

  const st = (column: string): string =>
    pipelines === undefined ? column : pipelines.col("stages", column);

  // The application key follows the application entity's name.
  const applicationKey = ctx.naming.rename("applicationId");

  const overdue = rotting
    ? `coalesce((
    select jsonb_agg(jsonb_build_object('${applicationKey}', x.${a("id")}, 'jobId', x.${a("job")}, 'stageId', x.${a("stage")},
        'stageName', s.${st("name")}, 'ownerId', ${ctx.has("applications", "owner") ? `x.${a("owner")}` : "null::uuid"},
        'enteredAt', x.${a("stageEnteredAt")}, 'maxDays', s.${st("rottingAfterDays")},
        'overdueDays', floor(extract(epoch from now() - x.${a("stageEnteredAt")}) / 86400)::integer - s.${st("rottingAfterDays")})
      order by x.${a("stageEnteredAt")}, x.${a("id")})
    from ${t("applications")} x
    join ${pipelines.table("stages")} s on s.${st("id")} = x.${a("stage")}
    where x.${a("tenant")} = overdue_applications.tenant and ${state("x")} = 'active'
      and s.${st("rottingAfterDays")} is not null
      and x.${a("stageEnteredAt")} < now() - make_interval(days => s.${st("rottingAfterDays")})
  ), '[]'::jsonb)`
    : "'[]'::jsonb";

  const questionJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${q("id")}, 'jobId', ${row}.${q("job")}, 'position', ${row}.${q("position")}, 'question', ${row}.${q("question")}, 'accepted', ${row}.${q("accepted")})`;

  return `
-- Knockout questions of a job: an answer outside accepted rejects the
-- application.
create table if not exists ${t("knockoutQuestions")} (
  ${q("id")} uuid primary key default gen_random_uuid(),
  ${q("tenant")} ${idType} not null,
  ${q("job")} uuid not null,
  ${q("position")} integer not null check (${q("position")} between 0 and 50),
  ${q("question")} text not null check (char_length(${q("question")}) between 1 and 500),
  ${q("accepted")} jsonb not null check (jsonb_typeof(${q("accepted")}) = 'array' and jsonb_array_length(${q("accepted")}) between 1 and 20),
  ${q("createdAt")} timestamptz not null default now(),
  foreign key (${q("job")}) references ${t("jobs")} (${j("id")}) on delete cascade
);
create index if not exists ${index("knockoutQuestions", "job_idx")} on ${t("knockoutQuestions")} (${q("job")}, ${q("position")});
${lockModuleTable(ctx, "knockoutQuestions", { read: true })}${readPolicy("knockoutQuestions", q("tenant"))}

-- A candidate's answer to one knockout question, and whether it passed.
create table if not exists ${t("knockoutAnswers")} (
  ${w("tenant")} ${idType} not null,
  ${w("application")} uuid not null,
  ${w("question")} uuid not null,
  ${w("answer")} jsonb not null,
  ${w("passed")} boolean not null,
  ${w("answeredAt")} timestamptz not null default now(),
  primary key (${w("application")}, ${w("question")}),
  foreign key (${w("application")}) references ${t("applications")} (${a("id")}) on delete cascade,
  foreign key (${w("question")}) references ${t("knockoutQuestions")} (${q("id")}) on delete cascade
);
create index if not exists ${index("knockoutAnswers", "question_idx")} on ${t("knockoutAnswers")} (${w("question")});${
    ctx.owns("knockoutAnswers")
      ? ""
      : `\ncreate unique index if not exists ${index("knockoutAnswers", "answer_key")} on ${t("knockoutAnswers")} (${w("application")}, ${w("question")});`
  }
${lockModuleTable(ctx, "knockoutAnswers", { read: true })}${readPolicy("knockoutAnswers", w("tenant"))}

-- How long a closed application is kept: retain_until, extended when the
-- candidate consents, and when the candidate was asked.
create table if not exists ${t("retention")} (
  ${r("application")} uuid primary key,
  ${r("tenant")} ${idType} not null,
  ${r("retainUntil")} timestamptz not null,
  ${r("consentAt")} timestamptz,
  ${r("askedAt")} timestamptz,
  ${r("createdAt")} timestamptz not null default now(),
  foreign key (${r("application")}) references ${t("applications")} (${a("id")}) on delete cascade
);
create index if not exists ${index("retention", "due_idx")} on ${t("retention")} (${r("tenant")}, ${r("retainUntil")});${
    ctx.owns("retention")
      ? ""
      : `\ncreate unique index if not exists ${index("retention", "application_key")} on ${t("retention")} (${r("application")});`
  }
${lockModuleTable(ctx, "retention", { read: true })}${readPolicy("retention", r("tenant"))}

-- The active applications that stayed in their stage longer than the stage's
-- rotting_after_days, oldest first: the digest of what is late.
create or replace function ${fn("overdue_applications")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${allowed("overdue_applications.tenant", read)} then
    ${forbidden}
  end if;
  return ${overdue};
end;
$$;
${userGrant(`${fn("overdue_applications")}(${idType})`)}

-- Replaces a job's knockout questions with questions, a list of
-- { question, accepted } where accepted lists the answers that pass. Needs
-- hiring.manage.
create or replace function ${fn("save_knockout_questions")}(job uuid, questions jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_job ${t("jobs")};
begin${sessionLive}
  select * into v_job from ${t("jobs")} x where x.${j("id")} = save_knockout_questions.job;
  if v_job.${j("id")} is null or not ${allowed(`v_job.${j("tenant")}`, manage)} then
    ${fail("HIRING_JOB_NOT_FOUND", "no such job you can change", "P0002")}
  end if;
  if jsonb_typeof(save_knockout_questions.questions) is distinct from 'array'
    or jsonb_array_length(save_knockout_questions.questions) > 50 then
    ${invalid("knockout questions are a list of at most 50 { question, accepted }")}
  end if;
  delete from ${t("knockoutQuestions")} x where x.${q("job")} = v_job.${j("id")};
  insert into ${t("knockoutQuestions")} (${q("tenant")}, ${q("job")}, ${q("position")}, ${q("question")}, ${q("accepted")})
  select v_job.${j("tenant")}, v_job.${j("id")}, e.ordinality - 1, trim(e.item ->> 'question'), e.item -> 'accepted'
  from jsonb_array_elements(save_knockout_questions.questions) with ordinality e(item, ordinality);
  return coalesce((select jsonb_agg(${questionJson("x")} order by x.${q("position")})
    from ${t("knockoutQuestions")} x where x.${q("job")} = v_job.${j("id")}), '[]'::jsonb);
exception
  when check_violation or not_null_violation then
    ${invalid("each knockout question has 1 to 500 characters and 1 to 20 accepted answers")}
end;
$$;
${userGrant(`${fn("save_knockout_questions")}(uuid, jsonb)`)}

-- A job's knockout questions in order.
create or replace function ${fn("knockout_questions")}(job uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${questionJson("x")} order by x.${q("position")}), '[]'::jsonb)
  from ${t("knockoutQuestions")} x
  where x.${q("job")} = knockout_questions.job and ${allowed(`x.${q("tenant")}`, read)}
$$;
${userGrant(`${fn("knockout_questions")}(uuid)`)}

-- Records the answers ({ questionId: answer }) to an application's knockout
-- questions. An answer outside a question's accepted list, or a missing one,
-- fails it; any failure rejects the application with the reason "knockout".
-- Returns { passed, failed: [questionId], application }.
create or replace function ${fn("answer_knockout_questions")}(application uuid, answers jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t("applications")};
  v_failed jsonb;
  v_app jsonb;
begin${sessionLive}
  select * into v_row from ${t("applications")} x where x.${a("id")} = answer_knockout_questions.application;
  if v_row.${a("id")} is null or not ${allowed(`v_row.${a("tenant")}`, write)} then
    ${missing}
  end if;
  if jsonb_typeof(answer_knockout_questions.answers) is distinct from 'object' then
    ${invalid("answers map each question id to an answer")}
  end if;
  if ${state("v_row")} <> 'active' then
    ${fail("HIRING_APPLICATION_CLOSED", "a closed application takes no answers", "55000")}
  end if;
  insert into ${t("knockoutAnswers")} (${w("tenant")}, ${w("application")}, ${w("question")}, ${w("answer")}, ${w("passed")})
  select v_row.${a("tenant")}, v_row.${a("id")}, k.${q("id")},
    coalesce(answer_knockout_questions.answers -> k.${q("id")}::text, 'null'::jsonb),
    coalesce(k.${q("accepted")} @> jsonb_build_array(answer_knockout_questions.answers -> k.${q("id")}::text), false)
  from ${t("knockoutQuestions")} k
  where k.${q("job")} = v_row.${a("job")}
  on conflict (${w("application")}, ${w("question")}) do update
    set ${w("answer")} = excluded.${w("answer")}, ${w("passed")} = excluded.${w("passed")}, ${w("answeredAt")} = now();
  select coalesce(jsonb_agg(x.${w("question")} order by k.${q("position")}), '[]'::jsonb) into v_failed
  from ${t("knockoutAnswers")} x
  join ${t("knockoutQuestions")} k on k.${q("id")} = x.${w("question")}
  where x.${w("application")} = v_row.${a("id")} and not x.${w("passed")};
  if jsonb_array_length(v_failed) > 0 then
    v_app := ${fn("close_application")}(v_row.${a("id")}, 'rejected', 'knockout');
  else
    v_app := ${fn("application_detail")}(v_row.${a("id")});
  end if;
  return jsonb_build_object('passed', jsonb_array_length(v_failed) = 0, 'failed', v_failed, 'application', v_app);
end;
$$;
${userGrant(`${fn("answer_knockout_questions")}(uuid, jsonb)`)}

-- The closed applications whose retention runs out within within_days (or has
-- run out), oldest first, with when the candidate was asked to consent. A closed
-- application without a retention row is kept for default_days after it closed.
create or replace function ${fn("applications_due_for_retention")}(tenant ${idType}, default_days integer default 28, within_days integer default 7)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin${sessionLive}
  if not ${allowed("applications_due_for_retention.tenant", manage)} then
    ${forbidden}
  end if;
  if applications_due_for_retention.default_days not between 1 and 3650
    or applications_due_for_retention.within_days not between 0 and 365 then
    ${invalid("default_days is 1 to 3650 and within_days 0 to 365")}
  end if;
  insert into ${t("retention")} (${r("application")}, ${r("tenant")}, ${r("retainUntil")})
  select x.${a("id")}, x.${a("tenant")}, x.${a("updatedAt")} + make_interval(days => applications_due_for_retention.default_days)
  from ${t("applications")} x
  where x.${a("tenant")} = applications_due_for_retention.tenant and ${state("x")} <> 'active'
  on conflict (${r("application")}) do nothing;
  return coalesce((
    select jsonb_agg(jsonb_build_object('${applicationKey}', y.${r("application")}, 'retainUntil', y.${r("retainUntil")},
        'consentAt', y.${r("consentAt")}, 'askedAt', y.${r("askedAt")}, 'expired', y.${r("retainUntil")} <= now())
      order by y.${r("retainUntil")}, y.${r("application")})
    from ${t("retention")} y
    where y.${r("tenant")} = applications_due_for_retention.tenant
      and y.${r("retainUntil")} <= now() + make_interval(days => applications_due_for_retention.within_days)
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("applications_due_for_retention")}(${idType}, integer, integer)`)}

-- Records that the candidate was asked to consent (asked) or consented to keep
-- the application until until. Needs hiring.manage.
create or replace function ${fn("set_application_retention")}(application uuid, until timestamptz default null, asked boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t("applications")};
  v_kept ${t("retention")};
begin${sessionLive}
  select * into v_row from ${t("applications")} x where x.${a("id")} = set_application_retention.application;
  if v_row.${a("id")} is null or not ${allowed(`v_row.${a("tenant")}`, manage)} then
    ${missing}
  end if;
  if set_application_retention.until is not null and set_application_retention.until > now() + interval '2 years' then
    ${invalid("consent keeps an application for at most two years")}
  end if;
  insert into ${t("retention")} (${r("application")}, ${r("tenant")}, ${r("retainUntil")}, ${r("consentAt")}, ${r("askedAt")})
  values (v_row.${a("id")}, v_row.${a("tenant")}, coalesce(set_application_retention.until, now()),
    case when set_application_retention.until is null then null else now() end,
    case when set_application_retention.asked then now() end)
  on conflict (${r("application")}) do update set
    ${r("retainUntil")} = coalesce(set_application_retention.until, ${t("retention")}.${r("retainUntil")}),
    ${r("consentAt")} = case when set_application_retention.until is null then ${t("retention")}.${r("consentAt")} else now() end,
    ${r("askedAt")} = case when set_application_retention.asked then now() else ${t("retention")}.${r("askedAt")} end
  returning * into v_kept;
  return jsonb_build_object('${applicationKey}', v_kept.${r("application")}, 'retainUntil', v_kept.${r("retainUntil")},
    'consentAt', v_kept.${r("consentAt")}, 'askedAt', v_kept.${r("askedAt")}, 'expired', v_kept.${r("retainUntil")} <= now());
end;
$$;
${userGrant(`${fn("set_application_retention")}(uuid, timestamptz, boolean)`)}

-- Deletes the closed applications whose retention ran out, with their
-- scorecards, interviews and answers. Returns how many it deleted. Needs
-- hiring.manage.
create or replace function ${fn("erase_expired_applications")}(tenant ${idType})
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_count integer;
begin${sessionLive}
  if not ${allowed("erase_expired_applications.tenant", manage)} then
    ${forbidden}
  end if;
  delete from ${t("applications")} x
  using ${t("retention")} y
  where y.${r("application")} = x.${a("id")} and y.${r("tenant")} = erase_expired_applications.tenant
    and x.${a("tenant")} = erase_expired_applications.tenant
    and ${state("x")} <> 'active' and y.${r("retainUntil")} <= now();
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${userGrant(`${fn("erase_expired_applications")}(${idType})`)}
`;
}

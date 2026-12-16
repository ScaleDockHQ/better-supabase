import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import {
  filterAny,
  filterSet,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecord, loadRecordUnguarded } from "../record-guard.ts";
import { fail, pageSize, userGrant } from "../shared.ts";
import { keysetBefore } from "./keyset.ts";
import { sequenceSql } from "./sequences-sql.ts";

const UUID =
  "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$";

const ADDRESS = "^[^@[:space:]]+@[^@[:space:]]+$";

/** The step ids of a steps array, in order. */
const stepIds = (json: string): string =>
  `array(select t.value ->> 'id' from jsonb_array_elements(${json}) with ordinality as t(value, ord) order by t.ord)`;

/** Whether a steps array has an email step. */
const sendsEmail = (json: string): string =>
  `exists (select 1 from jsonb_array_elements(${json}) t where t.value ->> 'kind' = 'email')`;

function stepsCheck(ctx: BlockSqlContext): string {
  const q = sequenceSql(ctx);
  const { fn, invalid } = q;

  return `-- Checks a steps array: [{ id, kind, ... }] where an email step has a
-- subject and text or html, a task step a title, and a wait step minutes.
create or replace function ${fn("sequence_steps_check")}(steps jsonb, mail boolean)
returns void
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_step jsonb;
  v_ids text[] := '{}';
  v_id text;
begin
  if sequence_steps_check.steps is null or jsonb_typeof(sequence_steps_check.steps) <> 'array' then
    ${invalid("steps must be an array")}
  end if;
  if jsonb_array_length(sequence_steps_check.steps) > 50 then
    ${invalid("a sequence has at most 50 steps")}
  end if;
  for v_step in select t.value from jsonb_array_elements(sequence_steps_check.steps) t loop
    if jsonb_typeof(v_step) <> 'object' then
      ${invalid("each step must be an object")}
    end if;
    v_id := v_step ->> 'id';
    if v_id is null or v_id !~ '^[a-z0-9][a-z0-9_-]{0,62}$' then
      ${invalid('step id: use lowercase letters, digits, "_" or "-"')}
    end if;
    if v_id = any(v_ids) then
      ${invalid("step ids must be unique")}
    end if;
    v_ids := v_ids || v_id;
    case v_step ->> 'kind'
      when 'wait' then
        if jsonb_typeof(v_step -> 'minutes') is distinct from 'number'
          or (v_step ->> 'minutes')::numeric <> trunc((v_step ->> 'minutes')::numeric)
          or (v_step ->> 'minutes')::numeric not between 1 and 525600 then
          ${invalid("a wait step waits 1 to 525600 whole minutes")}
        end if;
      when 'email' then
        if not sequence_steps_check.mail then
          ${invalid("email steps need the mail-sync block")}
        end if;
        if length(coalesce(trim(v_step ->> 'subject'), '')) not between 1 and 300 then
          ${invalid("an email step needs a subject of 1 to 300 characters")}
        end if;
        if coalesce(v_step ->> 'text', v_step ->> 'html') is null then
          ${invalid("an email step needs text or html")}
        end if;
        if length(coalesce(v_step ->> 'text', '')) + length(coalesce(v_step ->> 'html', '')) > 200000 then
          ${invalid("an email step's body is at most 200000 characters")}
        end if;
        if v_step ? 'track' and jsonb_typeof(v_step -> 'track') <> 'boolean' then
          ${invalid("track must be true or false")}
        end if;
        if v_step ? 'consentPurpose' and coalesce(v_step ->> 'consentPurpose', '') !~ '^[a-z][a-z0-9_.-]{0,62}$' then
          ${invalid("consentPurpose must be a consent purpose key")}
        end if;
        if v_step ? 'templateVersionId' and coalesce(v_step ->> 'templateVersionId', '') !~ '${UUID}' then
          ${invalid("templateVersionId must be a uuid")}
        end if;
      when 'task' then
        if length(coalesce(trim(v_step ->> 'title'), '')) not between 1 and 200 then
          ${invalid("a task step needs a title of 1 to 200 characters")}
        end if;
        if length(coalesce(v_step ->> 'body', '')) > 10000 then
          ${invalid("a task step's body is at most 10000 characters")}
        end if;
        if v_step ? 'dueInMinutes' and (jsonb_typeof(v_step -> 'dueInMinutes') is distinct from 'number'
          or (v_step ->> 'dueInMinutes')::numeric <> trunc((v_step ->> 'dueInMinutes')::numeric)
          or (v_step ->> 'dueInMinutes')::numeric not between 0 and 525600) then
          ${invalid("dueInMinutes must be 0 to 525600 whole minutes")}
        end if;
      else
        ${invalid("a step's kind must be email, task or wait")}
    end case;
  end loop;
end;
$$;
revoke execute on function ${fn("sequence_steps_check")}(jsonb, boolean) from public, anon, authenticated;
`;
}

function placement(ctx: BlockSqlContext): string {
  const q = sequenceSql(ctx);
  const { fn, s, r, e, d } = q;

  return `-- A recipient in a sequence with their completed steps.
create or replace function ${fn("sequence_member_json")}(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x.${e("id")}, 'organizationId', x.${e("tenant")}, 'sequenceId', x.${r("sequence")},
    'subjectType', x.${e("subjectType")}, 'subjectId', x.${e("subjectId")}, 'address', x.${r("address")}, 'name', x.${r("name")},
    'accountId', x.${r("account")}, 'threadId', x.${r("thread")}, 'step', o.${d("step")}, 'nextRunAt', o.${d("dueAt")},
    'status', ${q.runStatus("x")}, 'exitReason', case when x.${e("status")} = 'cancelled' then x.${e("cancelReason")} end,
    'attempts', x.${r("attempts")}, 'lastError', x.${r("lastError")},
    'variables', x.${r("variables")}, 'enrolledBy', x.${e("enrolledBy")}, 'createdAt', x.${e("enrolledAt")}, 'updatedAt', x.${e("updatedAt")},
    'completedSteps', coalesce((select jsonb_agg(y.${d("step")} order by y.${d("completedAt")}, y.${d("step")}) from ${q.done} y
      where y.${d("enrollment")} = x.${e("id")} and y.${d("completedAt")} is not null), '[]'::jsonb))
  from ${q.enrollments} x
  left join ${q.done} o on o.${d("enrollment")} = x.${e("id")} and o.${d("completedAt")} is null
  where x.${e("id")} = sequence_member_json.enrollment_id and x.${r("sequence")} is not null;
$$;
revoke execute on function ${fn("sequence_member_json")}(uuid) from public, anon, authenticated;

-- Moves a recipient to their first step not done: its open step row is due
-- once a wait step's minutes pass, the others right away. A recipient already
-- on that step keeps their schedule. A run that ended, or has every step
-- done, keeps no open step.
create or replace function ${fn("sequence_place")}(enrollment_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${q.enrollments};
  v_steps jsonb;
  v_next jsonb;
  v_current text;
  v_due timestamptz;
begin
  select * into v_row from ${q.enrollments} x
  where x.${e("id")} = sequence_place.enrollment_id and x.${r("sequence")} is not null
  for update;
  if v_row.${e("id")} is null then
    return;
  end if;
  if v_row.${e("status")} <> 'active' then
    delete from ${q.done} y where y.${d("enrollment")} = v_row.${e("id")} and y.${d("completedAt")} is null;
    return;
  end if;
  select y.${s("steps")} into v_steps from ${q.sequences} y where y.${s("id")} = v_row.${r("sequence")};
  select t.value into v_next
  from jsonb_array_elements(coalesce(v_steps, '[]'::jsonb)) with ordinality as t(value, ord)
  where not exists (
    select 1 from ${q.done} z
    where z.${d("enrollment")} = v_row.${e("id")} and z.${d("step")} = t.value ->> 'id' and z.${d("completedAt")} is not null
  )
  order by t.ord
  limit 1;
  ${q.openStep(`v_row.${e("id")}`, "v_current, v_due")}
  if v_next is not null and (v_next ->> 'id') is not distinct from v_current then
    return;
  end if;
  delete from ${q.done} y where y.${d("enrollment")} = v_row.${e("id")} and y.${d("completedAt")} is null;
  if v_next is not null then
    insert into ${q.done} (${d("enrollment")}, ${d("tenant")}, ${d("step")}, ${d("dueAt")}, ${d("completedBy")}, ${d("completedAt")})
    values (v_row.${e("id")}, v_row.${e("tenant")}, v_next ->> 'id',
      case when v_next ->> 'kind' = 'wait' then now() + make_interval(mins => (v_next ->> 'minutes')::integer) else now() end, null, null);
  end if;
  update ${q.enrollments} x
  set ${r("attempts")} = 0, ${r("lastError")} = null, ${e("updatedAt")} = now()
  where x.${e("id")} = v_row.${e("id")};
end;
$$;
revoke execute on function ${fn("sequence_place")}(uuid) from public, anon, authenticated;

-- Ends a recipient's run (reason: replied, manual, failed, archived,
-- unsubscribed or bounced) by cancelling their enrollment; the completed
-- steps stay. A manual exit is audited.
create or replace function ${fn("sequence_exit")}(enrollment_id uuid, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform ${fn("enrollment_cancel")}(sequence_exit.enrollment_id, sequence_exit.reason,
    case when sequence_exit.reason = 'manual' then auth.uid() end);
end;
$$;
revoke execute on function ${fn("sequence_exit")}(uuid, text) from public, anon, authenticated;

-- Marks the recipient's current step done and moves them on.
create or replace function ${fn("sequence_step_done")}(enrollment_id uuid, step text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform ${fn("enrollment_mark")}(sequence_step_done.enrollment_id, sequence_step_done.step, true, null);
  perform ${fn("sequence_place")}(sequence_step_done.enrollment_id);
end;
$$;
revoke execute on function ${fn("sequence_step_done")}(uuid, text) from public, anon, authenticated;

-- Gives every running recipient of a sequence its current steps and moves
-- them to their first step not done.
create or replace function ${fn("sequence_resync")}(sequence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sequence ${q.sequences};
  v_row ${q.enrollments};
begin
  select * into v_sequence from ${q.sequences} x where x.${s("id")} = sequence_resync.sequence_id;
  for v_row in
    select * from ${q.enrollments} x
    where x.${r("sequence")} = sequence_resync.sequence_id and x.${e("status")} = 'active'
    for update
  loop
    perform ${fn("enrollment_ensure")}(v_sequence.${s("tenant")}, ${q.program(`v_sequence.${s("id")}`)}, v_sequence.${s("version")}, ${stepIds(`v_sequence.${s("steps")}`)},
      v_row.${e("subjectType")}, v_row.${e("subjectId")}, null);
    perform ${fn("sequence_place")}(v_row.${e("id")});
  end loop;
end;
$$;
revoke execute on function ${fn("sequence_resync")}(uuid) from public, anon, authenticated;
`;
}

function authoring(ctx: BlockSqlContext): string {
  const q = sequenceSql(ctx);

  const description = q.has("sequences", "description")
    ? `${q.s("description")}, `
    : "";

  const status = q.cast("sequences", "status", "v_status");
  const { fn, s, r, e, mail } = q;

  const counts = (id: string): string =>
    `(select jsonb_build_object('active', count(*) filter (where ${q.runStatus("m")} = 'active'), 'paused', count(*) filter (where ${q.runStatus("m")} = 'paused'),
      'completed', count(*) filter (where m.${e("status")} = 'completed'), 'exited', count(*) filter (where m.${e("status")} = 'cancelled'),
      'replied', count(*) filter (where m.${e("status")} = 'cancelled' and m.${e("cancelReason")} = 'replied'))
    from ${q.enrollments} m where m.${r("sequence")} = ${id})`;

  const nameKeys = [
    { expr: `x.${s("name")}`, dir: "asc", type: "text" },
    { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
  ] as const;

  const pageList = {
    name: "page_sequences",
    from: q.sequences,
    alias: "x",
    where: [
      `x.${s("tenant")} = page_sequences.tenant`,
      `(${filterSet("status")} or x.${s("status")}::text <> 'archived')`,
      filterAny("status", `x.${s("status")}::text`),
    ],
    keys: nameKeys,
    sorts: {
      name: nameKeys,
      updatedAt: [
        { expr: `x.${s("updatedAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { status: `x.${s("status")}::text` },
    rowJson: `${q.sequenceJson("x")} || jsonb_build_object('counts', ${counts(`x.${s("id")}`)})`,
    invalid: q.invalid,
  } as const;

  const mailboxCheck =
    mail === undefined
      ? `if v_account is not null then
    ${q.invalid("accountId needs the mail-sync block")}
  end if;`
      : `if v_account is not null and not exists (
    select 1 from ${mail.table("accounts")} k
    where k.${mail.col("accounts", "id")} = v_account and k.${mail.col("accounts", "tenant")} = upsert_sequence.tenant
      and k.${mail.col("accounts", "status")} <> 'disconnected'
  ) then
    ${q.invalid("accountId must be a connected mailbox of this organization")}
  end if;`;

  const record = (type: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'key', v_row.${s("key")}, 'status', v_row.${s("status")})`,
      subject: `'sequences/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "data",
        targetType: "sequence",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `v_row.${s("name")}`,
        summary: `'${summary}'`,
      },
    });

  return `-- Creates or changes a sequence. sequence is { id?, key, name,
-- description, status, exitOnReply, accountId, steps }; keys left out keep
-- their value. Changing the steps raises the version and moves running
-- recipients onto the new steps. Archiving ends every run.
create or replace function ${fn("upsert_sequence")}(tenant ${ctx.idType}, sequence jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old ${q.sequences};
  v_row ${q.sequences};
  v_key text;
  v_name text;
  v_description text;
  v_status text;
  v_exit boolean;
  v_account uuid;
  v_steps jsonb;
  v_run uuid;
begin
  if not ${q.allowed("upsert_sequence.tenant", q.manage)} then
    ${q.forbidden("not allowed to manage sequences")}
  end if;
  if upsert_sequence.sequence is null or jsonb_typeof(upsert_sequence.sequence) <> 'object' then
    ${q.invalid("sequence must be an object")}
  end if;
  v_id := nullif(upsert_sequence.sequence ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from ${q.sequences} x
    where x.${s("id")} = v_id and x.${s("tenant")} = upsert_sequence.tenant
    for update;
    if v_old.${s("id")} is null then
      ${q.sequenceMissing}
    end if;
  end if;
  v_key := coalesce(upsert_sequence.sequence ->> 'key', v_old.${s("key")});
  v_name := trim(coalesce(upsert_sequence.sequence ->> 'name', v_old.${s("name")}));
  v_description := case when upsert_sequence.sequence ? 'description'
    then nullif(trim(upsert_sequence.sequence ->> 'description'), '') else ${q.opt("v_old", "sequences", "description")} end;${
      q.has("sequences", "description")
        ? ""
        : `
  if v_description is not null then
    ${fail("SEQUENCE_DESCRIPTION_UNSUPPORTED", "this sequences table has no description column", "22023")}
  end if;`
    }
  v_status := coalesce(upsert_sequence.sequence ->> 'status', v_old.${s("status")}::text, 'draft');
  v_exit := case when upsert_sequence.sequence ? 'exitOnReply'
    then (upsert_sequence.sequence ->> 'exitOnReply')::boolean else coalesce(v_old.${s("exitOnReply")}, true) end;
  v_account := case when upsert_sequence.sequence ? 'accountId'
    then nullif(upsert_sequence.sequence ->> 'accountId', '')::uuid else v_old.${s("account")} end;
  v_steps := case when upsert_sequence.sequence ? 'steps'
    then upsert_sequence.sequence -> 'steps' else coalesce(v_old.${s("steps")}, '[]'::jsonb) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9-]{0,62}$' then
    ${q.invalid('key: use lowercase letters, digits or "-", starting with a letter')}
  end if;
  if v_old.${s("id")} is not null and v_key <> v_old.${s("key")} then
    ${q.invalid("a sequence's key can't change")}
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    ${q.invalid("name must be 1 to 200 characters")}
  end if;
  if length(v_description) > 2000 then
    ${q.invalid("description must be at most 2000 characters")}
  end if;
  if v_status not in ('draft', 'active', 'paused', 'archived') then
    ${q.invalid("status must be draft, active, paused or archived")}
  end if;
  if v_exit is null then
    ${q.invalid("exitOnReply must be true or false")}
  end if;
  perform ${fn("sequence_steps_check")}(v_steps, ${mail === undefined ? "false" : "true"});
  if v_status = 'active' and jsonb_array_length(v_steps) = 0 then
    ${q.invalid("an active sequence needs at least one step")}
  end if;
  ${mailboxCheck}
  ${ctx.hook("before_sequence_save", [
    [ctx.idType, "upsert_sequence.tenant"],
    ["jsonb", "upsert_sequence.sequence"],
  ])}
  if v_old.${s("id")} is null then
    insert into ${q.sequences} (${s("tenant")}, ${s("key")}, ${s("name")}, ${description}${s("status")}, ${s("exitOnReply")}, ${s("account")}, ${s("steps")}, ${s("version")}, ${s("createdBy")})
    values (upsert_sequence.tenant, v_key, v_name, ${q.has("sequences", "description") ? "v_description, " : ""}${status}, v_exit, v_account, v_steps, 1, auth.uid())
    returning * into v_row;
  else
    update ${q.sequences} x
    set ${s("name")} = v_name, ${q.has("sequences", "description") ? `${s("description")} = v_description, ` : ""}${s("status")} = ${status}, ${s("exitOnReply")} = v_exit,
      ${s("account")} = v_account, ${s("steps")} = v_steps,
      ${s("version")} = x.${s("version")} + case when x.${s("steps")} is distinct from v_steps then 1 else 0 end,
      ${s("updatedAt")} = now()
    where x.${s("id")} = v_old.${s("id")}
    returning * into v_row;
    if v_old.${s("steps")} is distinct from v_row.${s("steps")} then
      perform ${fn("sequence_resync")}(v_row.${s("id")});
    end if;
    if v_row.${s("status")} = 'archived' and v_old.${s("status")} <> 'archived' then
      for v_run in
        select x.${e("id")} from ${q.enrollments} x
        where x.${r("sequence")} = v_row.${s("id")} and x.${e("status")} = 'active'
      loop
        perform ${fn("sequence_exit")}(v_run, 'archived');
      end loop;
    end if;
  end if;
  ${createdOrUpdated(`v_old.${s("id")} is null`, (verb) => record(`sequence.${verb}`, `${verb} a sequence`))}
  ${ctx.hook("after_sequence_save", [["uuid", `v_row.${s("id")}`]])}
  return ${q.sequenceJson("v_row")} || jsonb_build_object('counts', ${counts(`v_row.${s("id")}`)});
end;
$$;
${userGrant(`${fn("upsert_sequence")}(${ctx.idType}, jsonb)`)}

-- An organization's sequences with their recipient counts, by name. status
-- filters; without it archived sequences stay out.
create or replace function ${fn("list_sequences")}(tenant ${ctx.idType}, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${q.allowed("list_sequences.tenant", q.read)} then
    ${q.forbidden("not allowed to read sequences")}
  end if;
  return coalesce((
    select jsonb_agg(${q.sequenceJson("x")} || jsonb_build_object('counts', ${counts(`x.${s("id")}`)}) order by x.${s("name")}, x.${s("id")})
    from ${q.sequences} x
    where x.${s("tenant")} = list_sequences.tenant
      and (case when list_sequences.status is null then x.${s("status")} <> 'archived' else x.${s("status")}::text = list_sequences.status end)
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_sequences")}(${ctx.idType}, text)`)}

-- Sequences by name as a keyset page (ADR 0749, 0779). filters is { status (a
-- value or a list of them; archived sequences stay out without it), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_sequences")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_sequences.filters, '{}'::jsonb);
  ${listDeclare(pageList)}
begin
  if not ${q.allowed("page_sequences.tenant", q.read)} then
    ${q.forbidden("not allowed to read sequences")}
  end if;
  ${listBody(pageList)}
end;
$$;
${userGrant(`${fn("page_sequences")}(${ctx.idType}, jsonb)`)}

-- One sequence with its recipient counts.
create or replace function ${fn("get_sequence")}(sequence_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${q.sequences};
begin
  select * into v_row from ${q.sequences} x where x.${s("id")} = get_sequence.sequence_id;
  if v_row.${s("id")} is null or not ${q.allowed(`v_row.${s("tenant")}`, q.read)} then
    ${q.sequenceMissing}
  end if;
  return ${q.sequenceJson("v_row")} || jsonb_build_object('counts', ${counts(`v_row.${s("id")}`)});
end;
$$;
${userGrant(`${fn("get_sequence")}(uuid)`)}

-- Deletes a sequence with its enrollments; false when there was none or the
-- caller can't read it.
create or replace function ${fn("delete_sequence")}(sequence_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${q.sequences};
begin
  select * into v_row from ${q.sequences} x where x.${s("id")} = delete_sequence.sequence_id for update;
  if v_row.${s("id")} is null or not ${q.allowed(`v_row.${s("tenant")}`, q.read)} then
    return false;
  end if;
  if not ${q.allowed(`v_row.${s("tenant")}`, q.manage)} then
    ${q.forbidden("not allowed to manage sequences")}
  end if;
  delete from ${q.enrollments} x where x.${q.e("tenant")} = v_row.${s("tenant")} and x.${q.e("program")} = ${q.program(`v_row.${s("id")}`)};
  delete from ${q.sequences} x where x.${s("id")} = v_row.${s("id")};
  ${record("sequence.deleted", "deleted a sequence")}
  return true;
end;
$$;
${userGrant(`${fn("delete_sequence")}(uuid)`)}
`;
}

function enrolling(ctx: BlockSqlContext): string {
  const q = sequenceSql(ctx);
  const { fn, s, r, e, mail, parties } = q;

  const enrollmentPage = {
    name: "page_sequence_enrollments",
    from: q.enrollments,
    alias: "x",
    where: [
      `x.${e("tenant")} = page_sequence_enrollments.tenant and x.${r("sequence")} is not null`,
      filterAny("sequenceId", `x.${r("sequence")}::text`),
      filterAny("subjectType", `x.${e("subjectType")}`),
      filterAny("subjectId", `x.${e("subjectId")}`),
      filterAny("status", q.runStatus("x")),
    ],
    keys: [
      { expr: `x.${e("enrolledAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${e("id")}`, dir: "desc", type: "uuid" },
    ],
    sorts: {
      enrolledAt: [
        { expr: `x.${e("enrolledAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${e("id")}`, dir: "desc", type: "uuid" },
      ],
    },
    facets: { status: q.runStatus("x") },
    rowJson: `${fn("sequence_member_json")}(x.${e("id")})`,
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("SEQUENCE_INVALID", message, "22023"),
  } as const;

  const a = (column: string): string => mail!.col("accounts", column);

  const person =
    parties === undefined
      ? ""
      : `if enroll_in_sequence.subject_type = ${sqlString(parties.naming.rename("person"))} then
    ${loadRecordUnguarded(
      `select y.${parties.col("people", "email")}, y.${parties.col("people", "name")} into v_email, v_label
    from ${parties.table("people")} y
    where y.${parties.col("people", "id")} = better_supabase.try_column_type(enroll_in_sequence.subject_id, (null::${parties.table("people")}).${parties.col("people", "id")}) and y.${parties.col("people", "tenant")} = v_sequence.${s("tenant")};`,
      q.invalid("no such person in this organization"),
      "guard in function",
      4,
    )}
    v_address := coalesce(v_address, lower(v_email));
    v_name := coalesce(v_name, v_label);
  end if;`;

  const mailbox =
    mail === undefined
      ? `if v_account is not null then
    ${q.invalid("accountId needs the mail-sync block")}
  end if;`
      : `if v_account is null then
    v_account := coalesce(v_sequence.${s("account")}, (
      select k.${a("id")} from ${mail.table("accounts")} k
      where k.${a("tenant")} = v_sequence.${s("tenant")} and k.${a("user")} = auth.uid() and k.${a("status")} = 'active'
      order by k.${a("createdAt")}, k.${a("id")}
      limit 1));
  else
    ${loadRecord(
      `select k.${a("user")} into v_owner from ${mail.table("accounts")} k
    where k.${a("id")} = v_account and k.${a("tenant")} = v_sequence.${s("tenant")} and k.${a("status")} <> 'disconnected';`,
      q.invalid("accountId must be a connected mailbox of this organization"),
      `if v_owner is distinct from auth.uid() and not ${q.allowed(`v_sequence.${s("tenant")}`, q.manage)} then
      ${q.forbidden("only a sequence manager sends from another user's mailbox")}
    end if;`,
      4,
    )}
  end if;
  if v_account is null and ${sendsEmail(`v_sequence.${s("steps")}`)} then
    ${q.invalid("connect a mailbox or set one on the sequence to send its email steps")}
  end if;`;

  return `-- Enrolls a record (subject_type, subject_id) in an active sequence. attrs
-- is { address, name, accountId, variables }: a person's email and name fill
-- address and name when left out, and the mailbox defaults to the
-- sequence's, then the caller's. A finished or exited run starts over.
create or replace function ${fn("enroll_in_sequence")}(sequence_id uuid, subject_type text, subject_id text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sequence ${q.sequences};
  v_row ${q.enrollments};
  v_attrs jsonb := coalesce(enroll_in_sequence.attrs, '{}'::jsonb);
  v_address text;
  v_name text;
  v_email text;
  v_label text;
  v_account uuid;
  v_owner uuid;
  v_variables jsonb;
  v_id uuid;
begin
  select * into v_sequence from ${q.sequences} x where x.${s("id")} = enroll_in_sequence.sequence_id;
  if v_sequence.${s("id")} is null or not (${q.allowed(`v_sequence.${s("tenant")}`, q.read)} or ${q.allowed(`v_sequence.${s("tenant")}`, q.enroll)}) then
    ${q.sequenceMissing}
  end if;
  if not ${q.allowed(`v_sequence.${s("tenant")}`, q.enroll)} then
    ${q.forbidden("not allowed to enroll in sequences")}
  end if;
  if v_sequence.${s("status")} <> 'active' then
    ${fail("SEQUENCE_NOT_ACTIVE", "only an active sequence takes enrollments", "55000")}
  end if;
  if jsonb_typeof(v_attrs) <> 'object' then
    ${q.invalid("attrs must be an object")}
  end if;
  if enroll_in_sequence.subject_type is null or enroll_in_sequence.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' then
    ${q.invalid("subject_type: use lowercase letters, digits or _")}
  end if;
  if enroll_in_sequence.subject_id is null or length(enroll_in_sequence.subject_id) not between 1 and 200 then
    ${q.invalid("subject_id must be 1 to 200 characters")}
  end if;
  v_address := lower(nullif(trim(v_attrs ->> 'address'), ''));
  v_name := nullif(trim(v_attrs ->> 'name'), '');
  v_account := nullif(v_attrs ->> 'accountId', '')::uuid;
  v_variables := coalesce(v_attrs -> 'variables', '{}'::jsonb);
  ${person}
  if v_address is not null and (length(v_address) > 320 or v_address !~ '${ADDRESS}') then
    ${q.invalid("address must be an email address")}
  end if;
  if length(v_name) > 200 then
    ${q.invalid("name must be at most 200 characters")}
  end if;
  if jsonb_typeof(v_variables) <> 'object' or length(v_variables::text) > 10000 then
    ${q.invalid("variables must be an object of at most 10000 characters")}
  end if;
  if v_address is null and ${sendsEmail(`v_sequence.${s("steps")}`)} then
    ${q.invalid("the recipient needs an email address for the sequence's email steps")}
  end if;
  ${mailbox}
  ${ctx.hook("before_sequence_enroll", [
    ["uuid", "enroll_in_sequence.sequence_id"],
    ["text", "enroll_in_sequence.subject_type"],
    ["text", "enroll_in_sequence.subject_id"],
  ])}
  select * into v_row from ${q.enrollments} x
  where x.${e("tenant")} = v_sequence.${s("tenant")} and x.${e("program")} = ${q.program(`v_sequence.${s("id")}`)}
    and x.${e("subjectType")} = enroll_in_sequence.subject_type and x.${e("subjectId")} = enroll_in_sequence.subject_id
  for update;
  if v_row.${e("id")} is not null and v_row.${e("status")} = 'active' then
    return ${fn("sequence_member_json")}(v_row.${e("id")});
  end if;
  if v_row.${e("id")} is not null then
    -- Starting over: the run begins again with none of the steps done.
    perform ${fn("enrollment_restart")}(v_row.${e("id")}, v_sequence.${s("version")}, ${stepIds(`v_sequence.${s("steps")}`)}, auth.uid());
    v_id := v_row.${e("id")};
  else
    v_id := ${fn("enrollment_ensure")}(v_sequence.${s("tenant")}, ${q.program(`v_sequence.${s("id")}`)}, v_sequence.${s("version")}, ${stepIds(`v_sequence.${s("steps")}`)},
      enroll_in_sequence.subject_type, enroll_in_sequence.subject_id, auth.uid());
  end if;
  update ${q.enrollments} x
  set ${r("sequence")} = v_sequence.${s("id")}, ${r("address")} = v_address, ${r("name")} = v_name, ${r("account")} = v_account,
    ${r("thread")} = null, ${r("variables")} = v_variables, ${r("attempts")} = 0, ${r("lastError")} = null, ${e("updatedAt")} = now()
  where x.${e("id")} = v_id;
  perform ${fn("sequence_place")}(v_id);
  ${ctx.hook("after_sequence_enroll", [["uuid", "v_id"]])}
  return ${fn("sequence_member_json")}(v_id);
end;
$$;
${userGrant(`${fn("enroll_in_sequence")}(uuid, text, text, jsonb)`)}

-- Pauses, resumes or exits a recipient's run (action: pause, resume, exit).
create or replace function ${fn("change_sequence_enrollment")}(enrollment_id uuid, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${q.enrollments};
  v_status text;
begin
  select * into v_row from ${q.enrollments} x
  where x.${e("id")} = change_sequence_enrollment.enrollment_id and x.${r("sequence")} is not null
  for update;
  if v_row.${e("id")} is null or not (${q.allowed(`v_row.${e("tenant")}`, q.read)} or ${q.allowed(`v_row.${e("tenant")}`, q.enroll)}) then
    ${q.memberMissing}
  end if;
  if not ${q.allowed(`v_row.${e("tenant")}`, q.enroll)} then
    ${q.forbidden("not allowed to change sequence enrollments")}
  end if;
  v_status := ${q.runStatus("v_row")};
  case change_sequence_enrollment.action
    when 'pause' then
      if v_status <> 'active' then
        ${q.invalid("only an active run can be paused")}
      end if;
      perform ${fn("enrollment_pause")}(v_row.${e("id")}, true, auth.uid());
    when 'resume' then
      if v_status <> 'paused' then
        ${q.invalid("only a paused run can be resumed")}
      end if;
      perform ${fn("enrollment_pause")}(v_row.${e("id")}, false, auth.uid());
    when 'exit' then
      if v_status not in ('active', 'paused') then
        ${q.invalid("only an active or paused run can be exited")}
      end if;
      perform ${fn("sequence_exit")}(v_row.${e("id")}, 'manual');
    else
      ${q.invalid("action must be pause, resume or exit")}
  end case;
  return ${fn("sequence_member_json")}(v_row.${e("id")});
end;
$$;
${userGrant(`${fn("change_sequence_enrollment")}(uuid, text)`)}

-- An organization's sequence recipients, newest first. filter is
-- { sequence, subjectType, subjectId, status, limit, before, beforeId }:
-- before and beforeId are the enrolledAt (when the run started) and id of the
-- previous page's last recipient.
create or replace function ${fn("list_sequence_enrollments")}(tenant ${ctx.idType}, filter jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filter jsonb := coalesce(list_sequence_enrollments.filter, '{}'::jsonb);
  v_parent uuid := nullif(v_filter ->> 'sequence', '')::uuid;
begin
  if not (${q.allowed("list_sequence_enrollments.tenant", q.read)} or ${q.allowed("list_sequence_enrollments.tenant", q.enroll)}) then
    ${q.forbidden("not allowed to read sequences")}
  end if;
  if jsonb_typeof(v_filter) <> 'object' then
    ${q.invalid("filter must be an object")}
  end if;
  return coalesce((
    select jsonb_agg(${fn("sequence_member_json")}(y.${e("id")}) order by y.${e("enrolledAt")} desc, y.${e("id")} desc)
    from (
      select x.${e("id")}, x.${e("enrolledAt")}
      from ${q.enrollments} x
      where x.${e("tenant")} = list_sequence_enrollments.tenant and x.${r("sequence")} is not null
        and (v_parent is null or x.${r("sequence")} = v_parent)
        and (v_filter ->> 'subjectType' is null or x.${e("subjectType")} = v_filter ->> 'subjectType')
        and (v_filter ->> 'subjectId' is null or x.${e("subjectId")} = v_filter ->> 'subjectId')
        and (v_filter ->> 'status' is null or ${q.runStatus("x")} = v_filter ->> 'status')
        and ${keysetBefore(`x.${e("enrolledAt")}`, `x.${e("id")}`, "(v_filter ->> 'before')::timestamptz", "(v_filter ->> 'beforeId')::uuid")}
      order by x.${e("enrolledAt")} desc, x.${e("id")} desc
      limit ${pageSize("(v_filter ->> 'limit')::integer", 50, 200)}
    ) y
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_sequence_enrollments")}(${ctx.idType}, jsonb)`)}

-- An organization's sequence recipients as a keyset page, newest first (ADR 1077). filters is { sequenceId, subjectType, subjectId, status (each a value or a list), sort (enrolledAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_sequence_enrollments")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_sequence_enrollments.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(enrollmentPage)}
begin
  if not (${q.allowed("page_sequence_enrollments.tenant", q.read)} or ${q.allowed("page_sequence_enrollments.tenant", q.enroll)}) then
    ${q.forbidden("not allowed to read sequences")}
  end if;
  ${listBody(enrollmentPage)}
end;
$$;
${userGrant(`${fn("page_sequence_enrollments")}(${ctx.idType}, jsonb)`)}

-- One sequence recipient, or a not-found error.
create or replace function ${fn("get_sequence_enrollment")}(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${q.enrollments}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_row from ${q.enrollments} x where x.${e("id")} = get_sequence_enrollment.enrollment_id;`, fail("SEQUENCE_ENROLLMENT_NOT_FOUND", "sequence enrollment not found", "P0002"), "guard in function")}
  -- A recipient is seen by sequences.read or sequences.enroll, as by
  -- page_sequence_enrollments; anyone else gets the not-found answer.
  if not (${q.allowed(`v_row.${e("tenant")}`, q.read)} or ${q.allowed(`v_row.${e("tenant")}`, q.enroll)}) then
    ${q.memberMissing}
  end if;
  return ${fn("sequence_member_json")}(v_row.${e("id")});
end;
$$;
${userGrant(`${fn("get_sequence_enrollment")}(uuid)`)}
`;
}

/** The sequences module's authoring and enrollment functions. */
export function sequenceFunctions(ctx: BlockSqlContext): string {
  return `${stepsCheck(ctx)}
${placement(ctx)}
${authoring(ctx)}
${enrolling(ctx)}`;
}

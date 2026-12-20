-- ==== alone: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:ecb070f41fb22ebd23742ef0f8a6607a19ab9fa547ddd11ab75ab7789dae1950
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."enrollment_programs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000),
  -- The subject types it enrolls; empty enrolls any.
  "subject_types" text[] not null default '{}',
  -- [{ id, title, description }], in order.
  "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array'),
  "enabled" boolean not null default true,
  "version" integer not null default 1,
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
create table "better_supabase"."enrollments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "program" text not null constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200),
  "program_version" integer,
  "subject_type" text not null constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid references auth.users (id) on delete cascade,
  -- The program's step ids when it enrolled or last changed.
  "steps" text[] not null default '{}',
  "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0),
  "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled')),
  "enrolled_by" uuid,
  "enrolled_at" timestamptz not null default now(),
  "starts_at" timestamptz,
  "ends_at" timestamptz,
  "completed_at" timestamptz,
  "cancelled_at" timestamptz,
  "paused_at" timestamptz,
  "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200),
  "updated_at" timestamptz not null default now(),
  constraint bsb_enrollments_check check (("subject_type" = 'user') = ("user_id" is not null)),
  constraint bsb_enrollments_check1 check ("user_id" is null or "subject_id" = "user_id"::text),
  unique nulls not distinct ("tenant_id", "program", "subject_type", "subject_id")
);
create index "enrollments_program_idx" on "better_supabase"."enrollments" ("tenant_id", "program", "status");
create index "enrollments_updated_idx" on "better_supabase"."enrollments" ("tenant_id", "updated_at" desc, "id" desc);
create index "enrollments_subject_idx" on "better_supabase"."enrollments" ("tenant_id", "subject_type", "subject_id");
create index "enrollments_user_idx" on "better_supabase"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
create table "better_supabase"."enrollment_steps" (
  "enrollment_id" uuid not null references "better_supabase"."enrollments" ("id") on delete cascade,
  "tenant_id" uuid,
  "step" text not null,
  "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "assignee_id" uuid references auth.users (id) on delete set null,
  "due_at" timestamptz,
  "completed_by" uuid,
  "completed_at" timestamptz default now(),
  primary key ("enrollment_id", "step")
);
create index "enrollment_steps_assignee_idx" on "better_supabase"."enrollment_steps" ("assignee_id", "due_at");
create index "enrollment_steps_due_idx" on "better_supabase"."enrollment_steps" ("tenant_id", "due_at") where "completed_at" is null;

alter table "better_supabase"."enrollment_programs" enable row level security;
revoke all on "better_supabase"."enrollment_programs" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_programs" to authenticated;
grant all on "better_supabase"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_read on "better_supabase"."enrollment_programs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollments" enable row level security;
revoke all on "better_supabase"."enrollments" from public, anon, authenticated;
grant select on "better_supabase"."enrollments" to authenticated;
grant all on "better_supabase"."enrollments" to service_role;
create policy bsb_enrollments_read on "better_supabase"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollment_steps" enable row level security;
revoke all on "better_supabase"."enrollment_steps" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_steps" to authenticated;
grant all on "better_supabase"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_read on "better_supabase"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "better_supabase"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."tenant_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "better_supabase"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "better_supabase"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "better_supabase"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
begin
  select * into v_row from "better_supabase"."enrollments" x
  where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "better_supabase"."enrollments" ("tenant_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "better_supabase"."enrollments" x
      where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "better_supabase"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "better_supabase"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "better_supabase"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_program "better_supabase"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."tenant_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = v_row."tenant_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "better_supabase"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "better_supabase"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "better_supabase"."enrollment_steps" as y ("enrollment_id", "tenant_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."tenant_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "better_supabase"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "better_supabase"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "better_supabase"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "better_supabase"."enrollment_steps" ("enrollment_id", "tenant_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."tenant_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "better_supabase"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "better_supabase"."enrollment_schedule"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  else
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "better_supabase"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "better_supabase"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "better_supabase"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
end;
$$;
revoke execute on function "better_supabase"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "better_supabase"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."enrollment_programs" x
    where x."id" = v_id and x."tenant_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "better_supabase"."enrollment_programs" ("tenant_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("tenant_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "better_supabase"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "better_supabase"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."enrollment_programs" x where x."tenant_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "better_supabase"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "better_supabase"."enrollments" x where x."tenant_id" = v_row."tenant_id" and x."program" = v_row."key";
  delete from "better_supabase"."enrollment_programs" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "better_supabase"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "better_supabase"."enrollments" x
  where x."tenant_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "better_supabase"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    v_id := v_row."id";
  else
    v_id := "better_supabase"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "better_supabase"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "better_supabase"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "better_supabase"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "better_supabase"."enrollments" x
  where x."tenant_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "better_supabase"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "better_supabase"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "better_supabase"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("better_supabase"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "better_supabase"."enrollments" x
      where x."tenant_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = list_enrollments.status)
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "better_supabase"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."get_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "better_supabase"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "better_supabase"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "better_supabase"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "better_supabase"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "better_supabase"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "better_supabase"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "better_supabase"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."pause_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."resume_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "better_supabase"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "better_supabase"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "better_supabase"."enrollment_schedule"(v_row."id");
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "better_supabase"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."tenant_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "better_supabase"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."tenant_id" = x."tenant_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "better_supabase"."enrollment_steps" y
      join "better_supabase"."enrollments" x on x."id" = y."enrollment_id"
      where y."tenant_id" = open_enrollment_steps.tenant and x."tenant_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = 'active'
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_programs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_programs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_programs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_programs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_steps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_steps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_steps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_steps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "enrollment_steps_tenant_idx" on "better_supabase"."enrollment_steps" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:ed21eb115e569cf798eaaf7a568b63a645ac83cf9f37378195040eedc76c9ad6
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."enrollment_programs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000),
  -- The subject types it enrolls; empty enrolls any.
  "subject_types" text[] not null default '{}',
  -- [{ id, title, description }], in order.
  "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array'),
  "enabled" boolean not null default true,
  "version" integer not null default 1,
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
create table "better_supabase"."enrollments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "program" text not null constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200),
  "program_version" integer,
  "subject_type" text not null constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid references auth.users (id) on delete cascade,
  -- The program's step ids when it enrolled or last changed.
  "steps" text[] not null default '{}',
  "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0),
  "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled')),
  "enrolled_by" uuid,
  "enrolled_at" timestamptz not null default now(),
  "starts_at" timestamptz,
  "ends_at" timestamptz,
  "completed_at" timestamptz,
  "cancelled_at" timestamptz,
  "paused_at" timestamptz,
  "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200),
  "updated_at" timestamptz not null default now(),
  constraint bsb_enrollments_check check (("subject_type" = 'user') = ("user_id" is not null)),
  constraint bsb_enrollments_check1 check ("user_id" is null or "subject_id" = "user_id"::text),
  unique nulls not distinct ("tenant_id", "program", "subject_type", "subject_id")
);
create index "enrollments_program_idx" on "better_supabase"."enrollments" ("tenant_id", "program", "status");
create index "enrollments_updated_idx" on "better_supabase"."enrollments" ("tenant_id", "updated_at" desc, "id" desc);
create index "enrollments_subject_idx" on "better_supabase"."enrollments" ("tenant_id", "subject_type", "subject_id");
create index "enrollments_user_idx" on "better_supabase"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
create table "better_supabase"."enrollment_steps" (
  "enrollment_id" uuid not null references "better_supabase"."enrollments" ("id") on delete cascade,
  "tenant_id" uuid,
  "step" text not null,
  "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "assignee_id" uuid references auth.users (id) on delete set null,
  "due_at" timestamptz,
  "completed_by" uuid,
  "completed_at" timestamptz default now(),
  primary key ("enrollment_id", "step")
);
create index "enrollment_steps_assignee_idx" on "better_supabase"."enrollment_steps" ("assignee_id", "due_at");
create index "enrollment_steps_due_idx" on "better_supabase"."enrollment_steps" ("tenant_id", "due_at") where "completed_at" is null;

alter table "better_supabase"."enrollment_programs" enable row level security;
revoke all on "better_supabase"."enrollment_programs" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_programs" to authenticated;
grant all on "better_supabase"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_read on "better_supabase"."enrollment_programs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollments" enable row level security;
revoke all on "better_supabase"."enrollments" from public, anon, authenticated;
grant select on "better_supabase"."enrollments" to authenticated;
grant all on "better_supabase"."enrollments" to service_role;
create policy bsb_enrollments_read on "better_supabase"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollment_steps" enable row level security;
revoke all on "better_supabase"."enrollment_steps" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_steps" to authenticated;
grant all on "better_supabase"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_read on "better_supabase"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "better_supabase"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."tenant_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "better_supabase"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "better_supabase"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "better_supabase"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
begin
  select * into v_row from "better_supabase"."enrollments" x
  where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "better_supabase"."enrollments" ("tenant_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "better_supabase"."enrollments" x
      where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "better_supabase"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "better_supabase"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "better_supabase"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_program "better_supabase"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."tenant_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = v_row."tenant_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "better_supabase"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "better_supabase"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "better_supabase"."enrollment_steps" as y ("enrollment_id", "tenant_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."tenant_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "better_supabase"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "better_supabase"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "better_supabase"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "better_supabase"."enrollment_steps" ("enrollment_id", "tenant_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."tenant_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "better_supabase"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "better_supabase"."enrollment_schedule"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.step_completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', enrollment_mark.step, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
    if v_was <> 'completed' and v_row."status" = 'completed' then
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.completed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.paused',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  if enrollment_pause.actor is not null and v_row."tenant_id" is not null then
    perform better_supabase.audit_event(
    event_type => 'enrollment.paused',
    category => 'data',
    target_type => 'enrollment',
    record_id => v_row."id"::text,
    target_label => v_row."program",
    summary => 'paused an enrollment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    actor_id => enrollment_pause.actor
  );
  end if;
  else
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.resumed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  if enrollment_pause.actor is not null and v_row."tenant_id" is not null then
    perform better_supabase.audit_event(
    event_type => 'enrollment.resumed',
    category => 'data',
    target_type => 'enrollment',
    record_id => v_row."id"::text,
    target_label => v_row."program",
    summary => 'resumed an enrollment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    actor_id => enrollment_pause.actor
  );
  end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "better_supabase"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps"), 'reason', enrollment_cancel.reason),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  if enrollment_cancel.actor is not null and v_row."tenant_id" is not null then
    perform better_supabase.audit_event(
    event_type => 'enrollment.cancelled',
    category => 'data',
    target_type => 'enrollment',
    record_id => v_row."id"::text,
    target_label => v_row."program",
    summary => 'cancelled an enrollment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps"), 'reason', enrollment_cancel.reason),
    actor_id => enrollment_cancel.actor
  );
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "better_supabase"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "better_supabase"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
end;
$$;
revoke execute on function "better_supabase"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "better_supabase"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."enrollment_programs" x
    where x."id" = v_id and x."tenant_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "better_supabase"."enrollment_programs" ("tenant_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("tenant_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "better_supabase"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    perform "better_supabase".emit_event(
    'enrollment_program.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'enrollment-programs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  perform better_supabase.audit_event(
    event_type => 'enrollment_program.created',
    category => 'data',
    target_type => 'enrollment_program',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created an enrollment program',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  else
    perform "better_supabase".emit_event(
    'enrollment_program.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'enrollment-programs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  perform better_supabase.audit_event(
    event_type => 'enrollment_program.updated',
    category => 'data',
    target_type => 'enrollment_program',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated an enrollment program',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "better_supabase"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."enrollment_programs" x where x."tenant_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'enrollment_program.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'enrollment-programs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  perform better_supabase.audit_event(
    event_type => 'enrollment_program.archived',
    category => 'data',
    target_type => 'enrollment_program',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'archived an enrollment program',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'enrollment_program.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'enrollment-programs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  perform better_supabase.audit_event(
    event_type => 'enrollment_program.restored',
    category => 'data',
    target_type => 'enrollment_program',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'restored an enrollment program',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "better_supabase"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "better_supabase"."enrollments" x where x."tenant_id" = v_row."tenant_id" and x."program" = v_row."key";
  delete from "better_supabase"."enrollment_programs" x where x."id" = v_row."id";
  perform "better_supabase".emit_event(
    'enrollment_program.purged',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'enrollment-programs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  perform better_supabase.audit_event(
    event_type => 'enrollment_program.purged',
    category => 'data',
    target_type => 'enrollment_program',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'purged an enrollment program',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "better_supabase"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "better_supabase"."enrollments" x
  where x."tenant_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "better_supabase"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps")),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
    v_id := v_row."id";
  else
    v_id := "better_supabase"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "better_supabase"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "better_supabase"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "better_supabase"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "better_supabase"."enrollments" x
  where x."tenant_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "better_supabase"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "better_supabase"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "better_supabase"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("better_supabase"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "better_supabase"."enrollments" x
      where x."tenant_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = list_enrollments.status)
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "better_supabase"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."get_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "better_supabase"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "better_supabase"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "better_supabase"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "better_supabase"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "better_supabase"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "better_supabase"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "better_supabase"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps"), 'reason', null::text),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.paused',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps"), 'reason', null::text),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."pause_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."tenant_id" is not null then
    perform "better_supabase".emit_event(
    'enrollment.resumed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'program', v_row."program", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'step', null::text, 'completedSteps', v_row."completed_steps", 'totalSteps', cardinality(v_row."steps"), 'reason', null::text),
    'enrollments/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/enrollments'
  );
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."resume_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "better_supabase"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "better_supabase"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "better_supabase"."enrollment_schedule"(v_row."id");
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "better_supabase"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."tenant_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "better_supabase"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."tenant_id" = x."tenant_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "better_supabase"."enrollment_steps" y
      join "better_supabase"."enrollments" x on x."id" = y."enrollment_id"
      where y."tenant_id" = open_enrollment_steps.tenant and x."tenant_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = 'active'
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_programs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_programs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_programs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_programs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_steps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_steps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_steps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_steps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "enrollment_steps_tenant_idx" on "better_supabase"."enrollment_steps" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.enrollment_programs deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"enrollment_program","event_prefix":"enrollment_program","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.enrollments deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"enrollment","event_prefix":"enrollment"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:80ee5285934e82f9d47234a5844d8e4c6e695263796a3d3bcf57dc782a6084d2
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create table "app_private"."enrollment_programs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000),
  -- The subject types it enrolls; empty enrolls any.
  "subject_types" text[] not null default '{}',
  -- [{ id, title, description }], in order.
  "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array'),
  "enabled" boolean not null default true,
  "version" integer not null default 1,
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
create table "app_private"."enrollments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "program" text not null constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200),
  "program_version" integer,
  "subject_type" text not null constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid references auth.users (id) on delete cascade,
  -- The program's step ids when it enrolled or last changed.
  "steps" text[] not null default '{}',
  "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0),
  "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled')),
  "enrolled_by" uuid,
  "enrolled_at" timestamptz not null default now(),
  "starts_at" timestamptz,
  "ends_at" timestamptz,
  "completed_at" timestamptz,
  "cancelled_at" timestamptz,
  "paused_at" timestamptz,
  "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200),
  "updated_at" timestamptz not null default now(),
  constraint bsb_enrollments_check check (("subject_type" = 'user') = ("user_id" is not null)),
  constraint bsb_enrollments_check1 check ("user_id" is null or "subject_id" = "user_id"::text),
  unique nulls not distinct ("tenant_id", "program", "subject_type", "subject_id")
);
create index "enrollments_program_idx" on "app_private"."enrollments" ("tenant_id", "program", "status");
create index "enrollments_updated_idx" on "app_private"."enrollments" ("tenant_id", "updated_at" desc, "id" desc);
create index "enrollments_subject_idx" on "app_private"."enrollments" ("tenant_id", "subject_type", "subject_id");
create index "enrollments_user_idx" on "app_private"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
create table "app_private"."enrollment_steps" (
  "enrollment_id" uuid not null references "app_private"."enrollments" ("id") on delete cascade,
  "tenant_id" uuid,
  "step" text not null,
  "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "assignee_id" uuid references auth.users (id) on delete set null,
  "due_at" timestamptz,
  "completed_by" uuid,
  "completed_at" timestamptz default now(),
  primary key ("enrollment_id", "step")
);
create index "enrollment_steps_assignee_idx" on "app_private"."enrollment_steps" ("assignee_id", "due_at");
create index "enrollment_steps_due_idx" on "app_private"."enrollment_steps" ("tenant_id", "due_at") where "completed_at" is null;

alter table "app_private"."enrollment_programs" enable row level security;
revoke all on "app_private"."enrollment_programs" from public, anon, authenticated;
grant select on "app_private"."enrollment_programs" to authenticated;
grant all on "app_private"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_read on "app_private"."enrollment_programs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "app_private"."enrollments" enable row level security;
revoke all on "app_private"."enrollments" from public, anon, authenticated;
grant select on "app_private"."enrollments" to authenticated;
grant all on "app_private"."enrollments" to service_role;
create policy bsb_enrollments_read on "app_private"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "app_private"."enrollment_steps" enable row level security;
revoke all on "app_private"."enrollment_steps" from public, anon, authenticated;
grant select on "app_private"."enrollment_steps" to authenticated;
grant all on "app_private"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_read on "app_private"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "app_private"."enrollments" x where x."id" = "app_private"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "app_private"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."tenant_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "app_private"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "app_private"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "app_private"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "app_private"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
  v_was text;
begin
  select * into v_row from "app_private"."enrollments" x
  where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "app_private"."enrollments" ("tenant_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "app_private"."enrollments" x
      where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "app_private"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "app_private"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "app_private"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "app_private"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
  v_program "app_private"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."tenant_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "app_private"."enrollment_programs" x
  where x."tenant_id" = v_row."tenant_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "app_private"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "app_private"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "app_private"."enrollment_steps" as y ("enrollment_id", "tenant_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."tenant_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "app_private"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "app_private"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "app_private"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "app_private"."enrollment_steps" ("enrollment_id", "tenant_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."tenant_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "app_private"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "app_private"."enrollment_schedule"(v_row."id");
  end if;
  update "app_private"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "app_private"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "app_private"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  else
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "app_private"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "app_private"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "app_private"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return true;
end;
$$;
revoke execute on function "app_private"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "app_private"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "app_private"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "app_private"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
end;
$$;
revoke execute on function "app_private"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "app_private"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "app_private"."enrollment_programs";
  v_row "app_private"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "app_private"."enrollment_programs" x
    where x."id" = v_id and x."tenant_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "app_private"."enrollment_programs" ("tenant_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("tenant_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "app_private"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "app_private"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "app_private"."enrollment_programs" x where x."tenant_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "app_private"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "app_private"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "app_private"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "app_private"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "app_private"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "app_private"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "app_private"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "app_private"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "app_private"."enrollments" x where x."tenant_id" = v_row."tenant_id" and x."program" = v_row."key";
  delete from "app_private"."enrollment_programs" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "app_private"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "app_private"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "app_private"."enrollment_programs";
  v_row "app_private"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "app_private"."enrollment_programs" x
  where x."tenant_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "app_private"."enrollments" x
  where x."tenant_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "app_private"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "app_private"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "app_private"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    v_id := v_row."id";
  else
    v_id := "app_private"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "app_private"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "app_private"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "app_private"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "app_private"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "app_private"."enrollments" x
  where x."tenant_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "app_private"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "app_private"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "app_private"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("app_private"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "app_private"."enrollments" x
      where x."tenant_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = list_enrollments.status)
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "app_private"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "app_private"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."get_enrollment"(uuid) from public, anon;
grant execute on function "app_private"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "app_private"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "app_private"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "app_private"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollments";
begin
  select * into v_row from "app_private"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "app_private"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "app_private"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "app_private"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "app_private"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "app_private"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "app_private"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "app_private"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "app_private"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "app_private"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "app_private"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "app_private"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "app_private"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "app_private"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "app_private"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "app_private"."enrollment_json"(v_row."id");
  end if;
  update "app_private"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."pause_enrollment"(uuid) from public, anon;
grant execute on function "app_private"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "app_private"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "app_private"."enrollment_json"(v_row."id");
  end if;
  update "app_private"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."resume_enrollment"(uuid) from public, anon;
grant execute on function "app_private"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "app_private"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "app_private"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "app_private"."enrollment_schedule"(v_row."id");
  return "app_private"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "app_private"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "app_private"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."tenant_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "app_private"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."tenant_id" = x."tenant_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "app_private"."enrollment_steps" y
      join "app_private"."enrollments" x on x."id" = y."enrollment_id"
      where y."tenant_id" = open_enrollment_steps.tenant and x."tenant_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = 'active'
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "app_private"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."enrollment_programs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."enrollment_programs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."enrollment_programs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."enrollment_programs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."enrollments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."enrollments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."enrollments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."enrollments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."enrollment_steps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."enrollments" x where x."id" = "app_private"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."enrollment_steps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."enrollment_steps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."enrollment_steps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "enrollment_steps_tenant_idx" on "app_private"."enrollment_steps" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:ef9df69d217328c1fa9c5cc1ebf4a2da967b876e53351748cc636b49a2494aa4
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."enrollment_programs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "key" text not null constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000),
  -- The subject types it enrolls; empty enrolls any.
  "subject_types" text[] not null default '{}',
  -- [{ id, title, description }], in order.
  "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array'),
  "enabled" boolean not null default true,
  "version" integer not null default 1,
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
create table "better_supabase"."enrollments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "program" text not null constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200),
  "program_version" integer,
  "subject_type" text not null constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid references auth.users (id) on delete cascade,
  -- The program's step ids when it enrolled or last changed.
  "steps" text[] not null default '{}',
  "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0),
  "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled')),
  "enrolled_by" uuid,
  "enrolled_at" timestamptz not null default now(),
  "starts_at" timestamptz,
  "ends_at" timestamptz,
  "completed_at" timestamptz,
  "cancelled_at" timestamptz,
  "paused_at" timestamptz,
  "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200),
  "updated_at" timestamptz not null default now(),
  constraint bsb_enrollments_check check (("subject_type" = 'user') = ("user_id" is not null)),
  constraint bsb_enrollments_check1 check ("user_id" is null or "subject_id" = "user_id"::text),
  unique nulls not distinct ("tenant_id", "program", "subject_type", "subject_id")
);
create index "enrollments_program_idx" on "better_supabase"."enrollments" ("tenant_id", "program", "status");
create index "enrollments_updated_idx" on "better_supabase"."enrollments" ("tenant_id", "updated_at" desc, "id" desc);
create index "enrollments_subject_idx" on "better_supabase"."enrollments" ("tenant_id", "subject_type", "subject_id");
create index "enrollments_user_idx" on "better_supabase"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
create table "better_supabase"."enrollment_steps" (
  "enrollment_id" uuid not null references "better_supabase"."enrollments" ("id") on delete cascade,
  "tenant_id" uuid,
  "step" text not null,
  "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "assignee_id" uuid references auth.users (id) on delete set null,
  "due_at" timestamptz,
  "completed_by" uuid,
  "completed_at" timestamptz default now(),
  primary key ("enrollment_id", "step")
);
create index "enrollment_steps_assignee_idx" on "better_supabase"."enrollment_steps" ("assignee_id", "due_at");
create index "enrollment_steps_due_idx" on "better_supabase"."enrollment_steps" ("tenant_id", "due_at") where "completed_at" is null;

alter table "better_supabase"."enrollment_programs" enable row level security;
revoke all on "better_supabase"."enrollment_programs" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_programs" to authenticated;
grant all on "better_supabase"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_read on "better_supabase"."enrollment_programs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollments" enable row level security;
revoke all on "better_supabase"."enrollments" from public, anon, authenticated;
grant select on "better_supabase"."enrollments" to authenticated;
grant all on "better_supabase"."enrollments" to service_role;
create policy bsb_enrollments_read on "better_supabase"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollment_steps" enable row level security;
revoke all on "better_supabase"."enrollment_steps" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_steps" to authenticated;
grant all on "better_supabase"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_read on "better_supabase"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "better_supabase"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."tenant_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "better_supabase"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "better_supabase"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "better_supabase"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
begin
  select * into v_row from "better_supabase"."enrollments" x
  where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "better_supabase"."enrollments" ("tenant_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "better_supabase"."enrollments" x
      where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "better_supabase"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "better_supabase"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "better_supabase"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_program "better_supabase"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."tenant_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = v_row."tenant_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "better_supabase"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "better_supabase"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "better_supabase"."enrollment_steps" as y ("enrollment_id", "tenant_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."tenant_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "better_supabase"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "better_supabase"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "better_supabase"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "better_supabase"."enrollment_steps" ("enrollment_id", "tenant_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."tenant_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "better_supabase"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "better_supabase"."enrollment_schedule"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  else
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "better_supabase"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "better_supabase"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "better_supabase"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
end;
$$;
revoke execute on function "better_supabase"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "better_supabase"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."enrollment_programs" x
    where x."id" = v_id and x."tenant_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "better_supabase"."enrollment_programs" ("tenant_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("tenant_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "better_supabase"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "better_supabase"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."enrollment_programs" x where x."tenant_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "better_supabase"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "better_supabase"."enrollments" x where x."tenant_id" = v_row."tenant_id" and x."program" = v_row."key";
  delete from "better_supabase"."enrollment_programs" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "better_supabase"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "better_supabase"."enrollments" x
  where x."tenant_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "better_supabase"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    v_id := v_row."id";
  else
    v_id := "better_supabase"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "better_supabase"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "better_supabase"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "better_supabase"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "better_supabase"."enrollments" x
  where x."tenant_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "better_supabase"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "better_supabase"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "better_supabase"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("better_supabase"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "better_supabase"."enrollments" x
      where x."tenant_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = list_enrollments.status)
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "better_supabase"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."get_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "better_supabase"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "better_supabase"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "better_supabase"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "better_supabase"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "better_supabase"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "better_supabase"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "better_supabase"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."pause_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."resume_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "better_supabase"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "better_supabase"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "better_supabase"."enrollment_schedule"(v_row."id");
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "better_supabase"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."tenant_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "better_supabase"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."tenant_id" = x."tenant_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "better_supabase"."enrollment_steps" y
      join "better_supabase"."enrollments" x on x."id" = y."enrollment_id"
      where y."tenant_id" = open_enrollment_steps.tenant and x."tenant_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = 'active'
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_programs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_programs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_programs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_programs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_steps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_steps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_steps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_steps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "enrollment_steps_tenant_idx" on "better_supabase"."enrollment_steps" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.enrollments.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_enrollment_program"($1, $2) $$;
revoke execute on function "api"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."enrollment_programs"($1, $2) $$;
revoke execute on function "api"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "api"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."archive_enrollment_program"(program_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_enrollment_program"($1) $$;
revoke execute on function "api"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "api"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "api"."restore_enrollment_program"(program_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_enrollment_program"($1) $$;
revoke execute on function "api"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "api"."restore_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "api"."purge_enrollment_program"(program_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_enrollment_program"($1) $$;
revoke execute on function "api"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "api"."purge_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "api"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."enroll"($1, $2, $3, $4) $$;
revoke execute on function "api"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "api"."enroll"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."enrollment"($1, $2, $3, $4) $$;
revoke execute on function "api"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "api"."enrollment"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_enrollments"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "api"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

create or replace function "api"."get_enrollment"(enrollment_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_enrollment"($1) $$;
revoke execute on function "api"."get_enrollment"(uuid) from public, anon;
grant execute on function "api"."get_enrollment"(uuid) to authenticated, service_role;

create or replace function "api"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_enrollments"($1, $2) $$;
revoke execute on function "api"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_enrollment_step"($1, $2) $$;
revoke execute on function "api"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "api"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "api"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reset_enrollment_step"($1, $2) $$;
revoke execute on function "api"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "api"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "api"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_enrollment"($1) $$;
revoke execute on function "api"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "api"."cancel_enrollment"(uuid) to authenticated, service_role;

create or replace function "api"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."pause_enrollment"($1) $$;
revoke execute on function "api"."pause_enrollment"(uuid) from public, anon;
grant execute on function "api"."pause_enrollment"(uuid) to authenticated, service_role;

create or replace function "api"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."resume_enrollment"($1) $$;
revoke execute on function "api"."resume_enrollment"(uuid) from public, anon;
grant execute on function "api"."resume_enrollment"(uuid) to authenticated, service_role;

create or replace function "api"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_enrollment_dates"($1, $2) $$;
revoke execute on function "api"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "api"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."open_enrollment_steps"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "api"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:04ea8acdddb7dc534b2d68206f42ce9d4115ebf17ba04af67c7ead55f6da0680
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- better_supabase.enrollment_programs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."enrollment_programs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."enrollment_programs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."enrollment_programs" add column if not exists "key" text constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."enrollment_programs" add column if not exists "name" text constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."enrollment_programs" add column if not exists "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000);
alter table "better_supabase"."enrollment_programs" add column if not exists "subject_types" text[] not null default '{}';
alter table "better_supabase"."enrollment_programs" add column if not exists "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array');
alter table "better_supabase"."enrollment_programs" add column if not exists "enabled" boolean not null default true;
alter table "better_supabase"."enrollment_programs" add column if not exists "version" integer not null default 1;
alter table "better_supabase"."enrollment_programs" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."enrollment_programs" add column if not exists "created_by" uuid;
alter table "better_supabase"."enrollment_programs" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."enrollment_programs" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "enrollment_programs_id_idx" on "better_supabase"."enrollment_programs" ("id");
create unique index if not exists "bsb_enrollment_programs_key_key" on "better_supabase"."enrollment_programs" ("tenant_id", "key");

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
-- better_supabase.enrollments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."enrollments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."enrollments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."enrollments" add column if not exists "program" text constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200);
alter table "better_supabase"."enrollments" add column if not exists "program_version" integer;
alter table "better_supabase"."enrollments" add column if not exists "subject_type" text constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."enrollments" add column if not exists "subject_id" text constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."enrollments" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."enrollments" add column if not exists "steps" text[] not null default '{}';
alter table "better_supabase"."enrollments" add column if not exists "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0);
alter table "better_supabase"."enrollments" add column if not exists "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled'));
alter table "better_supabase"."enrollments" add column if not exists "enrolled_by" uuid;
alter table "better_supabase"."enrollments" add column if not exists "enrolled_at" timestamptz not null default now();
alter table "better_supabase"."enrollments" add column if not exists "starts_at" timestamptz;
alter table "better_supabase"."enrollments" add column if not exists "ends_at" timestamptz;
alter table "better_supabase"."enrollments" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."enrollments" add column if not exists "cancelled_at" timestamptz;
alter table "better_supabase"."enrollments" add column if not exists "paused_at" timestamptz;
alter table "better_supabase"."enrollments" add column if not exists "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200);
alter table "better_supabase"."enrollments" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "enrollments_id_idx" on "better_supabase"."enrollments" ("id");
create unique index if not exists "bsb_enrollments_subject_key" on "better_supabase"."enrollments" ("tenant_id", "program", "subject_type", "subject_id") nulls not distinct;
create index if not exists "enrollments_program_idx" on "better_supabase"."enrollments" ("tenant_id", "program", "status");
create index if not exists "enrollments_updated_idx" on "better_supabase"."enrollments" ("tenant_id", "updated_at" desc, "id" desc);
create index if not exists "enrollments_subject_idx" on "better_supabase"."enrollments" ("tenant_id", "subject_type", "subject_id");
create index if not exists "enrollments_user_idx" on "better_supabase"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
-- better_supabase.enrollment_steps is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."enrollment_steps" add column if not exists "enrollment_id" uuid references "better_supabase"."enrollments" ("id") on delete cascade;
alter table "better_supabase"."enrollment_steps" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."enrollment_steps" add column if not exists "step" text;
alter table "better_supabase"."enrollment_steps" add column if not exists "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."enrollment_steps" add column if not exists "assignee_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."enrollment_steps" add column if not exists "due_at" timestamptz;
alter table "better_supabase"."enrollment_steps" add column if not exists "completed_by" uuid;
alter table "better_supabase"."enrollment_steps" add column if not exists "completed_at" timestamptz default now();
create unique index if not exists "bsb_enrollment_steps_step_key" on "better_supabase"."enrollment_steps" ("enrollment_id", "step");
create index if not exists "enrollment_steps_assignee_idx" on "better_supabase"."enrollment_steps" ("assignee_id", "due_at");
create index if not exists "enrollment_steps_due_idx" on "better_supabase"."enrollment_steps" ("tenant_id", "due_at") where "completed_at" is null;

alter table "better_supabase"."enrollment_programs" enable row level security;
grant select on "better_supabase"."enrollment_programs" to authenticated;
grant all on "better_supabase"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_select on "better_supabase"."enrollment_programs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollments" enable row level security;
grant select on "better_supabase"."enrollments" to authenticated;
grant all on "better_supabase"."enrollments" to service_role;
create policy bsb_enrollments_select on "better_supabase"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollment_steps" enable row level security;
grant select on "better_supabase"."enrollment_steps" to authenticated;
grant all on "better_supabase"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_select on "better_supabase"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "better_supabase"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."tenant_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "better_supabase"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "better_supabase"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "better_supabase"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
begin
  select * into v_row from "better_supabase"."enrollments" x
  where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "better_supabase"."enrollments" ("tenant_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "better_supabase"."enrollments" x
      where (x."tenant_id" = enrollment_ensure.tenant or (x."tenant_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "better_supabase"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = better_supabase.as_column_type(case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end, (null::"better_supabase"."enrollments")."status"),
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "better_supabase"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "better_supabase"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_program "better_supabase"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."tenant_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = v_row."tenant_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "better_supabase"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "better_supabase"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "better_supabase"."enrollment_steps" as y ("enrollment_id", "tenant_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."tenant_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "better_supabase"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "better_supabase"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "better_supabase"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "better_supabase"."enrollment_steps" ("enrollment_id", "tenant_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."tenant_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "better_supabase"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "better_supabase"."enrollment_schedule"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = better_supabase.as_column_type(case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end, (null::"better_supabase"."enrollments")."status"),
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  else
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "better_supabase"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "better_supabase"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "better_supabase"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
end;
$$;
revoke execute on function "better_supabase"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "better_supabase"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."enrollment_programs" x
    where x."id" = v_id and x."tenant_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "better_supabase"."enrollment_programs" ("tenant_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("tenant_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "better_supabase"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "better_supabase"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."enrollment_programs" x where x."tenant_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "better_supabase"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "better_supabase"."enrollments" x where x."tenant_id" = v_row."tenant_id" and x."program" = v_row."key";
  delete from "better_supabase"."enrollment_programs" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "better_supabase"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."tenant_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "better_supabase"."enrollments" x
  where x."tenant_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "better_supabase"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = better_supabase.as_column_type(case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end, (null::"better_supabase"."enrollments")."status"),
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    v_id := v_row."id";
  else
    v_id := "better_supabase"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "better_supabase"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "better_supabase"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "better_supabase"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "better_supabase"."enrollments" x
  where x."tenant_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "better_supabase"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "better_supabase"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "better_supabase"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("better_supabase"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "better_supabase"."enrollments" x
      where x."tenant_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = better_supabase.as_column_type(list_enrollments.status, (null::"better_supabase"."enrollments")."status"))
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "better_supabase"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."get_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."tenant_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "better_supabase"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "better_supabase"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "better_supabase"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "better_supabase"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "better_supabase"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "better_supabase"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "better_supabase"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."pause_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."resume_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "better_supabase"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "better_supabase"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "better_supabase"."enrollment_schedule"(v_row."id");
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "better_supabase"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."tenant_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "better_supabase"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."tenant_id" = x."tenant_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "better_supabase"."enrollment_steps" y
      join "better_supabase"."enrollments" x on x."id" = y."enrollment_id"
      where y."tenant_id" = open_enrollment_steps.tenant and x."tenant_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = better_supabase.as_column_type('active', (null::"better_supabase"."enrollments")."status")
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_programs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_programs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_programs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_programs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_steps" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_steps" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_steps" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_steps" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "enrollment_steps_tenant_idx" on "better_supabase"."enrollment_steps" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block enrollments@1 managed
-- @bsb-hash sha256:996cb3f82f78a2450fbcac9c77e6c86b540593f31f94a17e04a17c23695c5493
-- Programs of steps per organization, and enrollments of a party, a member or any subject in them with step progress and completion. Onboarding checklists run on it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."enrollment_programs" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "key" text not null constraint bsb_enrollment_programs_key_check check ("key" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "name" text not null constraint bsb_enrollment_programs_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_enrollment_programs_description_check check ("description" is null or length("description") <= 2000),
  -- The subject types it enrolls; empty enrolls any.
  "subject_types" text[] not null default '{}',
  -- [{ id, title, description }], in order.
  "steps" jsonb not null default '[]'::jsonb constraint bsb_enrollment_programs_steps_check check (jsonb_typeof("steps") = 'array'),
  "enabled" boolean not null default true,
  "version" integer not null default 1,
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "key")
);

-- One per program and subject. A user's own onboarding checklist has no
-- tenant; user_id is set for user subjects so the row goes with the user.
create table "better_supabase"."enrollments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "program" text not null constraint bsb_enrollments_program_check check (length("program") >= 1 and length("program") <= 200),
  "program_version" integer,
  "subject_type" text not null constraint bsb_enrollments_subject_type_check check ("subject_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "subject_id" text not null constraint bsb_enrollments_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200),
  "user_id" uuid references auth.users (id) on delete cascade,
  -- The program's step ids when it enrolled or last changed.
  "steps" text[] not null default '{}',
  "completed_steps" integer not null default 0 constraint bsb_enrollments_completed_steps_check check ("completed_steps" >= 0),
  "status" text not null default 'active' constraint bsb_enrollments_status_check check ("status" in ('active', 'completed', 'cancelled')),
  "enrolled_by" uuid,
  "enrolled_at" timestamptz not null default now(),
  "starts_at" timestamptz,
  "ends_at" timestamptz,
  "completed_at" timestamptz,
  "cancelled_at" timestamptz,
  "paused_at" timestamptz,
  "cancel_reason" text constraint bsb_enrollments_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") >= 1 and length("cancel_reason") <= 200),
  "updated_at" timestamptz not null default now(),
  constraint bsb_enrollments_check check (("subject_type" = 'user') = ("user_id" is not null)),
  constraint bsb_enrollments_check1 check ("user_id" is null or "subject_id" = "user_id"::text),
  unique nulls not distinct ("org_id", "program", "subject_type", "subject_id")
);
create index "enrollments_program_idx" on "better_supabase"."enrollments" ("org_id", "program", "status");
create index "enrollments_updated_idx" on "better_supabase"."enrollments" ("org_id", "updated_at" desc, "id" desc);
create index "enrollments_subject_idx" on "better_supabase"."enrollments" ("org_id", "subject_type", "subject_id");
create index "enrollments_user_idx" on "better_supabase"."enrollments" ("user_id");

-- A completed step, or an open one whose program step has an assignee or a
-- due date (completed_at is null until it is done).
create table "better_supabase"."enrollment_steps" (
  "enrollment_id" uuid not null references "better_supabase"."enrollments" ("id") on delete cascade,
  "org_id" uuid,
  "step" text not null,
  "assignee_role" text constraint bsb_enrollment_steps_assignee_role_check check ("assignee_role" is null or "assignee_role" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "assignee_id" uuid references auth.users (id) on delete set null,
  "due_at" timestamptz,
  "completed_by" uuid,
  "completed_at" timestamptz default now(),
  primary key ("enrollment_id", "step")
);
create index "enrollment_steps_assignee_idx" on "better_supabase"."enrollment_steps" ("assignee_id", "due_at");
create index "enrollment_steps_due_idx" on "better_supabase"."enrollment_steps" ("org_id", "due_at") where "completed_at" is null;

alter table "better_supabase"."enrollment_programs" enable row level security;
revoke all on "better_supabase"."enrollment_programs" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_programs" to authenticated;
grant all on "better_supabase"."enrollment_programs" to service_role;
create policy bsb_enrollment_programs_read on "better_supabase"."enrollment_programs"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollments" enable row level security;
revoke all on "better_supabase"."enrollments" from public, anon, authenticated;
grant select on "better_supabase"."enrollments" to authenticated;
grant all on "better_supabase"."enrollments" to service_role;
create policy bsb_enrollments_read on "better_supabase"."enrollments"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))));
alter table "better_supabase"."enrollment_steps" enable row level security;
revoke all on "better_supabase"."enrollment_steps" from public, anon, authenticated;
grant select on "better_supabase"."enrollment_steps" to authenticated;
grant all on "better_supabase"."enrollment_steps" to service_role;
create policy bsb_enrollment_steps_read on "better_supabase"."enrollment_steps"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"));

-- An enrollment with its steps and the completed ones, oldest first.
create or replace function "better_supabase"."enrollment_json"(enrollment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id", 'organizationId', x."org_id", 'program', x."program", 'programVersion', x."program_version",
    'subjectType', x."subject_type", 'subjectId', x."subject_id", 'status', x."status",
    'steps', to_jsonb(x."steps"), 'completedSteps', x."completed_steps", 'totalSteps', cardinality(x."steps"),
    'enrolledBy', x."enrolled_by", 'enrolledAt', x."enrolled_at", 'completedAt', x."completed_at",
    'cancelledAt', x."cancelled_at", 'pausedAt', x."paused_at", 'cancelReason', x."cancel_reason",
    'updatedAt', x."updated_at",
    'progress', coalesce((
      select jsonb_agg(jsonb_build_object('step', y."step", 'completedAt', y."completed_at", 'completedBy', y."completed_by") order by y."completed_at", array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."completed_at" is not null
    ), '[]'::jsonb),
    'startsAt', x."starts_at", 'endsAt', x."ends_at",
    'schedule', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('step', y."step", 'assignee', case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end, 'dueAt', y."due_at", 'completedAt', y."completed_at")) order by array_position(x."steps", y."step"), y."step")
      from "better_supabase"."enrollment_steps" y
      where y."enrollment_id" = x."id"
        and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null)
    ), '[]'::jsonb)
  )
  from "better_supabase"."enrollments" x
  where x."id" = enrollment_json.enrollment_id
$$;
revoke execute on function "better_supabase"."enrollment_json"(uuid) from public, anon, authenticated;

-- The enrollment of a subject in a program, created when missing. steps are
-- the program's step ids; when they changed, the enrollment takes them and
-- recounts. For this module and modules that drive their own programs, such
-- as onboarding (program keys with a colon).
create or replace function "better_supabase"."enrollment_ensure"(tenant uuid, program text, program_version integer, steps text[], subject_type text, subject_id text, actor uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
begin
  select * into v_row from "better_supabase"."enrollments" x
  where (x."org_id" = enrollment_ensure.tenant or (x."org_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
    and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id
  for update;
  if v_row."id" is null then
    insert into "better_supabase"."enrollments" ("org_id", "program", "program_version", "subject_type", "subject_id", "user_id", "steps", "enrolled_by")
    values (enrollment_ensure.tenant, enrollment_ensure.program, enrollment_ensure.program_version, enrollment_ensure.subject_type, enrollment_ensure.subject_id, case when enrollment_ensure.subject_type = 'user' then enrollment_ensure.subject_id::uuid end, enrollment_ensure.steps, enrollment_ensure.actor)
    on conflict do nothing
    returning * into v_row;
    if v_row."id" is null then
      select * into v_row from "better_supabase"."enrollments" x
      where (x."org_id" = enrollment_ensure.tenant or (x."org_id" is null and enrollment_ensure.tenant is null)) and x."program" = enrollment_ensure.program
        and x."subject_type" = enrollment_ensure.subject_type and x."subject_id" = enrollment_ensure.subject_id;
      return v_row."id";
    end if;
    return v_row."id";
  end if;
  if v_row."steps" is distinct from enrollment_ensure.steps or v_row."program_version" is distinct from enrollment_ensure.program_version then
    v_was := v_row."status";
    update "better_supabase"."enrollments" x set "steps" = enrollment_ensure.steps, "program_version" = enrollment_ensure.program_version
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    -- Removing the steps that were left can complete the enrollment.
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return v_row."id";
end;
$$;
revoke execute on function "better_supabase"."enrollment_ensure"(uuid, text, integer, text[], text, text, uuid) from public, anon, authenticated;

-- Renders the open step rows of an enrollment from its program: one per step
-- of the enrollment that has an assignee or a due date, due its days after
-- the enrollment's start (or enrolled_at) or its end. A due date from the end
-- stays null until the enrollment has one. Completed rows keep their
-- completion; open rows of steps without a schedule go. Module programs
-- (keys with a colon) are not in the programs table, so their module keeps
-- their open rows.
create or replace function "better_supabase"."enrollment_schedule"(target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_program "better_supabase"."enrollment_programs";
  v_plan jsonb;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_schedule.target;
  if v_row."id" is null or v_row."org_id" is null or position(':' in v_row."program") > 0 then
    return;
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."org_id" = v_row."org_id" and x."key" = v_row."program";
  v_plan := coalesce((
    select jsonb_agg(jsonb_build_object(
      'step', t.value ->> 'id',
      'role', t.value -> 'assignee' ->> 'role',
      'userId', t.value -> 'assignee' ->> 'userId',
      'dueAt', case t.value -> 'due' ->> 'from'
        when 'start' then coalesce(v_row."starts_at", v_row."enrolled_at") + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
        when 'end' then v_row."ends_at" + make_interval(days => (t.value -> 'due' ->> 'days')::integer)
      end
    ))
    from jsonb_array_elements(coalesce(v_program."steps", '[]'::jsonb)) as t(value)
    where t.value ->> 'id' = any(v_row."steps")
      and (jsonb_typeof(t.value -> 'assignee') = 'object' or jsonb_typeof(t.value -> 'due') = 'object')
  ), '[]'::jsonb);
  delete from "better_supabase"."enrollment_steps" y
  where y."enrollment_id" = v_row."id" and y."completed_at" is null and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step");
  update "better_supabase"."enrollment_steps" y
  set "assignee_role" = null, "assignee_id" = null, "due_at" = null
  where y."enrollment_id" = v_row."id" and not exists (select 1 from jsonb_array_elements(v_plan) as z(value) where z.value ->> 'step' = y."step")
    and (y."assignee_role" is not null or y."assignee_id" is not null or y."due_at" is not null);
  insert into "better_supabase"."enrollment_steps" as y ("enrollment_id", "org_id", "step", "assignee_role", "assignee_id", "due_at", "completed_by", "completed_at")
  select v_row."id", v_row."org_id", z.value ->> 'step', z.value ->> 'role', (z.value ->> 'userId')::uuid, (z.value ->> 'dueAt')::timestamptz, null, null
  from jsonb_array_elements(v_plan) as z(value)
  on conflict ("enrollment_id", "step") do update
  set "assignee_role" = excluded."assignee_role", "assignee_id" = excluded."assignee_id", "due_at" = excluded."due_at";
end;
$$;
revoke execute on function "better_supabase"."enrollment_schedule"(uuid) from public, anon, authenticated;

-- Marks a step done or not done without a permission check; false when it
-- already was. Emits enrollment.step_completed and enrollment.completed for
-- enrollments in an organization.
create or replace function "better_supabase"."enrollment_mark"(enrollment_id uuid, step text, done boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_was text;
  v_count integer;
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_mark.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if enrollment_mark.step is null or not (enrollment_mark.step = any(v_row."steps")) then
    raise exception 'this step is not part of the program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'cancelled' then
    raise exception 'the enrollment is cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_was := v_row."status";
  -- An open row of a step with a schedule is completed in place.
  if enrollment_mark.done then
    update "better_supabase"."enrollment_steps" y
    set "completed_by" = enrollment_mark.actor, "completed_at" = now()
    where y."enrollment_id" = v_row."id" and y."step" = enrollment_mark.step and y."completed_at" is null;
    get diagnostics v_count = row_count;
    if v_count = 0 then
      insert into "better_supabase"."enrollment_steps" ("enrollment_id", "org_id", "step", "completed_by", "completed_at")
      values (v_row."id", v_row."org_id", enrollment_mark.step, enrollment_mark.actor, now())
      on conflict do nothing;
      get diagnostics v_count = row_count;
    end if;
  else
    delete from "better_supabase"."enrollment_steps" x
    where x."enrollment_id" = v_row."id" and x."step" = enrollment_mark.step and x."completed_at" is not null;
    get diagnostics v_count = row_count;
  end if;
  if v_count = 0 then
    return false;
  end if;
  -- A reset step with a schedule gets its open row back.
  if not enrollment_mark.done then
    perform "better_supabase"."enrollment_schedule"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_mark.done then
    if v_was <> 'completed' and v_row."status" = 'completed' then
      null;
    end if;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_mark"(uuid, text, boolean, uuid) from public, anon, authenticated;

-- Pauses or resumes an active enrollment of a program a module drives, such
-- as a sequence; false when it already was. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_pause"(enrollment_id uuid, paused boolean, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_pause.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' or (v_row."paused_at" is not null) = enrollment_pause.paused then
    return false;
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = case when enrollment_pause.paused then now() end, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if enrollment_pause.paused then
  else
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_pause"(uuid, boolean, uuid) from public, anon, authenticated;

-- Cancels an active enrollment of a program a module drives with why it
-- ended; false when it wasn't active. Its completed steps stay and its open
-- steps go. actor, when set, is audited.
create or replace function "better_supabase"."enrollment_cancel"(enrollment_id uuid, reason text, actor uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_cancel.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if v_row."status" <> 'active' then
    return false;
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id" and y."completed_at" is null;
  update "better_supabase"."enrollments" x
  set "status" = 'cancelled', "cancelled_at" = now(), "paused_at" = null, "cancel_reason" = enrollment_cancel.reason, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return true;
end;
$$;
revoke execute on function "better_supabase"."enrollment_cancel"(uuid, text, uuid) from public, anon, authenticated;

-- Starts an enrollment of a program a module drives over: active, with steps
-- and none of them done. Emits enrollment.created again.
create or replace function "better_supabase"."enrollment_restart"(enrollment_id uuid, program_version integer, steps text[], actor uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_restart.enrollment_id for update;
  if v_row."id" is null then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  delete from "better_supabase"."enrollment_steps" y where y."enrollment_id" = v_row."id";
  update "better_supabase"."enrollments" x
  set "status" = 'active', "steps" = enrollment_restart.steps, "program_version" = enrollment_restart.program_version, "completed_steps" = 0,
    "completed_at" = null, "cancelled_at" = null, "paused_at" = null, "cancel_reason" = null,
    "enrolled_by" = enrollment_restart.actor, "enrolled_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
end;
$$;
revoke execute on function "better_supabase"."enrollment_restart"(uuid, integer, text[], uuid) from public, anon, authenticated;

-- Creates or changes a program. program is { id?, version?, key, name,
-- description, subjectTypes, steps, enabled }; keys left out keep their value.
-- Changing the steps raises the version. version, when given, must be the
-- stored one.
create or replace function "better_supabase"."upsert_enrollment_program"(tenant uuid, program jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_old "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollment_programs";
  v_key text;
  v_name text;
  v_description text;
  v_types text[];
  v_steps jsonb;
  v_enabled boolean;
  v_step jsonb;
  v_ids text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_enrollment_program.tenant is not null and coalesce(better_supabase.can('tenant', upsert_enrollment_program.tenant, 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if upsert_enrollment_program.program is null or jsonb_typeof(upsert_enrollment_program.program) <> 'object' then
    raise exception 'program must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_id := nullif(upsert_enrollment_program.program ->> 'id', '')::uuid;
  if v_id is not null then
    select * into v_old from "better_supabase"."enrollment_programs" x
    where x."id" = v_id and x."org_id" = upsert_enrollment_program.tenant
    for update;
    if v_old."id" is null then
      raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
    end if;
    if v_old."archived_at" is not null then
      raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
    end if;
    if upsert_enrollment_program.program ? 'version' and (upsert_enrollment_program.program ->> 'version')::integer is distinct from v_old."version" then
      raise exception 'the program changed since you read it' using errcode = '40001', hint = 'ENROLLMENTS_PROGRAM_CONFLICT';
    end if;
  end if;
  if upsert_enrollment_program.program ? 'subjectTypes' and jsonb_typeof(upsert_enrollment_program.program -> 'subjectTypes') <> 'array' then
    raise exception 'subjectTypes must be an array of subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_key := coalesce(upsert_enrollment_program.program ->> 'key', v_old."key");
  v_name := trim(coalesce(upsert_enrollment_program.program ->> 'name', v_old."name"));
  v_description := case when upsert_enrollment_program.program ? 'description'
    then nullif(trim(upsert_enrollment_program.program ->> 'description'), '') else v_old."description" end;
  v_types := case when upsert_enrollment_program.program ? 'subjectTypes'
    then array(select t.value from jsonb_array_elements_text(upsert_enrollment_program.program -> 'subjectTypes') with ordinality as t(value, ord) order by t.ord)
    else coalesce(v_old."subject_types", '{}') end;
  v_steps := case when upsert_enrollment_program.program ? 'steps'
    then upsert_enrollment_program.program -> 'steps' else coalesce(v_old."steps", '[]'::jsonb) end;
  v_enabled := case when upsert_enrollment_program.program ? 'enabled'
    then (upsert_enrollment_program.program ->> 'enabled')::boolean else coalesce(v_old."enabled", true) end;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'key: use lowercase letters, digits, "_" or "-", starting with a letter' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_old."id" is not null and v_key <> v_old."key" then
    raise exception 'a program''s key can''t change' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_name is null or length(v_name) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if length(v_description) > 2000 then
    raise exception 'description must be at most 2000 characters' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if exists (select 1 from unnest(v_types) as t(value) where t.value is null or t.value !~ '^[a-z][a-z0-9_-]{0,62}$') then
    raise exception 'subjectTypes must be lower-case subject types' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) = 0 then
    raise exception 'steps: pass at least one step' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if jsonb_array_length(v_steps) > 100 then
    raise exception 'a program holds at most 100 steps' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  for v_step in select t.value from jsonb_array_elements(v_steps) as t(value) loop
    if jsonb_typeof(v_step) <> 'object' or coalesce(v_step ->> 'id', '') !~ '^[a-z][a-z0-9_.-]{0,63}$' then
      raise exception 'each step needs an id of lowercase letters, digits, "_", "." or "-"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if (v_step ->> 'id') = any(v_ids) then
      raise exception 'step ids must be unique' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if length(v_step ->> 'title') > 200 or length(v_step ->> 'description') > 2000 then
      raise exception 'a step title holds at most 200 characters and a description 2000' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    if jsonb_typeof(v_step -> 'assignee') is not null and jsonb_typeof(v_step -> 'assignee') <> 'null' then
      if jsonb_typeof(v_step -> 'assignee') <> 'object' then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if (select count(*) from jsonb_object_keys(v_step -> 'assignee')) <> 1
        or not (coalesce(v_step -> 'assignee' ->> 'role', '') ~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(v_step -> 'assignee' ->> 'userId', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
        raise exception 'a step assignee is { role } with a lowercase role or { userId } with a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    if jsonb_typeof(v_step -> 'due') is not null and jsonb_typeof(v_step -> 'due') <> 'null' then
      if jsonb_typeof(v_step -> 'due') <> 'object' then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
      if exists (select 1 from jsonb_object_keys(v_step -> 'due') as k(key) where k.key not in ('days', 'from'))
        or coalesce(v_step -> 'due' ->> 'from', '') not in ('start', 'end')
        or jsonb_typeof(v_step -> 'due' -> 'days') is distinct from 'number'
        or (case when (v_step -> 'due' ->> 'days') ~ '^-?[0-9]{1,4}$' then abs((v_step -> 'due' ->> 'days')::integer) > 3650 else true end) then
        raise exception 'a step due date is { days, from } with whole days from -3650 to 3650 and from "start" or "end"' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
      end if;
    end if;
    v_ids := v_ids || (v_step ->> 'id');
  end loop;
  v_steps := (
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t.value ->> 'id', 'title', t.value ->> 'title', 'description', t.value ->> 'description',
      'assignee', case when jsonb_typeof(t.value -> 'assignee') = 'object' then t.value -> 'assignee' end,
      'due', case when jsonb_typeof(t.value -> 'due') = 'object' then jsonb_build_object('days', (t.value -> 'due' ->> 'days')::integer, 'from', t.value -> 'due' ->> 'from') end)) order by t.ord)
    from jsonb_array_elements(v_steps) with ordinality as t(value, ord)
  );
  if v_old."id" is null then
    insert into "better_supabase"."enrollment_programs" ("org_id", "key", "name", "description", "subject_types", "steps", "enabled", "created_by")
    values (upsert_enrollment_program.tenant, v_key, v_name, v_description, v_types, v_steps, v_enabled, auth.uid())
    on conflict ("org_id", "key") do nothing
    returning * into v_row;
    if v_row."id" is null then
      raise exception 'a program with this key already exists' using errcode = '23505', hint = 'ENROLLMENTS_PROGRAM_EXISTS';
    end if;
  else
    update "better_supabase"."enrollment_programs" x
    set "name" = v_name, "description" = v_description, "subject_types" = v_types, "steps" = v_steps,
      "enabled" = v_enabled,
      "version" = x."version" + case when x."steps" is distinct from v_steps then 1 else 0 end,
      "updated_at" = now()
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_enrollment_program"(uuid, jsonb) to authenticated, service_role;

-- The organization's programs by key; archived ones stay out unless
-- include_archived is true.

create or replace function "better_supabase"."enrollment_programs"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment_programs.tenant is not null and coalesce(better_supabase.can('tenant', enrollment_programs.tenant, 'enrollments.read'), false))) then
    raise exception 'not allowed to read enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'name', x."name", 'description', x."description", 'subjectTypes', to_jsonb(x."subject_types"), 'steps', x."steps", 'enabled', x."enabled", 'archivedAt', x."archived_at", 'version', x."version", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key")
    from "better_supabase"."enrollment_programs" x where x."org_id" = enrollment_programs.tenant
      and (coalesce(enrollment_programs.include_archived, false) or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."enrollment_programs"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."enrollment_programs"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."archive_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = archive_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_enrollment_program"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."restore_enrollment_program"(program_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = restore_enrollment_program.program_id for update;
  if v_row."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false)) then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to manage enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."enrollment_programs" x set "archived_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'description', v_row."description", 'subjectTypes', to_jsonb(v_row."subject_types"), 'steps', v_row."steps", 'enabled', v_row."enabled", 'archivedAt', v_row."archived_at", 'version', v_row."version", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_enrollment_program"(uuid) to authenticated, service_role;

-- Deletes a program with its enrollments for good, once it is archived; false when it was already gone.

create or replace function "better_supabase"."purge_enrollment_program"(program_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollment_programs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollment_programs" x where x."id" = purge_enrollment_program.program_id for update;
  if v_row."id" is null then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.manage'), false))) then
    raise exception 'not allowed to purge enrollment programs' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    raise exception 'archive the program before purging it' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_NOT_ARCHIVED';
  end if;
  delete from "better_supabase"."enrollments" x where x."org_id" = v_row."org_id" and x."program" = v_row."key";
  delete from "better_supabase"."enrollment_programs" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."purge_enrollment_program"(uuid) from public, anon;
grant execute on function "better_supabase"."purge_enrollment_program"(uuid) to authenticated, service_role;

-- Enrolls a subject in a program; returns the enrollment. Enrolling an
-- enrolled subject returns its enrollment, and enrolling a cancelled one
-- starts it again with its completed steps.
create or replace function "better_supabase"."enroll"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_program "better_supabase"."enrollment_programs";
  v_row "better_supabase"."enrollments";
  v_id uuid;
  v_steps text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enroll.tenant is not null and coalesce(better_supabase.can('tenant', enroll.tenant, 'enrollments.enroll'), false))) then
    raise exception 'not allowed to enroll' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select * into v_program from "better_supabase"."enrollment_programs" x
  where x."org_id" = enroll.tenant and x."key" = enroll.program;
  if v_program."id" is null then
    raise exception 'enrollment program not found' using errcode = 'P0002', hint = 'ENROLLMENTS_PROGRAM_NOT_FOUND';
  end if;
  if v_program."archived_at" is not null then
    raise exception 'program is archived; restore it first' using errcode = '55000', hint = 'ENROLLMENTS_PROGRAM_ARCHIVED';
  end if;
  if not v_program."enabled" then
    raise exception 'this program is turned off' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type is null or enroll.subject_type !~ '^[a-z][a-z0-9_-]{0,62}$' or enroll.subject_id is null or length(enroll.subject_id) not between 1 and 200 then
    raise exception 'an enrollment needs a subject type and id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if cardinality(v_program."subject_types") > 0 and not (enroll.subject_type = any(v_program."subject_types")) then
    raise exception 'this program doesn''t enroll this subject type' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if enroll.subject_type = 'user' and enroll.subject_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'a user subject needs a user id' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_steps := array(select t.value ->> 'id' from jsonb_array_elements(v_program."steps") with ordinality as t(value, ord) order by t.ord);
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using enroll.tenant, enroll.program, enroll.subject_type, enroll.subject_id;
    end if;
  end;
  select * into v_row from "better_supabase"."enrollments" x
  where x."org_id" = enroll.tenant and x."program" = enroll.program
    and x."subject_type" = enroll.subject_type and x."subject_id" = enroll.subject_id
  for update;
  if v_row."status" = 'cancelled' then
    update "better_supabase"."enrollments" x
    set "status" = 'active', "cancelled_at" = null, "enrolled_by" = auth.uid(), "enrolled_at" = now(),
      "steps" = v_steps, "program_version" = v_program."version"
    where x."id" = v_row."id";
    update "better_supabase"."enrollments" x
  set "completed_steps" = (select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null),
    "status" = case when x."status" = 'cancelled' then 'cancelled' when ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then 'completed' else 'active' end,
    "completed_at" = case when x."status" <> 'cancelled' and ((select count(*)::integer from "better_supabase"."enrollment_steps" y where y."enrollment_id" = x."id" and y."step" = any(x."steps") and y."completed_at" is not null) >= cardinality(x."steps") and cardinality(x."steps") > 0) then coalesce(x."completed_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
    v_id := v_row."id";
  else
    v_id := "better_supabase"."enrollment_ensure"(enroll.tenant, enroll.program, v_program."version", v_steps, enroll.subject_type, enroll.subject_id, auth.uid());
  end if;
  perform "better_supabase"."enrollment_schedule"(v_id);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_id);
end;
$$;
revoke execute on function "better_supabase"."enroll"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enroll"(uuid, text, text, text) to authenticated, service_role;

-- A subject's enrollment in a program, or null. A user reads their own.
create or replace function "better_supabase"."enrollment"(tenant uuid, program text, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (enrollment.tenant is not null and coalesce(better_supabase.can('tenant', enrollment.tenant, 'enrollments.read'), false))) or (enrollment.subject_type = 'user' and coalesce(enrollment.subject_id = auth.uid()::text, false))) then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  select x."id" into v_id from "better_supabase"."enrollments" x
  where x."org_id" = enrollment.tenant and x."program" = enrollment.program
    and x."subject_type" = enrollment.subject_type and x."subject_id" = enrollment.subject_id;
  return case when v_id is null then null else "better_supabase"."enrollment_json"(v_id) end;
end;
$$;
revoke execute on function "better_supabase"."enrollment"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."enrollment"(uuid, text, text, text) to authenticated, service_role;

-- The organization's enrollments, most recently changed first. Without
-- enrollments.read a member sees only their own. before and before_id (the
-- last row's updatedAt and id) page back.

create or replace function "better_supabase"."list_enrollments"(tenant uuid, program text default null, subject_type text default null, subject_id text default null, status text default null, page_size integer default null, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', list_enrollments.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if list_enrollments.status is not null and list_enrollments.status not in ('active', 'completed', 'cancelled') then
    raise exception 'status must be active, completed or cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  return coalesce((
    select jsonb_agg("better_supabase"."enrollment_json"(y."id") order by y."updated_at" desc, y."id" desc)
    from (
      select x."id", x."updated_at" from "better_supabase"."enrollments" x
      where x."org_id" = list_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (list_enrollments.program is null or x."program" = list_enrollments.program)
        and (list_enrollments.subject_type is null or x."subject_type" = list_enrollments.subject_type)
        and (list_enrollments.subject_id is null or x."subject_id" = list_enrollments.subject_id)
        and (list_enrollments.status is null or x."status" = list_enrollments.status)
        and (list_enrollments.before is null or (x."updated_at", x."id") < (list_enrollments.before, coalesce(list_enrollments.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      order by x."updated_at" desc, x."id" desc
      limit least(greatest(coalesce(list_enrollments.page_size, 50), 1), 200)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_enrollments"(uuid, text, text, text, text, integer, timestamptz, uuid) to authenticated, service_role;

-- One enrollment as listed: enrollments.read, or the enrolled user for their own.
create or replace function "better_supabase"."get_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = get_enrollment.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."get_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."get_enrollment"(uuid) to authenticated, service_role;

-- The organization's enrollments as a keyset page, most recently changed first
-- (ADR 0749, 0779). Without enrollments.read a member sees only their own.
-- filters is { program, status, subjectType, subjectId (each a value or a list of
-- them), search (program key, subject id), sort, direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_enrollments"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_enrollments.filters, '{}'::jsonb);
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_enrollments.tenant is not null and coalesce(better_supabase.can('tenant', page_enrollments.tenant, 'enrollments.read'), false)));
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'program') then
      raise exception 'facet is one of status, program' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'program' then (x."program")::text end) as v
      from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'enrolledAt') then
    raise exception 'sort is one of updatedAt, enrolledAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (x."enrolled_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."enrolled_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'enrolledAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, "better_supabase"."enrollment_json"(x."id") as j, jsonb_build_array((x."enrolled_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
        and (v_after is null or (
          x."enrolled_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."enrolled_at" < (v_after ->> 0)::timestamptz)
            or (x."enrolled_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."enrolled_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."enrollments" x
      where x."org_id" = page_enrollments.tenant
        and (v_read or x."user_id" = auth.uid())
        and (
      not (
        v_filters -> 'program' is not null
        and jsonb_typeof(v_filters -> 'program') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'program') = 'array'
          and jsonb_array_length(v_filters -> 'program') = 0
        )
      )
      or (x."program")::text = any((case
        when jsonb_typeof(v_filters -> 'program') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'program'))
        else array[v_filters ->> 'program']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_search is null or x."program" ilike v_search or x."subject_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_enrollments"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_enrollments"(uuid, jsonb) to authenticated, service_role;

-- Marks a step of an enrollment done or not done: enrollments.enroll, the
-- enrolled user for their own, or the user a step is assigned to.
create or replace function "better_supabase"."enrollment_step"(enrollment_id uuid, step text, done boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  select * into v_row from "better_supabase"."enrollments" x where x."id" = enrollment_step.enrollment_id;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false)) or exists (select 1 from "better_supabase"."enrollment_steps" a where a."enrollment_id" = v_row."id" and a."step" = enrollment_step.step and a."assignee_id" = auth.uid())) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  -- A course's steps follow its lessons, so they change only through courses.
  if v_row."program" like 'course:%' then
    raise exception 'this enrollment belongs to a course; complete its lessons through courses' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  -- A sequence's steps run on its schedule, so only its runner marks them.
  if v_row."program" like 'sequence:%' then
    raise exception 'this enrollment belongs to a sequence; its steps run on the sequence''s schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  perform "better_supabase"."enrollment_mark"(v_row."id", enrollment_step.step, enrollment_step.done, auth.uid());
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."enrollment_step"(uuid, text, boolean) from public, anon, authenticated;

create or replace function "better_supabase"."complete_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(complete_enrollment_step.enrollment_id, complete_enrollment_step.step, true)
$$;
revoke execute on function "better_supabase"."complete_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."complete_enrollment_step"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."reset_enrollment_step"(enrollment_id uuid, step text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select "better_supabase"."enrollment_step"(reset_enrollment_step.enrollment_id, reset_enrollment_step.step, false)
$$;
revoke execute on function "better_supabase"."reset_enrollment_step"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_enrollment_step"(uuid, text) to authenticated, service_role;

-- Cancels an active enrollment; its completed steps stay. A cancelled one is
-- returned as it is. Programs a module drives can't be cancelled.
create or replace function "better_supabase"."cancel_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = cancel_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" = 'completed' then
    raise exception 'a completed enrollment can''t be cancelled' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  if v_row."status" = 'active' then
    update "better_supabase"."enrollments" x
    set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_enrollment_cancel"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using cancel_enrollment.enrollment_id;
    end if;
  end;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."cancel_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_enrollment"(uuid) to authenticated, service_role;

-- Pauses an active enrollment; one that already is paused is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."pause_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = pause_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be paused' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from false then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = now(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."pause_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."pause_enrollment"(uuid) to authenticated, service_role;

-- Resumes an active enrollment; one that already is running is returned as it is.
-- Programs a module drives and enrollments that ended can't be changed here.
create or replace function "better_supabase"."resume_enrollment"(enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."enrollments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = resume_enrollment.enrollment_id for update;
  if v_row."id" is null or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.enroll'), false))) or (v_row."user_id" is not null and coalesce(v_row."user_id" = auth.uid(), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and can''t be changed here' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if v_row."status" <> 'active' then
    raise exception 'only an active enrollment can be resumed' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if (v_row."paused_at" is not null) is distinct from true then
    return "better_supabase"."enrollment_json"(v_row."id");
  end if;
  update "better_supabase"."enrollments" x
  set "paused_at" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."resume_enrollment"(uuid) from public, anon;
grant execute on function "better_supabase"."resume_enrollment"(uuid) to authenticated, service_role;

-- Sets the dates an enrollment's due dates count from and renders them again.
-- dates is { startsAt?, endsAt? }; keys left out keep their value and null
-- clears one. Needs enrollments.enroll. Module programs have no schedules.
create or replace function "better_supabase"."set_enrollment_dates"(enrollment_id uuid, dates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."enrollments";
  v_starts timestamptz;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."enrollments" x where x."id" = set_enrollment_dates.enrollment_id for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.read'), false))) then
    raise exception 'enrollment not found' using errcode = 'P0002', hint = 'ENROLLMENTS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'enrollments.enroll'), false))) then
    raise exception 'not allowed to change this enrollment' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  if position(':' in v_row."program") > 0 then
    raise exception 'this enrollment belongs to a module and has no schedule' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  if dates is null or jsonb_typeof(dates) <> 'object' then
    raise exception 'dates must be an object' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  v_starts := v_row."starts_at";
  v_ends := v_row."ends_at";
  if dates ? 'startsAt' then
    begin
      v_starts := (dates ->> 'startsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'startsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if dates ? 'endsAt' then
    begin
      v_ends := (dates ->> 'endsAt')::timestamptz;
    exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      raise exception 'endsAt must be an ISO 8601 instant or null' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
    end;
  end if;
  if v_ends < v_starts then
    raise exception 'endsAt can''t be before startsAt' using errcode = '22023', hint = 'ENROLLMENTS_INVALID';
  end if;
  update "better_supabase"."enrollments" x
  set "starts_at" = v_starts, "ends_at" = v_ends, "updated_at" = now()
  where x."id" = v_row."id";
  perform "better_supabase"."enrollment_schedule"(v_row."id");
  return "better_supabase"."enrollment_json"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_enrollment_dates"(uuid, jsonb) to authenticated, service_role;

-- The open steps of active enrollments that have an assignee or a due date,
-- soonest due first and undated last. Without enrollments.read, the steps
-- assigned to the caller.
create or replace function "better_supabase"."open_enrollment_steps"(tenant uuid, assignee_role text default null, assignee_user uuid default null, due_before timestamptz default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_read boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (open_enrollment_steps.tenant is not null and coalesce(better_supabase.can('tenant', open_enrollment_steps.tenant, 'enrollments.read'), false)));
begin
  if not v_read and auth.uid() is null then
    raise exception 'not allowed to read enrollments' using errcode = '42501', hint = 'ENROLLMENTS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', o.row_id, 'organizationId', o.scope_id, 'program', o.program,
      'subjectType', o.subject_type, 'subjectId', o.subject_id, 'step', o.step, 'title', o.title,
      'assignee', o.assignee, 'dueAt', o.due_at
    )) order by o.due_at nulls last, o.row_id, o.step)
    from (
      select x."id" as row_id, x."org_id" as scope_id, x."program" as program,
        x."subject_type" as subject_type, x."subject_id" as subject_id, y."step" as step,
        case when y."assignee_role" is not null then jsonb_build_object('role', y."assignee_role") when y."assignee_id" is not null then jsonb_build_object('userId', y."assignee_id") end as assignee, y."due_at" as due_at,
        (select t.value ->> 'title' from "better_supabase"."enrollment_programs" q, jsonb_array_elements(q."steps") as t(value)
          where q."org_id" = x."org_id" and q."key" = x."program" and t.value ->> 'id' = y."step" limit 1) as title
      from "better_supabase"."enrollment_steps" y
      join "better_supabase"."enrollments" x on x."id" = y."enrollment_id"
      where y."org_id" = open_enrollment_steps.tenant and x."org_id" = open_enrollment_steps.tenant
        and y."completed_at" is null and x."status" = 'active'
        -- A sequence's open step is its next run, which its runner takes.
        and x."program" not like 'sequence:%'
        and (v_read or y."assignee_id" = auth.uid())
        and (open_enrollment_steps.assignee_role is null or y."assignee_role" = open_enrollment_steps.assignee_role)
        and (open_enrollment_steps.assignee_user is null or y."assignee_id" = open_enrollment_steps.assignee_user)
        and (open_enrollment_steps.due_before is null or y."due_at" < open_enrollment_steps.due_before)
      order by y."due_at" nulls last, x."id", y."step"
      limit least(greatest(coalesce(open_enrollment_steps.page_size, 50), 1), 200)
    ) o
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."open_enrollment_steps"(uuid, text, uuid, timestamptz, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_programs" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_programs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_programs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_programs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('enrollments.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."enrollment_steps" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."enrollments" x where x."id" = "better_supabase"."enrollment_steps"."enrollment_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."enrollment_steps" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."enrollment_steps" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."enrollment_steps" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "enrollment_steps_tenant_idx" on "better_supabase"."enrollment_steps" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."enrollment_programs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."enrollments"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_036_enrollments.sql
-- better-supabase module: enrollments
-- @bsb-block-data enrollments
-- @bsb-hash sha256:ba27786140fd499c4d1e2ab814ef20ead1970f014ec0279b82377d83afb2017a
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('enrollments', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

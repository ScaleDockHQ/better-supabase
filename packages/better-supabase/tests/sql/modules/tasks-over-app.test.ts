import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { withBlockSubjects } from "../../../src/config/block-subjects.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// The app's own ticket and initiative tables: renamed columns, enum states,
// and no body, project, iteration, estimate, progress, start, end, recurrence,
// creator, owner or date columns. The module adds the board columns it needs.
const APP = `
create type public.ticket_state as enum ('triage', 'backlog', 'unstarted', 'started', 'completed', 'canceled');
create type public.ticket_close as enum ('completed', 'not_planned', 'duplicate');
create type public.initiative_status as enum ('planned', 'active', 'paused', 'completed', 'canceled');

create table public.initiatives (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  code text not null,
  label text not null,
  status public.initiative_status not null default 'planned',
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.tickets (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  seq bigint,
  code text,
  title text not null,
  state public.ticket_state not null default 'backlog',
  close_reason public.ticket_close,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  notes text
);
`;

const OWN_TABLES = {
  "public.initiatives": "app.sql",
  "public.tickets": "app.sql",
};

const BLOCKS: AnyBlocksConfig = {
  tasks: {
    tables: {
      items: "public.tickets",
      projects: "public.initiatives",
      iterations: null,
    },
    columns: {
      items: {
        tenant: "org_id",
        number: "seq",
        identifier: "code",
        body: null,
        project: null,
        iteration: null,
        estimate: null,
        progress: null,
        startAt: null,
        endAt: null,
        recursFrom: null,
        createdBy: null,
      },
      projects: {
        tenant: "org_id",
        key: "code",
        name: "label",
        owner: null,
        startOn: null,
        targetOn: null,
      },
    },
  },
};

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

const layoutOf = (
  modules: AnyBlocksConfig = BLOCKS,
  extra: readonly string[] = [],
): LiteLayout => {
  const blocks = [
    "memberships",
    "permissions",
    "subjects",
    "pipelines",
    ...extra,
    "tasks",
  ];

  // The config resolver registers the block's subjects with the app's columns.
  const files = renderBlocks(blocks, {
    modules,
    ownTables: OWN_TABLES,
    subjects: withBlockSubjects({}, blocks, modules),
  });

  return {
    migrations: [
      ROLES,
      APP,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
    ],
  };
};

describe("tasks over the app's tables", BOOT, () => {
  it("creates, updates, closes and lists work items in enum state columns", async () => {
    await expect(
      run(`do $$
declare
  v_item jsonb;
  v_id uuid;
  v_done uuid;
  v_result jsonb;
  v_project jsonb;
begin
  ${SERVICE}
  v_item := better_supabase.create_task('${TENANT}', '{"title": "Ship it", "dueAt": "2099-01-01T10:00:00Z"}'::jsonb, null);
  v_id := (v_item ->> 'id')::uuid;
  if (select seq from public.tickets where id = v_id) is null or (select code from public.tickets where id = v_id) is null then
    raise exception 'numbering %', v_item;
  end if;
  v_result := better_supabase.update_tasks(jsonb_build_array(
    jsonb_build_object('taskId', v_id, 'field', 'title', 'value', 'Ship it now'),
    jsonb_build_object('taskId', v_id, 'field', 'priority', 'value', 2)));
  if jsonb_array_length(v_result -> 'rejected') <> 0 then
    raise exception 'update %', v_result;
  end if;
  select s.id into v_done from better_supabase.pipeline_stages s
  where s.pipeline_id = (select pipeline_id from public.tickets where id = v_id) and s.key = 'done';
  v_result := better_supabase.update_tasks(jsonb_build_array(
    jsonb_build_object('taskId', v_id, 'field', 'stageId', 'value', v_done)));
  if jsonb_array_length(v_result -> 'rejected') <> 0 then
    raise exception 'close %', v_result;
  end if;
  if (select state from public.tickets where id = v_id) <> 'completed'
    or (select close_reason from public.tickets where id = v_id) <> 'completed' then
    raise exception 'closed as % %', (select state from public.tickets where id = v_id), (select close_reason from public.tickets where id = v_id);
  end if;
  if jsonb_array_length(better_supabase.list_tasks('${TENANT}', '{"states": ["completed"]}'::jsonb, null, null, 50)) <> 1 then
    raise exception 'list_tasks missed the item';
  end if;
  v_project := better_supabase.upsert_project('${TENANT}', null, '{"key": "OPS", "name": "Ops"}'::jsonb);
  v_project := better_supabase.upsert_project('${TENANT}', (v_project ->> 'id')::uuid, '{"status": "active"}'::jsonb);
  if (select status from public.initiatives where code = 'OPS') <> 'active' then
    raise exception 'project %', v_project;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("archives and removes a set of work items in one statement each", async () => {
    await expect(
      run(`do $$
declare
  v_ids uuid[];
  v_ghost uuid := '99999999-9999-4999-8999-999999999999';
  v_result jsonb;
begin
  ${SERVICE}
  select array_agg((better_supabase.create_task('${TENANT}', jsonb_build_object('title', 'T' || n), null) ->> 'id')::uuid)
  into v_ids from generate_series(1, 3) n;
  v_result := better_supabase.archive_tasks(v_ids || v_ghost, true);
  if jsonb_array_length(v_result -> 'ids') <> 3 or v_result -> 'skipped' <> to_jsonb(array[v_ghost]) then
    raise exception 'archive %', v_result;
  end if;
  if (select count(*) from public.tickets where archived_at is not null) <> 3 then
    raise exception 'archived rows';
  end if;
  v_result := better_supabase.archive_tasks(v_ids, false);
  if (select count(*) from public.tickets where archived_at is not null) <> 0 then
    raise exception 'unarchive %', v_result;
  end if;
  v_result := better_supabase.purge_tasks(v_ids || v_ghost);
  if jsonb_array_length(v_result -> 'ids') <> 3 or v_result -> 'skipped' <> to_jsonb(array[v_ghost]) then
    raise exception 'delete %', v_result;
  end if;
  if (select count(*) from public.tickets) <> 0 then
    raise exception 'left over rows';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a field the app's table has no column for", async () => {
    await expect(
      run(`do $$
begin
  ${SERVICE}
  perform better_supabase.create_task('${TENANT}', '{"title": "Ship it", "estimate": 3}'::jsonb, null);
end;
$$;`),
    ).rejects.toThrow(/has no estimate column/);
  });
});

const USER = "22222222-2222-4222-8222-222222222222";

const AS_USER = `perform set_config('request.jwt.claims', '{"sub":"${USER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${USER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const ALLOW = `create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $f$ select true $f$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $f$ select '${TENANT}'::uuid $f$;`;

const NUMBERED: AnyBlocksConfig = {
  numbering: {
    options: {
      entities: {
        task: {
          period: "none",
          format: "T-{n}",
          table: "public.tickets",
          column: "code",
          sequenceColumn: "seq",
          tenantColumn: "org_id",
        },
      },
    },
  },
  tasks: {
    ...BLOCKS["tasks"],
    values: { items: { state: { backlog: "unstarted", triage: "backlog" } } },
  },
};

// One database per layout for the file; each check is rolled back.
const ARCHIVE_KEY: AnyBlocksConfig = {
  tasks: { ...BLOCKS["tasks"], permissions: { archive: "tasks.archive" } },
};

const db = liteLayouts([
  layoutOf(BLOCKS),
  layoutOf(NUMBERED, ["numbering"]),
  layoutOf(ARCHIVE_KEY),
]);

const run = (
  check: string,
  modules: AnyBlocksConfig = BLOCKS,
  extra: readonly string[] = [],
): Promise<void> => db.run(layoutOf(modules, extra), check);

describe("tasks with permissions.archive", BOOT, () => {
  it("archives and restores only with the archive key, not with write", async () => {
    const MEMBER = "22222222-2222-4222-8222-222222222222";

    await expect(
      run(
        `create table public.denied (permission text);
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select not exists (select 1 from public.denied d where d.permission = can.permission) $$;
do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  v_id := (better_supabase.create_task('${TENANT}', '{"title": "Keep"}', null) ->> 'id')::uuid;
  insert into public.denied values ('tasks.archive');
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  if better_supabase.archive_task(v_id, true)
    or better_supabase.archive_tasks(array[v_id], true) -> 'skipped' <> to_jsonb(array[v_id]) then
    raise exception 'archived without the archive key';
  end if;
  delete from public.denied;
  if not better_supabase.archive_task(v_id, true) or not better_supabase.archive_task(v_id, false) then
    raise exception 'the archive key did not archive and restore';
  end if;
end;
$$;`,
        ARCHIVE_KEY,
      ),
    ).resolves.toBeUndefined();
  });

  it("checks the archive key on a direct update of archived_at, not in definer code", async () => {
    const MEMBER = "22222222-2222-4222-8222-222222222222";

    await expect(
      run(
        `create table public.denied (permission text);
grant select on public.denied to authenticated;
grant usage on schema auth to authenticated;
grant execute on all functions in schema auth to authenticated;
grant select, update on public.tickets to authenticated;
create policy app_tickets_member on public.tickets for all to authenticated using (true) with check (true);
create or replace function better_supabase.member_organization_ids(roles text[] default null)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select not exists (select 1 from public.denied d where d.permission = can.permission) $$;
create or replace function public.app_archive(v_id uuid, archived boolean) returns void
language sql security definer set search_path = '' as $$
  update public.tickets set archived_at = case when archived then now() end where id = v_id
$$;
grant execute on function public.app_archive(uuid, boolean) to authenticated;
create or replace function public.refused(v_id uuid, v_at timestamptz) returns boolean language plpgsql as $$
begin
  update public.tickets set archived_at = v_at where id = v_id;
  return false;
exception when insufficient_privilege then
  return sqlerrm = 'not allowed to archive or restore work items';
end;
$$;
grant execute on function public.refused(uuid, timestamptz) to authenticated;
do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  v_id := (better_supabase.create_task('${TENANT}', '{"title": "Keep"}', null) ->> 'id')::uuid;
  insert into public.denied values ('tasks.archive');
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  set local role authenticated;
  update public.tickets set notes = 'edited' where id = v_id;
  if not public.refused(v_id, now()) then
    raise exception 'archived by a direct update without the archive key';
  end if;
  perform public.app_archive(v_id, true);
  if (select archived_at from public.tickets where id = v_id) is null then
    raise exception 'definer code did not archive for a member without the key';
  end if;
  if not public.refused(v_id, now() - interval '1 day') then
    raise exception 'rewrote the archive time without the archive key';
  end if;
  if not public.refused(v_id, null) then
    raise exception 'restored by a direct update without the archive key';
  end if;
  perform public.app_archive(v_id, false);
  reset role;
  ${SERVICE}
  update public.tickets set archived_at = now() where id = v_id;
  update public.tickets set archived_at = null where id = v_id;
  delete from public.denied;
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  set local role authenticated;
  update public.tickets set archived_at = now() where id = v_id;
  update public.tickets set archived_at = now() - interval '1 day' where id = v_id;
  update public.tickets set archived_at = null where id = v_id;
  if (select archived_at from public.tickets where id = v_id) is not null then
    raise exception 'the archive key did not restore by a direct update';
  end if;
  reset role;
end;
$$;`,
        ARCHIVE_KEY,
      ),
    ).resolves.toBeUndefined();
  });

  it("leaves a direct update of archived_at to the write check without the key", async () => {
    await expect(
      run(
        `${ALLOW}
do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  v_id := (better_supabase.create_task('${TENANT}', '{"title": "Keep"}', null) ->> 'id')::uuid;
  ${AS_USER}
  update public.tickets set archived_at = now() where id = v_id;
  update public.tickets set archived_at = null where id = v_id;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});

describe("tasks over the app's numbered tickets", BOOT, () => {
  it("numbers a member's item through the entity trigger and returns the block's keys", async () => {
    await expect(
      run(
        `${ALLOW}
do $$
declare
  v_item jsonb;
begin
  ${AS_USER}
  v_item := better_supabase.create_task('${TENANT}', '{"title": "Ship it"}'::jsonb, null);
  if v_item ->> 'identifier' <> 'T-1' or v_item ->> 'number' <> '1' then
    raise exception 'numbered %', v_item;
  end if;
  if v_item ->> 'tenant_id' <> '${TENANT}' or v_item ->> 'state' <> 'triage'
    or (select state::text from public.tickets where id = (v_item ->> 'id')::uuid) <> 'backlog' then
    raise exception 'keys %', v_item;
  end if;
  if current_setting('better_supabase.issued_number', true) <> '' then
    raise exception 'issued number left set';
  end if;
end;
$$;
do $$
begin
  ${AS_USER}
  insert into public.tickets (org_id, seq, code, title) values ('${TENANT}', 9, 'T-9', 'By hand');
  raise exception 'a hand-set number was accepted';
exception when insufficient_privilege then
  null;
end;
$$;`,
        NUMBERED,
        ["numbering"],
      ),
    ).resolves.toBeUndefined();
  });
});

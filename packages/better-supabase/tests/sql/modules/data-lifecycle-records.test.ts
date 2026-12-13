import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { withBlockSubjects } from "../../../src/config/block-subjects.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const DUE = "33333333-3333-4333-8333-333333333331";
const HELD = "33333333-3333-4333-8333-333333333332";
const RECENT = "33333333-3333-4333-8333-333333333333";
const ACTIVE = "33333333-3333-4333-8333-333333333334";
const FOREIGN = "33333333-3333-4333-8333-333333333335";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists storage;
create table if not exists storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create function storage.foldername(name text) returns text[] language sql immutable as $$ select '{}'::text[] $$;
create table if not exists storage.objects (id uuid, bucket_id text, name text, owner uuid);
create table public.candidates (
  id uuid primary key,
  tenant_id uuid not null,
  name text not null,
  email text,
  legal_hold_until timestamptz
);
`;

const BLOCKS = [
  "memberships",
  "permissions",
  "subjects",
  "pipelines",
  "hiring",
  "data-lifecycle",
];

const MODULES: AnyBlocksConfig = {
  hiring: { options: { candidate: "candidate" } },
  "data-lifecycle": {
    options: {
      recordRetention: [
        {
          recordType: "candidate",
          action: "anonymize",
          set: { name: "Anonymized", email: null },
        },
      ],
    },
  },
};

const SUBJECTS = {
  candidate: {
    table: "candidates",
    tenant: "tenant_id",
    idType: "uuid",
    held: "legal_hold_until",
  },
};

const files = (modules: AnyBlocksConfig = MODULES) =>
  renderBlocks(BLOCKS, {
    modules,
    subjects: withBlockSubjects(SUBJECTS, BLOCKS, modules),
  });

const sqlOf = (modules: AnyBlocksConfig = MODULES): string =>
  files(modules)
    .map((file) => file.contents)
    .join("\n")
    .replaceAll('"', "");

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

// Five candidates: one past the period, one past it under a legal hold, one
// whose application closed last month, one still in a process, and one past
// the period in a tenant without a policy.
const SEED = `
insert into better_supabase.job_openings (id, tenant_id, title, status)
values ('44444444-4444-4444-8444-444444444441', '${TENANT}', 'Engineer', 'open'),
  ('44444444-4444-4444-8444-444444444442', '${OTHER}', 'Engineer', 'open');
insert into public.candidates (id, tenant_id, name, email, legal_hold_until) values
  ('${DUE}', '${TENANT}', 'Ada', 'ada@example.com', null),
  ('${HELD}', '${TENANT}', 'Bea', 'bea@example.com', now() + interval '1 year'),
  ('${RECENT}', '${TENANT}', 'Cy', 'cy@example.com', null),
  ('${ACTIVE}', '${TENANT}', 'Di', 'di@example.com', null),
  ('${FOREIGN}', '${OTHER}', 'Ed', 'ed@example.com', null);
-- Without the stage triggers, so the states and dates stay as written.
set session_replication_role = replica;
insert into better_supabase.applications (tenant_id, job_id, candidate_type, candidate_id, state, rejection_reason, created_at, updated_at) values
  ('${TENANT}', '44444444-4444-4444-8444-444444444441', 'candidate', '${DUE}', 'rejected', 'Too junior', now() - interval '1 year', now() - interval '1 year'),
  ('${TENANT}', '44444444-4444-4444-8444-444444444441', 'candidate', '${HELD}', 'rejected', 'Too junior', now() - interval '1 year', now() - interval '1 year'),
  ('${TENANT}', '44444444-4444-4444-8444-444444444441', 'candidate', '${RECENT}', 'withdrawn', null, now() - interval '1 month', now() - interval '1 month'),
  ('${TENANT}', '44444444-4444-4444-8444-444444444441', 'candidate', '${ACTIVE}', 'active', null, now() - interval '1 year', now() - interval '1 year'),
  ('${OTHER}', '44444444-4444-4444-8444-444444444442', 'candidate', '${FOREIGN}', 'rejected', 'Too junior', now() - interval '1 year', now() - interval '1 year');
set session_replication_role = origin;
`;

const BOOT = { timeout: 120_000 };

describe("record retention", BOOT, () => {
  it("anonymizes due candidates once, with evidence, and keeps held, recent, active and other tenants' ones", async () => {
    const rendered = files();

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...rendered
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...rendered
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        SEED,
        `do $$
declare
  v_result jsonb;
  v_log better_supabase.retention_log;
begin
  ${SERVICE}
  perform better_supabase.set_retention_policy('candidate', interval '6 months', '${TENANT}');
  v_result := better_supabase.apply_record_retention(100);
  if v_result <> '{"applied": {"candidate": 1}, "skipped": {}}'::jsonb then
    raise exception 'first run returned %', v_result;
  end if;
  if (select name || coalesce(email, '-') from public.candidates where id = '${DUE}') <> 'Anonymized-' then
    raise exception 'the due candidate is %', (select to_jsonb(c) from public.candidates c where id = '${DUE}');
  end if;
  if (select rejection_reason from better_supabase.applications where candidate_id = '${DUE}') is not null then
    raise exception 'the rejection reason stayed';
  end if;
  if exists (select 1 from public.candidates where name = 'Anonymized' and id <> '${DUE}') then
    raise exception 'another candidate was anonymized';
  end if;
  if (select email from public.candidates where id = '${FOREIGN}') <> 'ed@example.com' then
    raise exception 'the other tenant''s candidate changed';
  end if;
  select * into strict v_log from better_supabase.retention_log;
  if v_log.tenant_id <> '${TENANT}' or v_log.subject_type <> 'candidate' or v_log.subject_id <> '${DUE}'
    or v_log.action <> 'anonymized' or v_log.kind <> 'candidate' or v_log.keep <> interval '6 months'
    or v_log.details -> 'columns' <> '["name", "email"]'::jsonb
    or v_log.details -> 'blanked' <> '{"better_supabase.applications": 1}'::jsonb then
    raise exception 'evidence %', to_jsonb(v_log);
  end if;
  v_result := better_supabase.apply_record_retention(100);
  if v_result <> '{"applied": {"candidate": 0}, "skipped": {}}'::jsonb
    or (select count(*) from better_supabase.retention_log) <> 1 then
    raise exception 'the second run returned %', v_result;
  end if;
end;
$$;`,
        // is_held_memo answers once per statement, so each step is its own.
        `do $$
declare
  v_result jsonb;
begin
  ${SERVICE}
  perform better_supabase.place_legal_hold('Case 1', '${TENANT}', 'candidate');
  update public.candidates set legal_hold_until = null where id = '${HELD}';
  v_result := better_supabase.apply_record_retention(100);
  if v_result -> 'applied' ->> 'candidate' <> '0' then
    raise exception 'a tenant hold did not keep the candidate: %', v_result;
  end if;
end;
$$;`,
        `do $$
declare
  v_result jsonb;
begin
  ${SERVICE}
  perform better_supabase.release_legal_hold((select id from better_supabase.legal_holds));
  v_result := better_supabase.apply_record_retention(100);
  if v_result -> 'applied' ->> 'candidate' <> '1'
    or (select name from public.candidates where id = '${HELD}') <> 'Anonymized' then
    raise exception 'the released candidate stayed: %', v_result;
  end if;
end;
$$;`,
        `do $$
begin
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  perform better_supabase.apply_record_retention(100);
  raise exception 'a caller without the service role applied retention';
exception when others then
  if sqlerrm like 'a caller without%' then
    raise;
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("moves past a record that keeps failing to the next due one", async () => {
    const rendered = files();

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...rendered
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...rendered
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        SEED,
        // The oldest due candidate can't be anonymized, and a batch of one
        // still reaches the next.
        `alter table public.candidates add constraint candidates_kept
  check (id <> '${DUE}' or name <> 'Anonymized');
update public.candidates set legal_hold_until = null where id = '${HELD}';`,
        `do $$
declare
  v_result jsonb;
begin
  ${SERVICE}
  perform better_supabase.set_retention_policy('candidate', interval '6 months', '${TENANT}');
  v_result := better_supabase.apply_record_retention(1);
  if v_result <> '{"applied": {"candidate": 1}, "skipped": {"candidate": 1}}'::jsonb
    or (select name from public.candidates where id = '${HELD}') <> 'Anonymized' then
    raise exception 'the run returned %', v_result;
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("deletes the candidate's applications before the record", () => {
    const sql = sqlOf({
      ...MODULES,
      "data-lifecycle": {
        options: {
          recordRetention: [
            { recordType: "candidate", action: "delete", keep: "2 years" },
          ],
        },
      },
    });

    const applications = sql.indexOf(
      "with done as (delete from better_supabase.applications x",
    );

    const record = sql.indexOf(
      "delete from public.candidates r where r.id = v_rec.id;",
    );

    expect(applications).toBeGreaterThan(0);
    expect(record).toBeGreaterThan(applications);
    expect(sql).toContain(
      "coalesce(better_supabase.retention_for_memo('candidate', r.tenant_id::text), '2 years'::interval)",
    );
  });

  it("refuses a rule without a known record type or the set of an anonymization", () => {
    const rule = (value: Readonly<Record<string, unknown>>) =>
      sqlOf({
        ...MODULES,
        "data-lifecycle": { options: { recordRetention: [value] } },
      });

    expect(() => rule({ recordType: "nobody", action: "delete" })).toThrow(
      /not a record type/u,
    );
    expect(() => rule({ recordType: "candidate", action: "erase" })).toThrow(
      /anonymize" or "delete/u,
    );
    expect(() =>
      rule({ recordType: "candidate", action: "anonymize", from: "x" }),
    ).toThrow(/set must name/u);
  });

  it("refuses malformed rules, kinds, intervals, conditions, sources and sets", () => {
    const rules = (value: unknown) =>
      sqlOf({
        ...MODULES,
        "data-lifecycle": { options: { recordRetention: value } },
      });

    const rule = (value: Readonly<Record<string, unknown>>) => rules([value]);
    const base = { recordType: "candidate", action: "delete" };

    expect(() => rules("candidate")).toThrow(/must be a list/u);
    expect(() => rules([null])).toThrow(/must be \{ recordType/u);
    expect(() => rule({ ...base, kind: "Bad-Kind" })).toThrow(/kind must be/u);
    expect(() => rules([base, base])).toThrow(/used by an earlier rule/u);
    expect(() => rule({ ...base, keep: "" })).toThrow(/keep must be/u);
    expect(() => rule({ ...base, unless: "true" })).toThrow(
      /unless must be a condition/u,
    );
    expect(() => rule({ ...base, from: 7 })).toThrow(/from must be/u);
    expect(() => rule({ ...base, from: "activity" })).toThrow(
      /needs the activities block/u,
    );
    expect(() => rule({ ...base, set: { name: "Anonymized" } })).toThrow(
      /only applies to action "anonymize"/u,
    );
    expect(() =>
      rule({ recordType: "candidate", action: "anonymize", set: {} }),
    ).toThrow(/must name at least one column/u);
    expect(() =>
      rule({ recordType: "candidate", action: "anonymize", set: "x" }),
    ).toThrow(/set must be \{ column: value \}/u);
    expect(() =>
      rule({ recordType: "candidate", action: "anonymize", set: { Name: 1 } }),
    ).toThrow(/lowercase column name/u);
  });

  it("refuses applications as a source without a hiring candidate", () => {
    const blocks = ["memberships", "permissions", "data-lifecycle"];

    const modules: AnyBlocksConfig = {
      "data-lifecycle": {
        options: {
          recordRetention: [
            { recordType: "candidate", action: "delete", from: "applications" },
          ],
        },
      },
    };

    expect(() =>
      renderBlocks(blocks, {
        modules,
        subjects: withBlockSubjects(SUBJECTS, blocks, modules),
      }),
    ).toThrow(/needs a managed hiring block/u);
  });

  it("counts from a column or an expression on the row", () => {
    const sql = sqlOf({
      ...MODULES,
      "data-lifecycle": {
        options: {
          recordRetention: [
            {
              recordType: "candidate",
              action: "delete",
              from: "created_at",
              kind: "first",
            },
          ],
        },
      },
    });

    expect(sql).toContain("r.created_at");

    const expression = sqlOf({
      ...MODULES,
      "data-lifecycle": {
        options: {
          recordRetention: [
            {
              recordType: "candidate",
              action: "delete",
              from: { sql: "{row}.legal_hold_until" },
              unless: "{row}.email is not null",
            },
          ],
        },
      },
    });

    expect(expression).toContain("(r.legal_hold_until)");
    expect(expression).toContain(
      "and not coalesce((r.email is not null), false)",
    );
  });

  it("renders an empty function without rules", () => {
    const sql = sqlOf({ hiring: MODULES["hiring"]! });

    expect(sql).toContain("function better_supabase.apply_record_retention(");
    expect(sql).not.toContain("v_rec record");
  });
});

describe("record retention on a contacts person", () => {
  const blocks = [
    "memberships",
    "permissions",
    "activities",
    "contacts",
    "data-lifecycle",
  ];

  const modules: AnyBlocksConfig = {
    "data-lifecycle": {
      options: {
        recordRetention: [
          { recordType: "person", action: "anonymize", keep: "2 years" },
        ],
      },
    },
  };

  const rendered = renderBlocks(blocks, {
    modules,
    subjects: withBlockSubjects({}, blocks, modules),
  });

  const sql = rendered
    .map((file) => file.contents)
    .join("\n")
    .replaceAll('"', "");

  it("blanks the person's columns and removes their identifiers", () => {
    expect(sql).toContain(
      "update better_supabase.people r set name = 'Anonymized', given_name = null",
    );
    expect(sql).toContain("metadata = '{}'::jsonb");
    expect(sql).toContain("delete from better_supabase.person_identities x");
  });

  it("counts from the person's last change or linked activity", () => {
    expect(sql).toContain(
      "greatest(r.updated_at, (select max(coalesce(a.done_at, a.created_at))",
    );
  });
});

describe("record retention on a contacts person in PGlite", BOOT, () => {
  it("anonymizes a person without contact for the period and keeps a recent one", async () => {
    const blocks = [
      "memberships",
      "permissions",
      "activities",
      "contacts",
      "data-lifecycle",
    ];

    const modules: AnyBlocksConfig = {
      "data-lifecycle": {
        options: {
          recordRetention: [
            { recordType: "person", action: "anonymize", keep: "2 years" },
          ],
        },
      },
    };

    const rendered = renderBlocks(blocks, {
      modules,
      subjects: withBlockSubjects({}, blocks, modules),
    });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...rendered
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...rendered
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        `set session_replication_role = replica;
insert into better_supabase.people (id, tenant_id, name, email, lifecycle, created_at, updated_at) values
  ('${DUE}', '${TENANT}', 'Ada Lovelace', 'ada@example.com', 'lead', now() - interval '3 years', now() - interval '3 years'),
  ('${RECENT}', '${TENANT}', 'Cy Young', 'cy@example.com', 'lead', now() - interval '3 years', now() - interval '3 years');
insert into better_supabase.person_identities (tenant_id, person_id, channel, address)
values ('${TENANT}', '${DUE}', 'email', 'ada@example.com');
insert into better_supabase.activities (id, tenant_id, type, title, created_at)
values ('55555555-5555-4555-8555-555555555555', '${TENANT}', 'call', 'Call', now() - interval '1 month');
insert into better_supabase.activity_subjects (tenant_id, activity_id, subject_type, subject_id)
values ('${TENANT}', '55555555-5555-4555-8555-555555555555', 'person', '${RECENT}');
set session_replication_role = origin;`,
        `do $$
declare
  v_result jsonb;
begin
  ${SERVICE}
  v_result := better_supabase.apply_record_retention(100);
  if v_result -> 'applied' <> '{"person": 1}'::jsonb then
    raise exception 'returned %', v_result;
  end if;
  if (select name || coalesce(email, '-') from better_supabase.people where id = '${DUE}') <> 'Anonymized-'
    or exists (select 1 from better_supabase.person_identities)
    or (select name from better_supabase.people where id = '${RECENT}') <> 'Cy Young' then
    raise exception 'people %', (select jsonb_agg(to_jsonb(p)) from better_supabase.people p);
  end if;
  if (select details -> 'removed' from better_supabase.retention_log) <> '{"better_supabase.person_identities": 1}'::jsonb then
    raise exception 'evidence %', (select jsonb_agg(to_jsonb(l)) from better_supabase.retention_log l);
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});

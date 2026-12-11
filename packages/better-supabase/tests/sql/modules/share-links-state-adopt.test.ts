import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { SubjectsConfig } from "../../../src/config/index.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

// options.stateSubjectType over an app's per-user state table of one subject
// type: no subject type column, a uuid node column and a tenant the block
// fills from the record's tenant.
const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const NODE = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const APP = `
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table public.file_nodes (
  id uuid primary key,
  organization_id uuid not null
);

create table public.file_node_user_state (
  organization_id uuid not null,
  node_id uuid not null references public.file_nodes (id) on delete cascade,
  user_id uuid not null,
  starred_at timestamptz,
  last_opened_at timestamptz,
  primary key (node_id, user_id)
);
`;

const SUBJECTS: SubjectsConfig = {
  file_node: { table: "public.file_nodes", idType: "uuid" },
};

const STATE: AnyBlocksConfig = {
  "share-links": {
    options: { stateSubjectType: "file_node" },
    tables: { state: "public.file_node_user_state" },
    columns: {
      state: {
        subjectType: null,
        subjectId: "node_id",
        recordTenant: "organization_id",
      },
    },
  },
};

const LAYOUT = {
  modules: STATE,
  subjects: SUBJECTS,
  ownTables: { "public.file_node_user_state": "app.sql" },
};

const sqlOf = (modules: AnyBlocksConfig, names = ["subjects", "share-links"]) =>
  renderBlocks(names, { ...LAYOUT, modules })
    .map((file) => file.contents)
    .join("\n");

describe("a per-user state table of one subject type, rendered", () => {
  it("writes the node and tenant columns and leaves the subject type out", () => {
    const sql = sqlOf(STATE);

    expect(sql).toContain(`if set_user_state.subject_type = 'file_node' then`);
    expect(sql).toContain('on conflict ("node_id", "user_id")');
    expect(sql).not.toContain(
      '"public"."file_node_user_state" ("subject_type"',
    );
    expect(sql).not.toMatch(/create table[^;]*file_node_user_state/u);
  });

  it("keeps the keyed table by default", () => {
    const sql = sqlOf({});

    expect(sql).toContain(
      'on conflict ("subject_type", "subject_id", "user_id")',
    );
  });

  it("refuses the option over the block's own table or with a subject type column", () => {
    expect(() =>
      sqlOf({ "share-links": { options: { stateSubjectType: "file_node" } } }),
    ).toThrow(/needs your own state table/u);
    expect(() =>
      sqlOf({
        "share-links": {
          options: { stateSubjectType: "file_node" },
          tables: { state: "public.file_node_user_state" },
        },
      }),
    ).toThrow(/map columns.state.subjectType to null/u);
  });

  it("reads and writes the table from drive and search", () => {
    const sql = sqlOf(STATE, ["subjects", "share-links", "drive", "search"]);

    expect(sql).toContain(
      `select 'file_node', s."node_id"::text, s."starred_at", s."last_opened_at"`,
    );
    expect(sql).toContain("if search_star.subject_type = 'file_node' then");
    expect(sql).toMatch(
      /delete from "public"\."file_node_user_state" ps where '[a-z_]+' = 'file_node' and ps\."node_id" = better_supabase\.try_column_type/u,
    );
  });

  it("refuses a tenant column for a record type without a tenant", () => {
    expect(() =>
      renderBlocks(["subjects", "share-links"], {
        ...LAYOUT,
        subjects: { other: { table: "public.file_nodes", idType: "uuid" } },
      }),
    ).toThrow(/config.recordTypes.file_node, which needs a tenant column/u);
  });
});

describe(
  "a per-user state table of one subject type",
  { timeout: 60_000 },
  () => {
    it("stores stars and opens of its type with the record's tenant", async () => {
      const files = renderBlocks(["subjects", "share-links"], LAYOUT);

      await using stack = await liteStack({
        driver: "pglite",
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
          `insert into public.file_nodes (id, organization_id) values ('${NODE}', '${TENANT}');`,
          `do $$
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform better_supabase.set_user_state('file_node', '${NODE}', true);
  perform better_supabase.set_user_state('file_node', '${NODE}', false);
  perform better_supabase.set_user_state('thread', '${NODE}', true);
  if (select count(*) from public.file_node_user_state) <> 1
    or (select organization_id from public.file_node_user_state) <> '${TENANT}'
    or (select starred_at from public.file_node_user_state) is not null
    or (select last_opened_at from public.file_node_user_state) is null then
    raise exception 'state %', (select jsonb_agg(to_jsonb(s)) from public.file_node_user_state s);
  end if;
end;
$$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    });
  },
);

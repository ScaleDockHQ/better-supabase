import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "55555555-5555-4555-8555-555555555555";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";
const CONTACT = "a1111111-1111-4111-8111-111111111111";
const TASK = "b1111111-1111-4111-8111-111111111111";
const EVENT = "c1111111-1111-4111-8111-111111111111";
const FOREIGN_TASK = "b2222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const TABLES = ["contacts", "tasks", "calendar_events"]
  .map(
    (table) =>
      `create table public.${table} (id uuid primary key, organization_id uuid not null);`,
  )
  .join("\n");

const BLOCKS: AnyBlocksConfig = {
  relations: {
    on: {
      contact: { table: "public.contacts", idType: "uuid" },
      task: { table: "public.tasks", idType: "uuid" },
      calendar_event: {
        table: "public.calendar_events",
        idType: "uuid",
        cascade: true,
      },
    },
    options: {
      kinds: {
        site_contact: {
          inverse: "site_contact_for",
          types: { source: ["task"], target: ["contact"] },
        },
        participant: {
          types: [
            { source: ["contact"], target: ["calendar_event"] },
            { source: ["task"], target: ["calendar_event"] },
          ],
        },
        // A member holds neither key; an owner's wildcard holds both.
        audited: {
          inverse: "audited_by",
          permissions: { read: "audits.read", manage: "audits.link" },
        },
        // A member holds calendar.write by default, but not relations.manage.
        planned: { permissions: { manage: "calendar.write" } },
      },
    },
  },
};

const SEED = `
insert into auth.users (id) values ('${ALICE}'), ('${BOB}');
insert into better_supabase.organizations (id, name, slug) values
  ('${TENANT}', 'Acme', 'acme'), ('${OTHER}', 'Other', 'other');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${ALICE}', 'owner'), ('${TENANT}', '${BOB}', 'member');
insert into public.contacts (id, organization_id) values ('${CONTACT}', '${TENANT}');
insert into public.tasks (id, organization_id) values
  ('${TASK}', '${TENANT}'), ('${FOREIGN_TASK}', '${OTHER}');
insert into public.calendar_events (id, organization_id) values ('${EVENT}', '${TENANT}');
`;

const as = (
  user: string,
): string => `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const link = (
  kind: string,
  [sourceType, sourceId]: readonly [string, string],
  [targetType, targetId]: readonly [string, string],
  tenant = TENANT,
): string =>
  `link('${tenant}', '${kind}', '${sourceType}', '${sourceId}', '${targetType}', '${targetId}', null)`;

const expectHint = (call: string, expected: string): string =>
  `begin
    perform better_supabase.${call};
    raise exception 'no error' using hint = 'NONE';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${expected}' then
      raise exception 'expected ${expected}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

const assert = (condition: string, message: string): string =>
  `if not (${condition}) then raise exception '${message}: %', v_out; end if;`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(
    ["relations", "memberships", "permissions", "organizations"],
    { modules: BLOCKS },
  );

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      TABLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      SEED,
      "grant usage on schema auth to authenticated;",
      `do $$
declare
  v_out jsonb;
  v_hint text;
begin
  ${as(ALICE)}
  ${check}
end;
$$;`,
    ],
  });

  expect(stack.url).not.toBe("");
}

const contact = ["contact", CONTACT] as const;
const task = ["task", TASK] as const;
const event = ["calendar_event", EVENT] as const;

describe("relations with roles between record types", BOOT, () => {
  it("links once per role and refuses unknown roles and pairs", async () => {
    await run(`
  v_out := better_supabase.${link("site_contact_for", contact, task)};
  ${assert("(v_out ->> 'created')::boolean and v_out ->> 'kind' = 'site_contact' and v_out ->> 'sourceType' = 'task'", "first link")}
  v_out := better_supabase.${link("site_contact", task, contact)};
  ${assert("not (v_out ->> 'created')::boolean", "a duplicate stores nothing")}
  ${assert("(select count(*) from better_supabase.relations) = 1", "one row")}
  ${expectHint(link("billing_contact", task, contact), "RELATION_KIND_UNKNOWN")}
  ${expectHint(link("site_contact", contact, task), "RELATION_TYPE_NOT_ALLOWED")}
  ${expectHint(link("participant", contact, task), "RELATION_TYPE_NOT_ALLOWED")}
  v_out := better_supabase.${link("participant", task, event)};
  ${assert("(v_out ->> 'created')::boolean", "the second pair")}`);
  });

  it("refuses another organization and its records", async () => {
    await run(`
  ${expectHint(link("site_contact", task, contact, OTHER), "RELATION_FORBIDDEN")}
  ${expectHint(link("site_contact", ["task", FOREIGN_TASK], contact), "RELATION_SUBJECT_FORBIDDEN")}
  ${assert("(select count(*) from better_supabase.relations) = 0", "nothing stored")}`);
  });

  it("lists a record's links from both sides, by role, as the caller", async () => {
    await run(`
  perform better_supabase.${link("site_contact", task, contact)};
  perform better_supabase.${link("participant", contact, event)};
  execute 'set local role authenticated';
  v_out := better_supabase.relations_of('${TENANT}', 'contact', '${CONTACT}', null);
  ${assert("jsonb_array_length(v_out) = 2", "both links of the contact")}
  v_out := better_supabase.relations_of('${TENANT}', 'contact', '${CONTACT}', 'site_contact_for');
  ${assert(`jsonb_array_length(v_out) = 1 and v_out -> 0 ->> 'direction' = 'in' and v_out -> 0 ->> 'subjectId' = '${TASK}'`, "the inbound role")}
  v_out := better_supabase.relations_of('${TENANT}', 'task', '${TASK}', 'site_contact');
  ${assert(`jsonb_array_length(v_out) = 1 and v_out -> 0 ->> 'direction' = 'out' and v_out -> 0 ->> 'subjectId' = '${CONTACT}'`, "the outbound role")}
  v_out := better_supabase.relations_of('${OTHER}', 'task', '${TASK}', null);
  ${assert("jsonb_array_length(v_out) = 0", "no rows in another organization")}
  reset role;`);
  });

  it("checks a kind's own keys to link, unlink and read", async () => {
    const unlink = link("audited_by", contact, task)
      .replace(/^link/, "unlink")
      .replace(/, null\)$/, ")");

    await run(`
  perform better_supabase.${link("audited", task, contact)};
  perform better_supabase.${link("site_contact", task, contact)};
  ${as(BOB)}
  ${expectHint(link("audited", task, event), "RELATION_FORBIDDEN")}
  ${expectHint(unlink, "RELATION_FORBIDDEN")}
  ${expectHint(link("participant", task, event), "RELATION_FORBIDDEN")}
  v_out := better_supabase.${link("planned", task, event)};
  ${assert("(v_out ->> 'created')::boolean", "the manage key of the kind")}
  execute 'set local role authenticated';
  v_out := better_supabase.relations_of('${TENANT}', 'task', '${TASK}', null);
  ${assert(`jsonb_array_length(v_out) = 2 and not v_out @> '[{"kind": "audited"}]'`, "the audited link is hidden")}
  ${as(ALICE)}
  v_out := better_supabase.relations_of('${TENANT}', 'task', '${TASK}', null);
  ${assert("jsonb_array_length(v_out) = 3", "the owner sees every link")}
  reset role;`);
  });

  it("deletes a cascading record's links", async () => {
    await run(`
  perform better_supabase.${link("participant", contact, event)};
  delete from public.calendar_events where id = '${EVENT}';
  ${assert("(select count(*) from better_supabase.relations) = 0", "the link went with the event")}`);
  });
});

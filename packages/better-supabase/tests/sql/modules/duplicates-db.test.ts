import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const B = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";
const C = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const D = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;

create table public.customers (
  id uuid primary key,
  organization_id uuid not null,
  name text not null,
  email text,
  phone text
);

create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  customer_id uuid not null references public.customers (id),
  number text not null
);
`;

const BLOCKS: AnyBlocksConfig = {
  duplicates: {
    on: {
      customer: {
        table: "public.customers",
        match: { email: "email", phone: "phone", name: "name" },
        references: ["public.invoices.customer_id"],
        fill: ["phone"],
      },
    },
  },
  reactions: { on: { customer: { table: "public.customers" } } },
};

const SEED = `
insert into auth.users (id) values ('${ALICE}'), ('${BOB}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${ALICE}', 'owner'), ('${TENANT}', '${BOB}', 'member');
insert into public.customers (id, organization_id, name, email, phone) values
  ('${A}', '${TENANT}', 'Piet Jansen', 'piet@example.nl', null),
  ('${B}', '${TENANT}', 'piet jansen', ' PIET@example.nl ', '06-12345678'),
  ('${C}', '${TENANT}', 'Marie de Vries', 'marie@example.nl', '+31 6 98765432'),
  ('${D}', '${TENANT}', 'Jansen, Piet', 'p.jansen@example.nl', '+31 6 1234 5678');
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(
    ["memberships", "permissions", "organizations", "reactions", "duplicates"],
    { modules: BLOCKS },
  );

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      SEED,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

/** A block that passes when `body` raises with `hint`. */
const refuses = (body: string, hint: string): string => `
  begin
    ${body}
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

const PAIR = (a: string, b: string): string =>
  `x.record_a = '${a}' and x.record_b = '${b}'`;

describe("duplicate detection and merge", BOOT, () => {
  it("scans by the match keys, and a dismissed pair stays hidden", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
  v_found jsonb;
  v_id uuid;
  v_page jsonb;
  v_next jsonb;
begin
  ${as(ALICE)}
  v_found := better_supabase.scan_duplicates('${TENANT}');
  if (v_found ->> 'added')::integer <> 5 or (select count(*) from better_supabase.duplicate_candidates) <> 3 then
    raise exception 'first scan added %', v_found;
  end if;
  -- Piet appears three times: the email and phone agree for two, the name for all.
  if (select reasons from better_supabase.duplicate_candidates x where ${PAIR(A, B)}) <> array['email', 'name'] then
    raise exception 'A and B agree on %', (select reasons from better_supabase.duplicate_candidates x where ${PAIR(A, B)});
  end if;
  if (select reasons from better_supabase.duplicate_candidates x where ${PAIR(B, D)}) <> array['name', 'phone'] then
    raise exception 'B and D agree on %', (select reasons from better_supabase.duplicate_candidates x where ${PAIR(B, D)});
  end if;
  if exists (select 1 from better_supabase.duplicate_candidates x where x.record_a = '${C}' or x.record_b = '${C}') then
    raise exception 'Marie matched somebody';
  end if;
  if (better_supabase.scan_duplicates('${TENANT}', 'customer') ->> 'added')::integer <> 0 then
    raise exception 'a second scan queued pairs again';
  end if;
  v_id := (select x.id from better_supabase.duplicate_candidates x where ${PAIR(A, D)});
  if better_supabase.dismiss_duplicate(v_id) ->> 'status' <> 'rejected' then
    raise exception 'dismiss did not reject';
  end if;
  if jsonb_array_length(better_supabase.list_duplicate_candidates('${TENANT}') -> 'items') <> 2 then
    raise exception 'a dismissed pair still lists as open';
  end if;
  -- One pair a page: the cursor of the first page leads to the second, and the
  -- second is the last.
  v_page := better_supabase.list_duplicate_candidates('${TENANT}', page_size => 1);
  if jsonb_array_length(v_page -> 'items') <> 1 or v_page ->> 'nextCursor' is null then
    raise exception 'the first page is %', v_page;
  end if;
  v_next := better_supabase.list_duplicate_candidates('${TENANT}', page_size => 1, cursor => v_page ->> 'nextCursor');
  if jsonb_array_length(v_next -> 'items') <> 1 or v_next -> 'items' -> 0 ->> 'id' = v_page -> 'items' -> 0 ->> 'id' then
    raise exception 'the second page is %', v_next;
  end if;
  if jsonb_array_length(better_supabase.list_duplicate_candidates('${TENANT}', page_size => 1, cursor => v_next ->> 'nextCursor') -> 'items') <> 0 then
    raise exception 'a page after the last pair is not empty';
  end if;
  if better_supabase.list_duplicate_candidates('${TENANT}', page_size => 3) ->> 'nextCursor' is not null then
    raise exception 'a short last page has a nextCursor';
  end if;
  ${refuses(`perform better_supabase.list_duplicate_candidates('${TENANT}', cursor => 'nope');`, "DUPLICATE_CURSOR_INVALID")}
  if jsonb_array_length(better_supabase.list_duplicate_candidates('${TENANT}', 'customer', 'rejected') -> 'items') <> 1 then
    raise exception 'the dismissed pair is not listed as rejected';
  end if;
  if (better_supabase.scan_duplicates('${TENANT}') ->> 'added')::integer <> 0 then
    raise exception 'a scan reopened the dismissed pair';
  end if;
  ${refuses(`perform better_supabase.dismiss_duplicate(v_id);`, "DUPLICATE_CANDIDATE_CLOSED")}
  ${refuses(`perform better_supabase.scan_duplicates('${TENANT}', 'invoice');`, "DUPLICATE_SUBJECT_UNSUPPORTED")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("merges a candidate and moves invoices, reactions and filled columns to the survivor", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
  v_merge jsonb;
  v_id uuid;
begin
  ${as(ALICE)}
  perform better_supabase.scan_duplicates('${TENANT}');
  insert into public.invoices (organization_id, customer_id, number) values ('${TENANT}', '${B}', 'F-1'), ('${TENANT}', '${A}', 'F-2');
  insert into better_supabase.reactions (tenant_id, subject_type, subject_id, actor, emoji)
    values ('${TENANT}', 'customer', '${B}', 'user:${ALICE}', '👍');
  v_id := (select x.id from better_supabase.duplicate_candidates x where ${PAIR(A, B)});
  ${refuses(`perform better_supabase.merge_duplicate_candidate(v_id, '${C}');`, "DUPLICATE_MERGE_INVALID")}
  v_merge := better_supabase.merge_duplicate_candidate(v_id, '${A}');
  if v_merge ->> 'survivorId' <> '${A}' or v_merge ->> 'mergedId' <> '${B}' or v_merge -> 'snapshot' ->> 'name' <> 'piet jansen' then
    raise exception 'merge returned %', v_merge;
  end if;
  if exists (select 1 from public.customers where id = '${B}') then
    raise exception 'the merged customer is still there';
  end if;
  if (select count(*) from public.invoices where customer_id = '${A}') <> 2 then
    raise exception 'the invoices did not follow the survivor';
  end if;
  if (select phone from public.customers where id = '${A}') <> '06-12345678' then
    raise exception 'the survivor did not take the phone';
  end if;
  if (select subject_id from better_supabase.reactions where actor = 'user:${ALICE}') <> '${A}' then
    raise exception 'the reaction did not follow the survivor';
  end if;
  if (select status from better_supabase.duplicate_candidates x where ${PAIR(A, B)}) <> 'merged' then
    raise exception 'the merged pair was not closed';
  end if;
  if (select status from better_supabase.duplicate_candidates x where ${PAIR(B, D)}) <> 'stale' then
    raise exception 'a pair naming the merged record did not go stale';
  end if;
  if better_supabase.resolve_merged_record('${TENANT}', 'customer', '${B}') ->> 'subjectId' <> '${A}'
    or (better_supabase.resolve_merged_record('${TENANT}', 'customer', '${B}') ->> 'merged')::boolean is not true then
    raise exception 'the merged id did not resolve to the survivor';
  end if;
  if (better_supabase.resolve_merged_record('${TENANT}', 'customer', '${C}') ->> 'merged')::boolean then
    raise exception 'an untouched record resolved as merged';
  end if;
  if jsonb_array_length(better_supabase.list_duplicate_merges('${TENANT}') -> 'items') <> 1
    or better_supabase.list_duplicate_merges('${TENANT}', 'customer') -> 'items' -> 0 -> 'snapshot' ->> 'email' <> ' PIET@example.nl '
    or better_supabase.list_duplicate_merges('${TENANT}') ->> 'nextCursor' is not null then
    raise exception 'the merge is not listed with its snapshot';
  end if;
  -- A second merge folds the survivor into another record; B still resolves to the end.
  perform better_supabase.merge_duplicates('${TENANT}', 'customer', '${D}', '${A}');
  if better_supabase.resolve_merged_record('${TENANT}', 'customer', '${B}') ->> 'subjectId' <> '${D}' then
    raise exception 'the redirect did not follow the second merge: %', better_supabase.resolve_merged_record('${TENANT}', 'customer', '${B}');
  end if;
  ${refuses(`perform better_supabase.merge_duplicates('${TENANT}', 'customer', '${C}', '${B}');`, "DUPLICATE_ALREADY_MERGED")}
  ${refuses(`perform better_supabase.merge_duplicates('${TENANT}', 'customer', '${C}', '${C}');`, "DUPLICATE_MERGE_INVALID")}
  ${refuses(`perform better_supabase.merge_duplicates('${TENANT}', 'customer', '${C}', '${A}');`, "DUPLICATE_ALREADY_MERGED")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a member without duplicates.merge", async () => {
    await expect(
      run(`do $$
declare
  v_hint text;
  v_id uuid;
begin
  ${as(ALICE)}
  perform better_supabase.scan_duplicates('${TENANT}');
  v_id := (select x.id from better_supabase.duplicate_candidates x where ${PAIR(A, B)});
  ${as(BOB)}
  ${refuses(`perform better_supabase.merge_duplicates('${TENANT}', 'customer', '${A}', '${B}');`, "DUPLICATE_FORBIDDEN")}
  ${refuses(`perform better_supabase.merge_duplicate_candidate(v_id, '${A}');`, "DUPLICATE_CANDIDATE_NOT_FOUND")}
  ${refuses(`perform better_supabase.scan_duplicates('${TENANT}');`, "DUPLICATE_FORBIDDEN")}
  ${refuses(`perform better_supabase.list_duplicate_candidates('${TENANT}');`, "DUPLICATE_FORBIDDEN")}
  ${refuses(`perform better_supabase.dismiss_duplicate(v_id);`, "DUPLICATE_CANDIDATE_NOT_FOUND")}
  ${refuses(`perform better_supabase.resolve_merged_record('${TENANT}', 'customer', '${B}');`, "DUPLICATE_FORBIDDEN")}
  ${refuses(`perform better_supabase.list_duplicate_merges('${TENANT}');`, "DUPLICATE_FORBIDDEN")}
  if not exists (select 1 from public.customers where id = '${B}') then
    raise exception 'a refused merge removed a record';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const STAFF = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const CAR = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";

const SETUP = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member') on conflict do nothing;
insert into better_supabase.booking_resources (id, tenant_id, name, kind) values
  ('${STAFF}', '${TENANT}', 'Mechanic', 'staff'), ('${CAR}', '${TENANT}', 'Courtesy Yaris', 'loan_car');
`;

const strip = (sql: string): string =>
  sql
    .replaceAll(
      /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
      "",
    )
    .replaceAll(
      /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
      "",
    )
    .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, "");

const files = renderBlocks(["organizations", "bookings"]).map((file) => ({
  ...file,
  contents: strip(file.contents),
}));

const check = (body: string): string => `do $$
declare
  v_pencil jsonb;
  v_car jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

const expectHint = (call: string, hint: string): string => `
  begin
    perform ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;`;

describe("pencil bookings and loan cars", () => {
  it("declares the tables and functions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("booking_pencils");
    expect(sql).toContain("booking_loan_cars");
    expect(sql).toContain("confirm_booking_pencil");
  });

  it(
    "pencils a slot, releases it once, and refuses to confirm without a service",
    { timeout: 120_000 },
    async () => {
      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          SETUP,
          ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
        ],
        seed: [
          ...files.filter((f) => f.kind === "data").map((f) => f.contents),
          ALLOW,
          check(`
  v_pencil := better_supabase.create_booking_pencil('${TENANT}', jsonb_build_object('resourceId', '${STAFF}',
    'startsAt', '2027-04-01T09:00:00Z', 'endsAt', '2027-04-01T11:00:00Z', 'sourceType', 'deal', 'sourceId', 'd1',
    'customerName', 'Jansen', 'expiresAt', '2027-03-20T00:00:00Z'));
  if v_pencil ->> 'status' <> 'pencil' or (v_pencil ->> 'overlaps')::integer <> 0 then raise exception 'create: %', v_pencil; end if;
  ${expectHint(`better_supabase.confirm_booking_pencil((v_pencil ->> 'id')::uuid)`, "BOOKING_PENCIL_INVALID")}
  if jsonb_array_length(better_supabase.list_booking_pencils('${TENANT}', 'pencil', 'deal', 'd1')) <> 1 then raise exception 'list'; end if;
  v_pencil := better_supabase.release_booking_pencil((v_pencil ->> 'id')::uuid);
  if v_pencil ->> 'status' <> 'released' then raise exception 'release: %', v_pencil; end if;
  ${expectHint(`better_supabase.release_booking_pencil((v_pencil ->> 'id')::uuid)`, "BOOKING_PENCIL_CLOSED")}
  ${expectHint(`better_supabase.create_booking_pencil('${TENANT}', jsonb_build_object('resourceId', '${STAFF}', 'startsAt', '2027-04-01T11:00:00Z', 'endsAt', '2027-04-01T09:00:00Z'))`, "BOOKING_PENCIL_INVALID")}
  v_pencil := better_supabase.create_booking_pencil('${TENANT}', jsonb_build_object('resourceId', '${STAFF}',
    'startsAt', '2027-04-02T09:00:00Z', 'endsAt', '2027-04-02T11:00:00Z', 'expiresAt', '2020-01-01T00:00:00Z'));
  if better_supabase.expire_booking_pencils() <> 1 then raise exception 'expire'; end if;
  if jsonb_array_length(better_supabase.list_booking_pencils('${TENANT}', 'expired')) <> 1 then raise exception 'expired list'; end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );

  it(
    "reserves a loan car once per period and tracks mileage",
    { timeout: 120_000 },
    async () => {
      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          SETUP,
          ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
        ],
        seed: [
          ...files.filter((f) => f.kind === "data").map((f) => f.contents),
          ALLOW,
          check(`
  v_car := better_supabase.reserve_loan_car('${TENANT}', jsonb_build_object('carId', '${CAR}',
    'startsAt', '2027-04-01T09:00:00Z', 'endsAt', '2027-04-03T17:00:00Z', 'subjectType', 'work_order', 'subjectId', 'w1'));
  if v_car ->> 'status' <> 'reserved' then raise exception 'reserve: %', v_car; end if;
  ${expectHint(`better_supabase.reserve_loan_car('${TENANT}', jsonb_build_object('carId', '${CAR}', 'startsAt', '2027-04-02T09:00:00Z', 'endsAt', '2027-04-02T10:00:00Z'))`, "BOOKING_LOAN_CAR_BUSY")}
  ${expectHint(`better_supabase.reserve_loan_car('${TENANT}', jsonb_build_object('carId', '${STAFF}', 'startsAt', '2027-05-01T09:00:00Z', 'endsAt', '2027-05-02T09:00:00Z'))`, "BOOKING_LOAN_CAR_NOT_FOUND")}
  ${expectHint(`better_supabase.update_loan_car((v_car ->> 'id')::uuid, 'return', 10)`, "BOOKING_LOAN_CAR_STATE")}
  v_car := better_supabase.update_loan_car((v_car ->> 'id')::uuid, 'hand_over', 12000);
  v_car := better_supabase.update_loan_car((v_car ->> 'id')::uuid, 'return', 12150);
  if v_car ->> 'status' <> 'returned' or (v_car ->> 'mileageIn')::integer <> 12150 then raise exception 'return: %', v_car; end if;
  v_car := better_supabase.reserve_loan_car('${TENANT}', jsonb_build_object('carId', '${CAR}', 'startsAt', '2027-04-02T09:00:00Z', 'endsAt', '2027-04-02T10:00:00Z'));
  if jsonb_array_length(better_supabase.list_loan_cars('${TENANT}', null, 'work_order', 'w1')) <> 1 then raise exception 'list by subject'; end if;`),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});

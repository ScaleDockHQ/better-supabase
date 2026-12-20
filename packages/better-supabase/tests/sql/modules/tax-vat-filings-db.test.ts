import { afterAll, beforeAll, describe, it, expect } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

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

// Everyone may do everything: these tests are about the functions' SQL.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

let connection: PgliteConnection | undefined;
let scenario = 0;

/**
 * Runs `check` on the shared database, in an organization of its own, so the
 * file boots PGlite once.
 */
async function run(check: string): Promise<void> {
  scenario += 1;

  const tenant = `11111111-1111-4111-8111-${String(scenario).padStart(12, "0")}`;

  await connection?.driver.exec(check.replaceAll(TENANT, tenant));
}

const GUARD = SERVICE;

const PAYLOAD = `'{"vatReturn":{"payable":"16000"}}'::jsonb`;

const filing = (extra = "") =>
  `better_supabase.record_vat_filing('${TENANT}', 'vat-return', '2026-10-01', '2026-12-31', null, '2026-Q4', 'EUR', ${PAYLOAD}${extra})`;

describe("VAT filings on Postgres", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = render(
      [
        "organizations",
        "outbox",
        "audit",
        "subjects",
        "ledger",
        "tax",
        "accounting",
        "invoices",
      ],
      {},
    );

    await migrateLite(connection, [
      ROLES,
      ...files.filter((file) => file.kind === "schema").map((f) => f.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(ALLOW);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("numbers the filings of a period and flags a supplement", async () => {
    await expect(
      run(`do $$
declare
  v_first jsonb;
  v_second jsonb;
  v_rejected jsonb;
begin
  ${GUARD}
  v_first := ${filing(", 'dp-1', 'accepted'")};
  if v_first ->> 'sequence' <> '1' or (v_first ->> 'supplement')::boolean then raise exception 'first %', v_first; end if;
  v_second := ${filing(", 'dp-2', 'rejected'")};
  if v_second ->> 'sequence' <> '2' or not (v_second ->> 'supplement')::boolean then raise exception 'second %', v_second; end if;
  v_rejected := better_supabase.record_vat_filing('${TENANT}', 'vat-return', '2027-01-01', '2027-03-31', null, null, 'eur', ${PAYLOAD}, null, 'rejected');
  if v_rejected ->> 'currency' <> 'EUR' or v_rejected ->> 'label' <> '2027-01-01/2027-03-31' then raise exception 'defaults %', v_rejected; end if;
  v_rejected := better_supabase.record_vat_filing('${TENANT}', 'vat-return', '2027-01-01', '2027-03-31', null, null, 'EUR', ${PAYLOAD}, null, 'accepted');
  if (v_rejected ->> 'supplement')::boolean then raise exception 'a rejected filing is no earlier filing %', v_rejected; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps the kinds and legal entities apart and lists latest first", async () => {
    await expect(
      run(`do $$
declare
  v_list jsonb;
  v_entity uuid := gen_random_uuid();
begin
  ${GUARD}
  perform ${filing()};
  perform better_supabase.record_vat_filing('${TENANT}', 'icp', '2026-10-01', '2026-12-31', null, null, 'EUR', '{"icp":{}}'::jsonb);
  if (better_supabase.record_vat_filing('${TENANT}', 'vat-return', '2026-10-01', '2026-12-31', v_entity, null, 'EUR', ${PAYLOAD}) ->> 'sequence') <> '1' then
    raise exception 'another entity starts at 1';
  end if;
  perform better_supabase.record_vat_filing('${TENANT}', 'vat-return', '2027-01-01', '2027-03-31', null, null, 'EUR', ${PAYLOAD});
  v_list := better_supabase.list_vat_filings('${TENANT}');
  if jsonb_array_length(v_list) <> 4 or v_list -> 0 ->> 'periodStart' <> '2027-01-01' then raise exception 'order %', v_list; end if;
  if jsonb_array_length(better_supabase.list_vat_filings('${TENANT}', 'icp')) <> 1 then raise exception 'kind filter'; end if;
  if jsonb_array_length(better_supabase.list_vat_filings('${TENANT}', null, v_entity)) <> 1 then raise exception 'entity filter'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses an unknown kind, status, period, currency and payload", async () => {
    for (const bad of [
      `'other', '2026-10-01', '2026-12-31', null, null, 'EUR', ${PAYLOAD}`,
      `'vat-return', '2026-12-31', '2026-10-01', null, null, 'EUR', ${PAYLOAD}`,
      `'vat-return', '2026-10-01', '2026-12-31', null, null, 'EURO', ${PAYLOAD}`,
      `'vat-return', '2026-10-01', '2026-12-31', null, null, 'EUR', '[]'::jsonb`,
      `'vat-return', '2026-10-01', '2026-12-31', null, null, 'EUR', ${PAYLOAD}, null, 'done'`,
    ]) {
      await expect(
        run(`do $$
begin
  ${GUARD}
  perform better_supabase.record_vat_filing('${TENANT}', ${bad});
end;
$$;`),
      ).rejects.toThrow(
        /kind is|status is|period with|three letter|payload holds/,
      );
    }
  });

  it("is guarded by tax.manage and tax.read for callers", async () => {
    await expect(
      run(`do $$
begin
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"22222222-2222-4222-8222-222222222222"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
    returns boolean language sql stable as $f$ select false $f$;
  perform ${filing()};
end;
$$;`),
    ).rejects.toThrow(/not allowed to record VAT filings/);

    await connection?.driver.exec(ALLOW);
  });
});

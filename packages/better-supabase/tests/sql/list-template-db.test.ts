import { describe, expect, it } from "vitest";

import type { LiteLayout } from "../support/lite-layouts.ts";

import { filterFirst, filterFlag } from "../../src/sql/list-template.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { liteLayouts } from "../support/lite-layouts.ts";

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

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

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const layoutOf = (blocks: readonly string[]): LiteLayout => {
  const files = renderBlocks(blocks, {});

  return {
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: files
      .filter((file) => file.kind === "data")
      .map((file) => file.contents),
  };
};

const NO_BLOCKS: readonly string[] = [];
const INVOICES: readonly string[] = ["invoices"];

// One database per layout for the file; each check is rolled back.
const db = liteLayouts([layoutOf(NO_BLOCKS), layoutOf(INVOICES)]);

const onPostgres = (blocks: readonly string[], check: string): Promise<void> =>
  db.run(layoutOf(blocks), check);

describe("an empty list filter on Postgres", BOOT, () => {
  it("reads no first value from an empty list, and the first value from a list or a scalar", async () => {
    const first = (filters: string, expected: string): string => `
  v_filters := '${filters}';
  if ${filterFirst("due")} is distinct from ${expected} then
    raise exception 'first of %: %', v_filters, ${filterFirst("due")};
  end if;`;

    const flag = (filters: string, expected: boolean): string => `
  v_filters := '${filters}';
  if ${filterFlag("mine")} is distinct from ${String(expected)} then
    raise exception 'flag of %: %', v_filters, ${filterFlag("mine")};
  end if;`;

    await expect(
      onPostgres(
        NO_BLOCKS,
        `do $$
declare
  v_filters jsonb;
begin
${[
  first('{"due": []}', "null"),
  first("{}", "null"),
  first('{"due": null}', "null"),
  first('{"due": ""}', "null"),
  first('{"due": [""]}', "null"),
  first('{"due": "2026-01-01"}', "'2026-01-01'"),
  first('{"due": ["2026-01-01", "2026-02-01"]}', "'2026-01-01'"),
  first('{"due": 7}', "'7'"),
  flag('{"mine": []}', false),
  flag('{"mine": true}', true),
  flag('{"mine": [true]}', true),
].join("")}
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("lists the same rows for a filter of [] as for no filter", async () => {
    const invoice = (title: string): string =>
      `perform better_supabase.create_invoice('${TENANT}', '{"title": "${title}", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb);`;

    await expect(
      onPostgres(
        INVOICES,
        `do $$
declare
  v_all jsonb;
  v_empty jsonb;
begin
  ${SERVICE}
  ${invoice("First")}
  ${invoice("Second")}
  v_all := better_supabase.page_invoices('${TENANT}', '{}');
  if jsonb_array_length(v_all) <> 2 then
    raise exception 'no filter: %', v_all;
  end if;
  v_empty := better_supabase.page_invoices('${TENANT}', '{"subjectId": []}');
  if v_empty is distinct from v_all then
    raise exception 'subjectId []: %', v_empty;
  end if;
  v_empty := better_supabase.page_invoices('${TENANT}', '{"subjectType": [], "subjectId": [], "status": []}');
  if v_empty is distinct from v_all then
    raise exception 'every filter []: %', v_empty;
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});

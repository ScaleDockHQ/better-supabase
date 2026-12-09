import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

// The host's line table has a required column with no default.
const REQUIRED = `alter table better_supabase.invoice_lines add column line_type text not null;`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const APP_COLUMNS = {
  "better_supabase.invoice_lines": [
    { name: "line_type", type: "text not null" },
  ],
};

async function run(
  invoices: Readonly<Record<string, unknown>>,
  check: string,
): Promise<void> {
  const files = renderBlocks(["invoices", "imports"], {
    modules: {
      queue: { options: { backend: "table" } },
      invoices: { options: invoices },
    },
    appColumns: APP_COLUMNS,
  });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
      REQUIRED,
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const IMPORT = `do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  v_out := better_supabase.import_upsert_batch(v_run, 'open_item', '[
    {"key": "OI-1", "data": {"number": "OI-1", "issuedOn": "2024-03-01", "currency": "EUR", "balance": "12500"}}
  ]'::jsonb);
  if jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'errors %', v_out -> 'errors';
  end if;
  if (select l.line_type from better_supabase.invoice_lines l
      join better_supabase.invoices i on i.id = l.parent_id where i.identifier = 'OI-1') is distinct from 'opening' then
    raise exception 'the line has no line_type';
  end if;
end;
$$;`;

describe("the open_item import line", { timeout: 90_000 }, () => {
  it("fills a required line column from openItemLine.fields", async () => {
    await expect(
      run({ openItemLine: { fields: { line_type: "opening" } } }, IMPORT),
    ).resolves.toBeUndefined();
  });

  it("reports the item when the required column gets no value", async () => {
    await expect(
      run(
        {},
        IMPORT.replace(
          "raise exception 'errors %'",
          "raise exception 'refused %'",
        ),
      ),
    ).rejects.toThrow(/refused .*OI-1/);
  });

  it("refuses fields that are no line extra column", () => {
    expect(() =>
      renderBlocks(["invoices", "imports"], {
        modules: {
          invoices: { options: { openItemLine: { fields: { kind: "x" } } } },
        },
        appColumns: APP_COLUMNS,
      }),
    ).toThrow(/openItemLine.fields must be an object keyed by the columns/);
  });
});

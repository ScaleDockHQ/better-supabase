import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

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

const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$
  select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex')
$$;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$
  select sha256(convert_to(data, 'UTF8'))
$$;
`;

const APP_COLUMNS: Readonly<Record<string, string>> = {
  quote_lines:
    "alter table better_supabase.quote_lines add column task_ref text;",
  order_lines:
    "alter table better_supabase.order_lines add column task_ref text, add column discount_kind text not null default 'none';",
};

const withAppColumns = (contents: string): string =>
  Object.entries(APP_COLUMNS).reduce((text, [table, statement]) => {
    const create = new RegExp(
      String.raw`create table "better_supabase"\."${table}" \(`,
    ).exec(text);

    if (create === null) {
      return text;
    }

    let depth = 1;
    let at = create.index + create[0].length;

    for (; depth > 0 && at < text.length; at += 1) {
      depth += text[at] === "(" ? 1 : text[at] === ")" ? -1 : 0;
    }

    const end = text.indexOf(";", at) + 1;

    return `${text.slice(0, end)}\n${statement}${text.slice(end)}`;
  }, contents);

const SERVICE = `do $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', false);
  perform set_config('request.jwt.claim.role', 'service_role', false);
  perform set_config('request.jwt.claim.sub', '', false);
end;
$$;`;

describe("orders from quotes", { timeout: 60_000 }, () => {
  let connection: PgliteConnection | undefined;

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

    const files = renderBlocks(["quotes", "orders"], {
      appColumns: {
        "better_supabase.quote_lines": [{ name: "task_ref", type: "text" }],
        "better_supabase.order_lines": [
          { name: "task_ref", type: "text" },
          { name: "discount_kind", type: "text not null default 'none'" },
        ],
      },
    });

    await migrateLite(connection, [
      ROLES,
      PGCRYPTO,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => withAppColumns(file.contents)),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(SERVICE);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("keeps each line's fixed discount, unit, discount kind and app fields", async () => {
    await expect(
      connection?.driver.exec(`do $$
declare
  v_quote uuid;
  v_order jsonb;
  v_id uuid;
begin
  v_quote := (better_supabase.create_quote('${TENANT}', '{"title": "Work", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 2, "unitAmount": "50000", "taxRateBps": 2100, "discountKind": "percentage", "discountBps": 1000, "unit": "hour", "fields": {"task_ref": "T-1"}},
      {"description": "Parts", "quantity": 1, "unitAmount": "80000", "taxRateBps": 2100, "discountKind": "fixed", "discountAmount": "10000", "unit": "pcs"},
      {"description": "Fee", "quantity": 1, "unitAmount": "1000", "taxRateBps": 2100}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_quote);
  perform better_supabase.decide_quote(v_quote, 'accepted', null, 'Ann');
  v_order := better_supabase.order_from_quote(v_quote);
  v_id := (v_order ->> 'id')::uuid;
  if (select jsonb_agg(jsonb_build_array(l.discount, l.unit, l.discount_kind, l.task_ref) order by l.position)
      from better_supabase.order_lines l where l.order_id = v_id)
    <> '[[10000, "hour", "percentage", "T-1"], [10000, "pcs", "fixed", null], [0, null, "none", null]]'::jsonb
    or (select sum(l.total + l.tax) from better_supabase.order_lines l where l.order_id = v_id)
      <> (select total from better_supabase.quotes where id = v_quote) then
    raise exception 'lines %', (select jsonb_agg(l) from better_supabase.order_lines l where l.order_id = v_id);
  end if;
end;
$$;`),
    ).resolves.toBeDefined();
  });
});

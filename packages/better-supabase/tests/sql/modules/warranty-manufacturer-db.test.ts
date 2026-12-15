import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ASSET = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const ORDER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const schemaOf = (modules: readonly string[]): readonly string[] =>
  renderBlocks(modules)
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(
          /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const WARRANTY: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(["warranty"])],
  seed: [],
};

const db = liteLayouts([WARRANTY]);

const fails = (call: string, hint: string): string => `begin
    ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`;

// A manufacturer claim with labour-time codes, for the work order that did the repair.
const check = (body: string): string => `do $$
declare
  v_claim jsonb;
  v_id uuid;
  v_state text;
  v_hint text;
begin
  v_claim := better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object(
    'title', 'Gearbox noise', 'assetId', '${ASSET}', 'manufacturer', 'Importer', 'currency', 'EUR',
    'source', jsonb_build_object('type', 'work_order', 'id', '${ORDER}'),
    'lines', jsonb_build_array(
      jsonb_build_object('kind', 'part', 'description', 'Gearbox', 'amount', 90000, 'serial', 'GB-1'),
      jsonb_build_object('kind', 'labour', 'description', 'Swap gearbox', 'amount', 30000, 'labourCode', 'T-21-04', 'labourMinutes', 180))));
  v_id := (v_claim ->> 'id')::uuid;
${body}
end $$;`;

describe("manufacturer claims with labour-time codes, feedback and credits", () => {
  it("keeps the labour code, records feedback and credits the work order", async () => {
    await db.run(
      WARRANTY,
      check(`
  if v_claim -> 'lines' -> 1 ->> 'labourCode' <> 'T-21-04' or (v_claim -> 'lines' -> 1 ->> 'labourMinutes')::integer <> 180
      or v_claim ->> 'creditedAmount' <> '0' or jsonb_array_length(v_claim -> 'feedback') <> 0 then
    raise exception 'created: %', v_claim;
  end if;
  ${fails("perform better_supabase.record_warranty_feedback(v_id, 'received')", "WARRANTY_TRANSITION")}
  perform better_supabase.submit_warranty_claim(v_id);
  v_claim := better_supabase.record_warranty_feedback(v_id, 'received', null, 'MFR-9001');
  v_claim := better_supabase.record_warranty_feedback(v_id, 'in_review', 'Checking the gearbox');
  if jsonb_array_length(v_claim -> 'feedback') <> 2 or v_claim -> 'feedback' -> 1 ->> 'status' <> 'in_review'
      or v_claim ->> 'reference' <> 'MFR-9001' then
    raise exception 'feedback: %', v_claim;
  end if;
  ${fails("perform better_supabase.record_warranty_feedback(v_id, 'shrugged')", "WARRANTY_INVALID")}
  ${fails("perform better_supabase.credit_warranty_claim(v_id, 100)", "WARRANTY_CREDIT_INVALID")}
  perform better_supabase.decide_warranty_claim(v_id, 'approved', 'Covered', 100000);
  perform better_supabase.record_warranty_claim_receipt(v_id, 100000);
  v_claim := better_supabase.credit_warranty_claim(v_id, 60000, 'Parts');
  v_claim := better_supabase.credit_warranty_claim(v_id, 40000);
  if v_claim ->> 'creditedAmount' <> '100000' then
    raise exception 'credited: %', v_claim;
  end if;
  ${fails("perform better_supabase.credit_warranty_claim(v_id, 1)", "WARRANTY_CREDIT_INVALID")}
  if jsonb_array_length(better_supabase.list_warranty_credits('${TENANT}', 'work_order', '${ORDER}')) <> 2 then
    raise exception 'credits of the work order';
  end if;
  if jsonb_array_length(better_supabase.list_warranty_credits('${TENANT}', 'work_order', 'other')) <> 0 then
    raise exception 'credits of another record';
  end if;`),
    );
  });

  it("refuses a labour code on a part line and a credit without a source", async () => {
    await db.run(
      WARRANTY,
      `do $$
declare
  v_claim jsonb;
  v_state text;
  v_hint text;
begin
  ${fails(`perform better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object('title', 'Bad', 'assetId', '${ASSET}', 'manufacturer', 'Importer', 'currency', 'EUR', 'lines', jsonb_build_array(jsonb_build_object('kind', 'part', 'description', 'Gearbox', 'amount', 1, 'labourCode', 'T-1'))))`, "WARRANTY_INVALID")}
  v_claim := better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object('title', 'No source', 'assetId', '${ASSET}', 'manufacturer', 'Importer', 'currency', 'EUR', 'amount', 1000));
  perform better_supabase.submit_warranty_claim((v_claim ->> 'id')::uuid);
  perform better_supabase.decide_warranty_claim((v_claim ->> 'id')::uuid, 'approved', 'Ok');
  perform better_supabase.record_warranty_claim_receipt((v_claim ->> 'id')::uuid, 1000);
  ${fails("perform better_supabase.credit_warranty_claim((v_claim ->> 'id')::uuid, 1000)", "WARRANTY_INVALID")}
end $$;`,
    );
  });
});

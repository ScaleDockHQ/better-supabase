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

// An e-bike battery replaced under warranty, claimed from the importer.
const check = (body: string): string => `do $$
declare
  v_claim jsonb;
  v_id uuid;
  v_state text;
  v_hint text;
begin
  v_claim := better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object(
    'title', 'Battery failed after 8 months', 'assetId', '${ASSET}', 'manufacturer', 'Importer',
    'currency', 'EUR', 'reference', 'RMA-1042', 'source', jsonb_build_object('type', 'work_order', 'id', '${ORDER}'),
    'lines', jsonb_build_array(
      jsonb_build_object('kind', 'part', 'description', 'Battery 500 Wh', 'amount', 18000, 'serial', 'BAT-77'),
      jsonb_build_object('kind', 'labour', 'description', 'Diagnosis and swap', 'quantity', '0.5', 'amount', 4000))));
  v_id := (v_claim ->> 'id')::uuid;
${body}
end $$;`;

describe("warranty claim lines, partial approval and receipts", () => {
  it("totals the lines, approves part of the claim and books receipts", async () => {
    await db.run(
      WARRANTY,
      check(`
  if v_claim ->> 'amount' <> '22000' or jsonb_array_length(v_claim -> 'lines') <> 2
      or v_claim -> 'lines' -> 0 ->> 'serial' <> 'BAT-77' or v_claim ->> 'sourceId' <> '${ORDER}' then
    raise exception 'created: %', v_claim;
  end if;
  if jsonb_array_length(better_supabase.list_warranty_claims('${TENANT}', '{"sourceId": "${ORDER}"}')) <> 1 then
    raise exception 'list by source';
  end if;
  v_claim := better_supabase.set_warranty_claim_lines(v_id, jsonb_build_array(
    jsonb_build_object('kind', 'part', 'description', 'Battery 500 Wh', 'amount', 18000, 'serial', 'BAT-77')));
  if v_claim ->> 'amount' <> '18000' then
    raise exception 'set lines: %', v_claim;
  end if;
  perform better_supabase.submit_warranty_claim(v_id);
  v_claim := better_supabase.decide_warranty_claim(v_id, 'approved', 'Covered less handling', 15000);
  if v_claim ->> 'approvedAmount' <> '15000' or v_claim ->> 'receivedAmount' <> '0' then
    raise exception 'approved: %', v_claim;
  end if;
  v_claim := better_supabase.record_warranty_claim_receipt(v_id, 10000);
  v_claim := better_supabase.record_warranty_claim_receipt(v_id, 5000);
  if v_claim ->> 'receivedAmount' <> '15000' then
    raise exception 'received: %', v_claim;
  end if;
  begin
    perform better_supabase.record_warranty_claim_receipt(v_id, 1);
    raise exception 'expected WARRANTY_RECEIPT_INVALID';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from 'WARRANTY_RECEIPT_INVALID' then
      raise exception 'expected WARRANTY_RECEIPT_INVALID, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`),
    );
  });

  it("refuses an approved amount above the claim and lines after submit", async () => {
    await db.run(
      WARRANTY,
      check(`
  perform better_supabase.submit_warranty_claim(v_id);
  begin
    perform better_supabase.set_warranty_claim_lines(v_id, '[]'::jsonb);
    raise exception 'expected WARRANTY_TRANSITION';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from 'WARRANTY_TRANSITION' then
      raise exception 'expected WARRANTY_TRANSITION, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;
  begin
    perform better_supabase.decide_warranty_claim(v_id, 'approved', 'Too much', 99999);
    raise exception 'expected WARRANTY_INVALID';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from 'WARRANTY_INVALID' then
      raise exception 'expected WARRANTY_INVALID, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;
  v_claim := better_supabase.decide_warranty_claim(v_id, 'denied', 'Water damage');
  if v_claim ->> 'approvedAmount' <> '0' then
    raise exception 'denied: %', v_claim;
  end if;`),
    );
  });

  it("files a claim without an asset and filters it by its asset", async () => {
    await db.run(
      WARRANTY,
      check(`
  v_claim := better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object(
    'title', 'Charger dead on arrival', 'manufacturer', 'Importer', 'currency', 'EUR', 'amount', 3500));
  if v_claim ->> 'assetId' is not null or v_claim ->> 'amount' <> '3500' then
    raise exception 'no asset: %', v_claim;
  end if;
  if jsonb_array_length(better_supabase.list_warranty_claims('${TENANT}', '{"assetId": "${ASSET}"}')) <> 1 then
    raise exception 'list by asset';
  end if;
  if jsonb_array_length(better_supabase.list_warranty_claims('${TENANT}', '{}')) <> 2 then
    raise exception 'list all';
  end if;
  begin
    perform better_supabase.create_warranty_claim('${TENANT}', jsonb_build_object(
      'title', 'Bad asset', 'assetId', 'not-a-uuid', 'manufacturer', 'Importer', 'currency', 'EUR', 'amount', 1));
    raise exception 'expected WARRANTY_INVALID';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from 'WARRANTY_INVALID' then
      raise exception 'expected WARRANTY_INVALID, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`),
    );
  });
});

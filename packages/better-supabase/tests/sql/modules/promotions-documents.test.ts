import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "44444444-4444-4444-8444-444444444444";
const MEMBER = "22222222-2222-4222-8222-222222222222";
const READER = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const NAMES = ["quotes", "invoices", "promotions"] as const;

const ON: AnyBlocksConfig = {
  promotions: { options: { documents: ["quote", "invoice"] } },
};

const body = (module: string, modules: AnyBlocksConfig = ON): string =>
  renderBlocks(NAMES, { modules })
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

// The member may act only in TENANT, the reader may only read there, and the
// service role may act anywhere.
async function run(check: string): Promise<void> {
  const files = renderBlocks(NAMES, { modules: ON });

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
      `create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select (scope_id = '${TENANT}'::uuid
      and (coalesce(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '') <> '${READER}' or permission like '%.read'))
    or coalesce(current_setting('request.jwt.claims', true)::jsonb ->> 'role', '') <> 'authenticated'
$$;`,
      `create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$
  select '${TENANT}'::uuid where permission like '%.read'
$$;`,
      "grant usage on schema auth to authenticated;",
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);`;

const signIn = (
  user: string,
): string => `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  set local role authenticated;`;

/** PL/pgSQL that fails unless `call` raises with hint `hint`. */
const refuses = (call: string, hint: string): string => `begin
    perform ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

describe("document discounts", () => {
  it("renders nothing new without options.documents", () => {
    const plain = renderBlocks(NAMES, {})
      .map((file) => file.contents)
      .join("\n");

    expect(plain).not.toContain("document_discounts");
    expect(plain).not.toContain("apply_document_promotion");
    expect(body("promotions")).toContain("apply_document_promotion");
    expect(body("quotes")).toContain('"document_discounts" x');
    expect(body("invoices")).toContain("x.\"subject_type\" = 'invoice'");
  });

  it("refuses a type it can't attach to", () => {
    expect(() =>
      renderBlocks(["promotions"], {
        modules: { promotions: { options: { documents: ["deal"] } } },
      }),
    ).toThrow(/not a document type/u);
    expect(() =>
      renderBlocks(["promotions"], {
        modules: { promotions: { options: { documents: ["quote"] } } },
      }),
    ).toThrow(/needs the quotes block/u);
    expect(() =>
      renderBlocks(["quotes", "promotions"], {
        modules: {
          promotions: { options: { documents: ["quote"] } },
          quotes: { options: { totals: "app" } },
        },
      }),
    ).toThrow(/keep its totals/u);
  });

  it(
    "discounts quotes and invoices before tax, applies and removes codes, and keeps locks and tenants",
    { timeout: 90_000 },
    async () => {
      await expect(
        run(`do $$
declare
  v_quote uuid;
  v_second uuid;
  v_invoice uuid;
  v_foreign uuid;
  v_promotion uuid;
  v_result jsonb;
  v_row record;
  v_hint text;
begin
  ${SERVICE}
  v_quote := (better_supabase.create_quote('${TENANT}', '{"title": "Work", "currency": "EUR"}'::jsonb,
    '[{"description": "Labour", "quantity": 1, "unitAmount": "60000", "taxRateBps": 2100},
      {"description": "Books", "quantity": 1, "unitAmount": "40000", "taxRateBps": 0}]'::jsonb) ->> 'id')::uuid;

  -- Ten percent off the whole quote, spread over both rates before tax.
  v_result := better_supabase.set_document_discounts('quote', v_quote, '[{"kind": "percentage", "discountBps": 1000, "label": "Loyal customer"}]');
  if jsonb_array_length(v_result) <> 1 or v_result -> 0 ->> 'label' <> 'Loyal customer' then
    raise exception 'discounts %', v_result;
  end if;
  select x.discount_total, x.subtotal, x.tax_total, x.total into v_row from better_supabase.quotes x where x.id = v_quote;
  if (v_row.discount_total, v_row.subtotal, v_row.tax_total, v_row.total) <> (10000::bigint, 90000::bigint, 11340::bigint, 101340::bigint) then
    raise exception 'quote totals %', row_to_json(v_row);
  end if;

  -- A fixed amount on an invoice, in its currency.
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title": "Pump", "currency": "EUR"}',
    '[{"description": "Pump", "quantity": 1, "unitAmount": "50000", "taxRateBps": 2000}]') ->> 'id')::uuid;
  select x.subtotal, x.tax_total, x.total into v_row from better_supabase.invoices x where x.id = v_invoice;
  if (v_row.subtotal, v_row.tax_total, v_row.total) <> (50000::bigint, 10000::bigint, 60000::bigint) then
    raise exception 'invoice totals before %', row_to_json(v_row);
  end if;
  perform better_supabase.set_document_discounts('invoice', v_invoice, '[{"kind": "fixed", "amount": "5000"}]');
  select x.discount_total, x.subtotal, x.tax_total, x.total into v_row from better_supabase.invoices x where x.id = v_invoice;
  if (v_row.discount_total, v_row.subtotal, v_row.tax_total, v_row.total) <> (5000::bigint, 45000::bigint, 9000::bigint, 54000::bigint) then
    raise exception 'invoice totals %', row_to_json(v_row);
  end if;
  ${refuses(`better_supabase.set_document_discounts('invoice', v_invoice, '[{"kind": "fixed", "amount": "5000", "currency": "USD"}]')`, "PROMOTIONS_DISCOUNT_INVALID")}
  ${refuses("better_supabase.set_document_discounts('deal', v_invoice, '[]')", "PROMOTIONS_DOCUMENT_TYPE")}

  -- A promotion code with one use: applied once, idempotent, then used up.
  v_promotion := (better_supabase.upsert_promotion('${TENANT}', null, '{"name": "Spring", "kind": "percentage", "discountBps": 500, "stackable": true}') ->> 'id')::uuid;
  perform better_supabase.create_promotion_codes(v_promotion, array['spring'], null, null, 1);
  v_result := better_supabase.apply_document_promotion('quote', v_quote, ' spring ');
  -- 5 percent of the 90000 left after the quote's own discount.
  if not (v_result ->> 'applied')::boolean or v_result ->> 'amount' <> '4500' then
    raise exception 'applied %', v_result;
  end if;
  if (select discount_total from better_supabase.quotes where id = v_quote) <> 14500 then
    raise exception 'quote discount %', (select discount_total from better_supabase.quotes where id = v_quote);
  end if;
  if (better_supabase.apply_document_promotion('quote', v_quote, 'SPRING') ->> 'applied')::boolean then
    raise exception 'applied twice';
  end if;
  if (select redemptions from better_supabase.promotions where id = v_promotion) <> 1
    or (select count(*) from better_supabase.promotion_redemptions
      where document_type = 'quote' and document_id = v_quote and status = 'redeemed' and amount = 4500 and order_id is null) <> 1 then
    raise exception 'redemptions %', (select jsonb_agg(r) from better_supabase.promotion_redemptions r);
  end if;
  -- The own discounts change; the promotion keeps applying after them.
  v_result := better_supabase.set_document_discounts('quote', v_quote, '[]');
  if jsonb_array_length(v_result) <> 1 or (v_result -> 0 ->> 'sequence')::integer <> 1 then
    raise exception 'after replace %', v_result;
  end if;
  if (select discount_total from better_supabase.quotes where id = v_quote) <> 5000 then
    raise exception 'promotion alone %', (select discount_total from better_supabase.quotes where id = v_quote);
  end if;
  v_second := (better_supabase.create_quote('${TENANT}', '{"title": "Second", "currency": "EUR"}'::jsonb,
    '[{"description": "Labour", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid;
  ${refuses("better_supabase.apply_document_promotion('quote', v_second, 'SPRING')", "PROMOTIONS_LIMIT_REACHED")}
  ${refuses("better_supabase.apply_document_promotion('quote', v_second, 'NOPE')", "PROMOTIONS_CODE_INVALID")}

  -- Removing it releases the use, so another document can take the code.
  if not better_supabase.remove_document_promotion('quote', v_quote, 'spring') then
    raise exception 'not removed';
  end if;
  if better_supabase.remove_document_promotion('quote', v_quote, 'spring') then
    raise exception 'removed twice';
  end if;
  if (select redemptions from better_supabase.promotions where id = v_promotion) <> 0
    or (select redemptions from better_supabase.promotion_codes where promotion_id = v_promotion) <> 0
    or (select status from better_supabase.promotion_redemptions where document_id = v_quote) <> 'released'
    or (select discount_total from better_supabase.quotes where id = v_quote) <> 0 then
    raise exception 'after remove %', (select jsonb_agg(r) from better_supabase.promotion_redemptions r);
  end if;
  v_result := better_supabase.apply_document_promotion('quote', v_second, 'SPRING');
  if v_result ->> 'amount' <> '500' then
    raise exception 'second quote %', v_result;
  end if;

  -- A minimum subtotal and a promotion in another currency don't apply.
  perform better_supabase.create_promotion_codes((better_supabase.upsert_promotion('${TENANT}', null,
    '{"name": "Big", "kind": "fixed", "amount": "1000", "currency": "EUR", "minSubtotal": "1000000"}') ->> 'id')::uuid, array['BIG']);
  ${refuses("better_supabase.apply_document_promotion('invoice', v_invoice, 'BIG')", "PROMOTIONS_NOT_APPLICABLE")}
  perform better_supabase.create_promotion_codes((better_supabase.upsert_promotion('${TENANT}', null,
    '{"name": "Dollars", "kind": "fixed", "amount": "1000", "currency": "USD"}') ->> 'id')::uuid, array['DOLLARS']);
  ${refuses("better_supabase.apply_document_promotion('invoice', v_invoice, 'DOLLARS')", "PROMOTIONS_NOT_APPLICABLE")}

  -- An issued invoice is locked.
  perform better_supabase.issue_invoice(v_invoice, current_date);
  ${refuses("better_supabase.set_document_discounts('invoice', v_invoice, '[]')", "PROMOTIONS_DOCUMENT_LOCKED")}
  ${refuses("better_supabase.remove_document_promotion('invoice', v_invoice, 'SPRING')", "PROMOTIONS_DOCUMENT_LOCKED")}

  -- Another organization's document stays out of reach, and a reader can
  -- see the discounts but not change them.
  v_foreign := (better_supabase.create_quote('${OTHER}', '{"title": "Elsewhere", "currency": "EUR"}'::jsonb, null) ->> 'id')::uuid;
  ${signIn(MEMBER)}
  ${refuses("better_supabase.set_document_discounts('quote', v_foreign, '[]')", "PROMOTIONS_DOCUMENT_NOT_FOUND")}
  ${refuses("better_supabase.apply_document_promotion('quote', v_foreign, 'SPRING')", "PROMOTIONS_DOCUMENT_NOT_FOUND")}
  if better_supabase.list_document_discounts('quote', v_foreign) <> '[]'::jsonb then
    raise exception 'foreign list';
  end if;
  if jsonb_array_length(better_supabase.list_document_discounts('quote', v_second)) <> 1 then
    raise exception 'member list %', better_supabase.list_document_discounts('quote', v_second);
  end if;
  ${signIn(READER)}
  if jsonb_array_length(better_supabase.list_document_discounts('quote', v_second)) <> 1 then
    raise exception 'reader list';
  end if;
  ${refuses("better_supabase.set_document_discounts('quote', v_second, '[]')", "PROMOTIONS_DOCUMENT_FORBIDDEN")}
end;
$$;`),
      ).resolves.toBeUndefined();
    },
  );
});

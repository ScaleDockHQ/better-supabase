import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { withBlockSubjects } from "../../../src/config/block-subjects.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const render = (modules: readonly string[]) =>
  renderBlocks(modules, {
    subjects: withBlockSubjects({}, ["contacts"], {}),
    modules: { rentals: { options: { timeZone: "Europe/Amsterdam" } } },
  });

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const sqlOf = (
  files: ReturnType<typeof render>,
  kind: "schema" | "data",
): readonly string[] =>
  files
    .filter((file) => file.kind === kind)
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const layout = (modules: readonly string[]): LiteLayout => {
  const files = render(modules);

  return {
    migrations: [ROLES, ...sqlOf(files, "schema")],
    seed: sqlOf(files, "data"),
  };
};

const LAYOUT = layout(["contacts", "invoices", "rentals"]);
const WITHOUT_INVOICES = layout(["contacts", "rentals"]);

const db = liteLayouts([LAYOUT, WITHOUT_INVOICES]);

// Runs body as the service role with a company, a parking spot and a monthly
// storage rate of 150.00 EUR (billed every month, unless billing is given) in
// Amsterdam time.
const check = (body: string, billing = "month"): string => `do $$
declare
  v_company uuid;
  v_spot uuid;
  v_rate jsonb;
  v_rental jsonb;
  v_id uuid;
  v_run jsonb;
  v_list jsonb;
  v_row jsonb;
  v_state text;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into better_supabase.companies (tenant_id, name, lifecycle) values ('${TENANT}', 'Garage client', 'customer')
    returning id into v_company;
  v_spot := (better_supabase.create_asset('${TENANT}', 'parking_spot', 'Spot 12') ->> 'id')::uuid;
  v_rate := better_supabase.save_rental_rate('${TENANT}', jsonb_build_object('assetKind', 'parking_spot', 'name', 'Storage',
    'unit', 'month', 'price', 15000, 'currency', 'EUR', 'billingInterval', '${billing}'));
${body}
end $$;`;

// Raises unless statement fails with hint.
const fails = (statement: string, hint: string): string => `
  begin
    ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`;

// A rental of the spot from 15 January to 15 April, aligned to the 1st.
const store = (options = "'billingAnchor', '2027-01-01'"): string => `
  v_rental := better_supabase.create_rental('${TENANT}', v_spot, 'company', v_company::text,
    '2027-01-15T09:00:00+01'::timestamptz, '2027-04-15T09:00:00+02'::timestamptz, jsonb_build_object(${options}));
  v_id := (v_rental ->> 'id')::uuid;
  perform better_supabase.check_out_rental(v_id, jsonb_build_object('at', '2027-01-15T09:00:00+01'));`;

describe("rentals billed every period", () => {
  it("copies the rate's interval and invoices the elapsed months, the first one prorated", async () => {
    await db.run(
      LAYOUT,
      check(`${store()}
  if v_rental ->> 'billingInterval' <> 'month' or v_rental ->> 'billingAnchor' <> '2027-01-01' or v_rental ->> 'billedThrough' is not null then
    raise exception 'rental: %', v_rental;
  end if;
  -- 3 months of 150.00 at a monthly rate: the base charge is 450.00.
  v_run := better_supabase.run_rental_billing('${TENANT}', '2027-03-01');
  if jsonb_array_length(v_run -> 'invoices') <> 1 then
    raise exception 'run: %', v_run;
  end if;
  v_row := v_run -> 'invoices' -> 0;
  -- January: 17 of 31 days (15 to 31 January), then all of February.
  if jsonb_array_length(v_row -> 'periods') <> 2
    or (v_row -> 'periods' -> 0 ->> 'days')::integer <> 17 or (v_row -> 'periods' -> 0 ->> 'nominalDays')::integer <> 31
    or (v_row -> 'periods' -> 0 ->> 'amount')::bigint <> round(15000 * 17 / 31.0)
    or (v_row -> 'periods' -> 1 ->> 'amount')::bigint <> 15000
    or (v_row ->> 'amount')::bigint <> round(15000 * 17 / 31.0) + 15000
    or (v_row ->> 'billedThrough')::timestamptz <> '2027-03-01T00:00:00+01'::timestamptz then
    raise exception 'bill: %', v_row;
  end if;
  if not exists (
    select 1 from better_supabase.invoices i
    where i.id = (v_row ->> 'invoiceId')::uuid and i.status = 'draft' and i.company_id = v_company::text and i.total = (v_row ->> 'amount')::bigint
  ) then
    raise exception 'invoice: %', (select to_jsonb(i) from better_supabase.invoices i where i.id = (v_row ->> 'invoiceId')::uuid);
  end if;
  -- A second run as of the same day bills nothing.
  v_run := better_supabase.run_rental_billing('${TENANT}', '2027-03-01');
  if jsonb_array_length(v_run -> 'invoices') <> 0 then
    raise exception 'second run: %', v_run;
  end if;
  v_list := better_supabase.list_rental_periods(v_id);
  if jsonb_array_length(v_list) <> 2 or v_list -> 0 ->> 'invoiceId' is null then
    raise exception 'periods: %', v_list;
  end if;
  if (better_supabase.get_rental(v_id) ->> 'billedAmount')::bigint <> (v_row ->> 'amount')::bigint then
    raise exception 'billed amount: %', better_supabase.get_rental(v_id);
  end if;`),
    );
  });

  it("previews a run without billing, and bills the rest with the extras when the rental closes", async () => {
    await db.run(
      LAYOUT,
      check(`${store()}
  v_run := better_supabase.run_rental_billing('${TENANT}', '2027-02-01', pro_forma => true);
  if jsonb_array_length(v_run -> 'invoices') <> 1 or v_run -> 'invoices' -> 0 ->> 'invoiceId' is not null
    or exists (select 1 from better_supabase.rental_periods p where p.rental_id = v_id) then
    raise exception 'pro forma: %', v_run;
  end if;
  perform better_supabase.run_rental_billing('${TENANT}', '2027-02-01');
  perform better_supabase.add_rental_line(v_id, 'extra', 'Wash', 1, 2500);
  perform better_supabase.check_in_rental(v_id, jsonb_build_object('at', '2027-04-15T09:00:00+02'));
  v_rental := better_supabase.close_rental(v_id);
  -- The periods add up to the base charge, and the wash went on the last invoice.
  if (select sum(p.amount) from better_supabase.rental_periods p where p.rental_id = v_id) <> 45000
    or (select count(distinct p.invoice_id) from better_supabase.rental_periods p where p.rental_id = v_id) <> 2
    or (v_rental ->> 'billedThrough')::timestamptz <> '2027-04-15T09:00:00+02'::timestamptz
    or v_rental ->> 'status' <> 'closed' or (v_rental ->> 'balanceDue')::bigint <> 0 then
    raise exception 'closed: % %', v_rental, (select jsonb_agg(to_jsonb(p)) from better_supabase.rental_periods p where p.rental_id = v_id);
  end if;
  if exists (select 1 from better_supabase.rental_lines y where y.rental_id = v_id and y.kind = 'extra' and y.invoice_id is null)
    or exists (select 1 from better_supabase.rental_lines y where y.rental_id = v_id and y.transaction_id is not null) then
    raise exception 'lines: %', (select jsonb_agg(to_jsonb(y)) from better_supabase.rental_lines y where y.rental_id = v_id);
  end if;`),
    );
  });

  it("bills by the day at a day rate and keeps the end of the billed periods", async () => {
    await db.run(
      LAYOUT,
      check(`
  v_rate := better_supabase.save_rental_rate('${TENANT}', jsonb_build_object('assetId', v_spot, 'name', 'Day storage',
    'unit', 'day', 'price', 600, 'currency', 'EUR', 'billingInterval', 'week'));
  ${store("'rateId', v_rate ->> 'id'")}
  -- Weeks count from Friday 15 January; the run on Monday 1 February bills two.
  v_run := better_supabase.run_rental_billing('${TENANT}', '2027-02-01');
  v_row := v_run -> 'invoices' -> 0;
  if jsonb_array_length(v_row -> 'periods') <> 2 or (v_row ->> 'amount')::bigint <> 14 * 600 then
    raise exception 'weeks: %', v_run;
  end if;
  ${fails("perform better_supabase.extend_rental(v_id, '2027-01-20T09:00:00+01')", "RENTAL_PERIOD_INVALID")}
  ${fails(`perform better_supabase.create_rental('${TENANT}', v_spot, 'company', v_company::text, '2027-06-15T09:00:00+02', '2027-07-15T09:00:00+02', jsonb_build_object('billingInterval', 'year'))`, "RENTAL_TERMS_INVALID")}
  ${fails(`perform better_supabase.create_rental('${TENANT}', v_spot, 'company', v_company::text, '2027-06-15T09:00:00+02', '2027-07-15T09:00:00+02', jsonb_build_object('billingAnchor', '2027-06-20'))`, "RENTAL_TERMS_INVALID")}`),
    );
  });

  it("bills every organization's due rentals from the job", async () => {
    await db.run(
      LAYOUT,
      check(`
  v_rental := better_supabase.create_rental('${TENANT}', v_spot, 'company', v_company::text,
    now() - interval '70 days', now() + interval '30 days', null);
  v_id := (v_rental ->> 'id')::uuid;
  perform better_supabase.check_out_rental(v_id, null);
  v_run := better_supabase.bill_due_rentals();
  if (v_run ->> 'rentals')::integer <> 1 or (better_supabase.get_rental(v_id) ->> 'billedThrough') is null then
    raise exception 'job: % %', v_run, better_supabase.get_rental(v_id);
  end if;`),
    );
  });

  it("refuses billing every period without the invoices block, and runs nothing", async () => {
    await db.run(
      WITHOUT_INVOICES,
      check(
        `
  ${fails(`perform better_supabase.save_rental_rate('${TENANT}', jsonb_build_object('assetKind', 'parking_spot', 'unit', 'month', 'price', 15000, 'currency', 'EUR', 'billingInterval', 'month'))`, "RENTAL_BILLING_UNSUPPORTED")}
  ${fails(`perform better_supabase.create_rental('${TENANT}', v_spot, 'company', v_company::text, '2027-06-15T09:00:00+02', '2027-07-15T09:00:00+02', jsonb_build_object('billingInterval', 'month'))`, "RENTAL_BILLING_UNSUPPORTED")}
  v_run := better_supabase.run_rental_billing('${TENANT}');
  if jsonb_array_length(v_run -> 'invoices') <> 0 then
    raise exception 'run: %', v_run;
  end if;`,
        "on_close",
      ),
    );
  });
});

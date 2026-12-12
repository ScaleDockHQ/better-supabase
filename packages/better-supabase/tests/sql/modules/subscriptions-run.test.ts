import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const COMPANY = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create table public.companies (id uuid primary key, organization_id uuid not null);
`;

// Everyone may do everything in the tenant: these tests are about the engine.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
insert into public.companies values ('${COMPANY}', '${TENANT}');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "state-machine",
  "ledger",
  "invoices",
  "subscriptions",
];

const LAYOUT: BlockSqlLayout = {
  subjects: {
    company: { table: "public.companies", tenant: "organization_id" },
  },
};

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

/** Runs `check` as the service role on a fresh database. */
async function run(check: string): Promise<void> {
  const files = renderBlocks(NAMES, LAYOUT);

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
      ALLOW,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const DECLARE = `
  v_plan jsonb;
  v_sub jsonb;
  v_run jsonb;
  v_id uuid;
  v_count integer;
  v_total bigint;
  v_hint text;`;

/** A monthly plan of 3000 and an active subscription starting 2099-01-01. */
const SETUP = `
  ${SERVICE}
  v_plan := better_supabase.save_subscription_plan('${TENANT}',
    '{"code":"gold","name":"Gold","currency":"EUR","price":3000,"intervalUnit":"month","intervalCount":1,"billingMode":"prepaid"}'::jsonb);
  v_sub := better_supabase.create_subscription('${TENANT}', (v_plan ->> 'id')::uuid, 'company', '${COMPANY}',
    '{"startDate":"2099-01-01","autopay":true,"customerRef":"cus_1","paymentMethodRef":"pm_1"}'::jsonb);
  v_id := (v_sub ->> 'id')::uuid;
  v_sub := better_supabase.activate_subscription(v_id);`;

/** PL/pgSQL that runs `call` and fails unless it raises with hint `hint`. */
const refuses = (call: string, hint: string): string => `
  v_hint := null;
  begin
    perform ${call};
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from '${hint}' then
    raise exception '% gave hint %', $q$${call}$q$, v_hint;
  end if;`;

describe("subscriptions in Postgres", BOOT, () => {
  it("bills a period once, however often the run repeats", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin${SETUP}
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-01-01');
  if jsonb_array_length(v_run -> 'invoices') <> 1 then raise exception 'first run %', v_run; end if;
  if (v_run -> 'invoices' -> 0 ->> 'amount')::bigint <> 3000 then raise exception 'amount %', v_run; end if;
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-01-01');
  if jsonb_array_length(v_run -> 'invoices') <> 0 then raise exception 'second run billed again %', v_run; end if;
  select count(*) into v_count from better_supabase.invoices;
  if v_count <> 1 then raise exception 'invoices %', v_count; end if;
  select count(*) into v_count from better_supabase.subscription_periods;
  if v_count <> 1 then raise exception 'periods %', v_count; end if;
  v_sub := better_supabase.get_subscription(v_id);
  if v_sub ->> 'nextInvoiceDate' <> '2099-02-01' then raise exception 'next %', v_sub; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a stale plan write and accepts a current one", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
  v_seen text;
begin${SETUP}
  v_seen := v_plan ->> 'updatedAt';
  v_plan := better_supabase.save_subscription_plan('${TENANT}',
    jsonb_build_object('id', v_plan ->> 'id', 'name', 'Gold 2', 'expectedVersion', v_seen));
  if v_plan ->> 'name' <> 'Gold 2' then raise exception 'current write %', v_plan; end if;
  -- One transaction has one now(), so read the plan as an earlier moment did.
  v_seen := (v_seen::timestamptz - interval '1 second')::text;
  ${refuses(`better_supabase.save_subscription_plan('${TENANT}', jsonb_build_object('id', v_plan ->> 'id', 'name', 'Gold 3', 'expectedVersion', v_seen))`, "STALE_WRITE")}
  v_plan := better_supabase.save_subscription_plan('${TENANT}',
    jsonb_build_object('id', v_plan ->> 'id', 'name', 'Gold 4'));
  if v_plan ->> 'name' <> 'Gold 4' then raise exception 'unguarded write %', v_plan; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("creates nothing in a pro forma run", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin${SETUP}
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-03-01', true);
  if jsonb_array_length(v_run -> 'invoices') <> 3 then raise exception 'pro forma %', v_run; end if;
  select count(*) into v_count from better_supabase.invoices;
  if v_count <> 0 then raise exception 'pro forma made invoices %', v_count; end if;
  select count(*) into v_count from better_supabase.subscription_periods;
  if v_count <> 0 then raise exception 'pro forma made periods %', v_count; end if;
  v_sub := better_supabase.get_subscription(v_id);
  if v_sub ->> 'nextInvoiceDate' <> '2099-01-01' then raise exception 'cursor moved %', v_sub; end if;
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-03-01');
  if jsonb_array_length(v_run -> 'invoices') <> 3 then raise exception 'catch up %', v_run; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("prorates an upsell and bills a dated termination in two parts", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
  v_change jsonb;
begin${SETUP}
  perform better_supabase.run_subscription_billing('${TENANT}', '2099-01-01');
  v_change := better_supabase.upsell_subscription(v_id, '{"description":"Seat","quantity":1,"unitPrice":3100}'::jsonb, '2099-01-16');
  -- 16 of 31 days remain from the 16th.
  if (v_change ->> 'amount')::bigint <> round(3100 * 16 / 31.0) then raise exception 'upsell %', v_change; end if;
  if v_change ->> 'invoiceId' is null then raise exception 'no upsell invoice %', v_change; end if;
  perform better_supabase.run_subscription_billing('${TENANT}', '2099-02-01');
  v_sub := better_supabase.terminate_subscription(v_id, '2099-03-14');
  ${refuses(`better_supabase.change_subscription(v_id, '{"kind":"price","percentBps":300,"effectiveOn":"2099-03-10"}'::jsonb)`, "SUBSCRIPTION_TERMINATING")}
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-03-01');
  if jsonb_array_length(v_run -> 'invoices') <> 1 then raise exception 'last period %', v_run; end if;
  -- 1 to 14 March of 31 days, on 6100 a month with the seat.
  if (v_run -> 'invoices' -> 0 ->> 'amount')::bigint <> round(6100 * 14 / 31.0) then raise exception 'prorated %', v_run; end if;
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-04-01');
  if jsonb_array_length(v_run -> 'invoices') <> 0 then raise exception 'billed past the end %', v_run; end if;
  v_sub := better_supabase.get_subscription(v_id);
  if v_sub ->> 'status' <> 'closed' then raise exception 'not closed %', v_sub; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("pauses, resumes, renews and previews the schedule", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin${SETUP}
  perform better_supabase.run_subscription_billing('${TENANT}', '2099-01-01');
  v_sub := better_supabase.pause_subscription(v_id, '2099-03-01', 'holiday');
  if v_sub ->> 'status' <> 'paused' then raise exception 'pause %', v_sub; end if;
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-02-15');
  if jsonb_array_length(v_run -> 'invoices') <> 0 then raise exception 'billed while paused %', v_run; end if;
  v_sub := better_supabase.resume_subscription(v_id, '2099-03-01');
  if v_sub ->> 'status' <> 'active' then raise exception 'resume %', v_sub; end if;
  v_run := better_supabase.preview_subscription_schedule(v_id, 3)::jsonb;
  if jsonb_array_length(v_run) <> 3 then raise exception 'schedule %', v_run; end if;
  v_sub := better_supabase.terminate_subscription(v_id, '2099-06-30');
  v_sub := better_supabase.renew_subscription(v_id, '{"endDate":"2100-06-30"}'::jsonb);
  if v_sub ->> 'endDate' <> '2100-06-30' then raise exception 'renew %', v_sub; end if;
  v_run := better_supabase.subscription_metrics('${TENANT}', '2099-03-02');
  if (v_run -> 'currencies' -> 0 ->> 'mrr')::bigint <> 3000 then raise exception 'mrr %', v_run; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("records charges, retries and flags an exception that stops the run", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
  v_period uuid;
  v_due jsonb;
  v_status text;
begin${SETUP}
  perform better_supabase.run_subscription_billing('${TENANT}', '2099-01-01');
  v_due := better_supabase.list_subscription_charges_due('${TENANT}', '2099-01-01 12:00+00');
  if jsonb_array_length(v_due) <> 1 then raise exception 'due %', v_due; end if;
  v_period := (v_due -> 0 ->> 'periodId')::uuid;
  v_run := better_supabase.record_subscription_charge(v_period,
    '{"status":"failed","failure":{"reason":"insufficient_funds","retryable":true},"nextAttemptAt":"2099-01-04T10:00:00Z"}'::jsonb);
  if v_run ->> 'chargeStatus' <> 'retry' then raise exception 'retry %', v_run; end if;
  v_due := better_supabase.list_subscription_charges_due('${TENANT}', '2099-01-02 12:00+00');
  if jsonb_array_length(v_due) <> 0 then raise exception 'listed before the retry %', v_due; end if;
  v_run := better_supabase.record_subscription_charge(v_period,
    '{"status":"failed","failure":{"reason":"account_closed","retryable":false}}'::jsonb);
  if v_run ->> 'chargeStatus' <> 'failed' then raise exception 'failed %', v_run; end if;
  v_sub := better_supabase.get_subscription(v_id);
  if (v_sub ->> 'inException')::boolean is not true then raise exception 'no exception %', v_sub; end if;
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-02-01');
  if jsonb_array_length(v_run -> 'skipped') <> 1 then raise exception 'not skipped %', v_run; end if;
  v_sub := better_supabase.clear_subscription_exception(v_id);
  v_run := better_supabase.record_subscription_charge(v_period, '{"status":"succeeded","paymentId":"pi_1"}'::jsonb);
  if v_run ->> 'chargeStatus' <> 'succeeded' then raise exception 'paid %', v_run; end if;
  select i.status into v_status from better_supabase.invoices i where i.id = (v_run ->> 'invoiceId')::uuid;
  if v_status <> 'paid' then raise exception 'invoice %', v_status; end if;
  -- Recording the same success again changes nothing.
  perform better_supabase.record_subscription_charge(v_period, '{"status":"succeeded","paymentId":"pi_1"}'::jsonb);
  v_run := better_supabase.record_subscription_charge(v_period, '{"status":"reversed","reason":"disputed"}'::jsonb);
  if v_run ->> 'chargeStatus' <> 'reversed' then raise exception 'reversed %', v_run; end if;
  select i.status into v_status from better_supabase.invoices i where i.id = (v_run ->> 'invoiceId')::uuid;
  if v_status = 'paid' then raise exception 'reversal left the invoice paid'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("bills an index correction for past periods on the next invoice", async () => {
    await expect(
      run(`do $$
declare${DECLARE}
begin${SETUP}
  perform better_supabase.run_subscription_billing('${TENANT}', '2099-02-01');
  perform better_supabase.change_subscription(v_id, '{"kind":"index_correction","percentBps":500,"effectiveOn":"2099-01-01"}'::jsonb);
  v_run := better_supabase.run_subscription_billing('${TENANT}', '2099-03-01');
  -- March at the indexed price, plus 5 percent on January and February.
  select (v_run -> 'invoices' -> 0 ->> 'amount')::bigint into v_total;
  if v_total <> 3150 + 2 * 150 then raise exception 'correction %', v_run; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

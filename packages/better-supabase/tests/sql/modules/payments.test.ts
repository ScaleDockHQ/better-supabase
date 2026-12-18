import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { withBlockSubjects } from "../../../src/config/block-subjects.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "44444444-4444-4444-8444-444444444444";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// Alice holds every key in TENANT, Bob every key in OTHER.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select (scope_id = '${TENANT}'::uuid and auth.uid() = '${ALICE}'::uuid)
    or (scope_id = '${OTHER}'::uuid and auth.uid() = '${BOB}'::uuid)
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$
  select '${TENANT}'::uuid where auth.uid() = '${ALICE}'::uuid
  union all select '${OTHER}'::uuid where auth.uid() = '${BOB}'::uuid
$$;
grant usage on schema auth to authenticated;
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const layout = (names: readonly string[]): BlockSqlLayout => ({
  subjects: withBlockSubjects({}, names, {}),
});

function render(names: readonly string[]): string {
  return renderBlocks(["outbox", ...names, "payments"], layout(names))
    .filter((file) => file.module === "payments")
    .map((file) => file.contents)
    .join("\n");
}

async function run(check: string): Promise<void> {
  const files = renderBlocks(
    ["outbox", "invoices", "payments"],
    layout(["invoices"]),
  );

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

const invoice = (tenant: string, title: string): string =>
  `(better_supabase.issue_invoice((better_supabase.create_invoice('${tenant}', '{"title": "${title}", "currency": "EUR"}'::jsonb,
    '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid, current_date) ->> 'id')::uuid`;

const events = (type: string): string =>
  `(select count(*) from better_supabase.outbox_events e where e.type = '${type}')`;

const event = (id: string, body: string): string =>
  `better_supabase.apply_payment_event('stripe', '{"id": "${id}", ${body}}'::jsonb)`;

describe("the payments SQL", () => {
  it("settles invoices and orders only when those blocks are installed", () => {
    const both = render(["invoices", "orders"]);

    expect(both).toContain('"better_supabase"."record_invoice_payment"(');
    expect(both).toContain('"better_supabase"."record_payment"(');
    expect(both).toContain("\"subject_type\" = 'invoice'");
    expect(both).toContain("\"subject_type\" = 'order'");

    const bare = render([]);

    expect(bare).not.toContain("record_invoice_payment");
    expect(bare).not.toContain('"record_payment"(');
  });

  it("guards the service role null-safely and keeps reads security invoker", () => {
    const sql = render([]);

    expect(sql).not.toMatch(/auth\.role\(\) = 'service_role'/u);

    for (const name of [
      "get_payment",
      "list_payments",
      "list_payment_refunds",
      "list_payment_disputes",
      "list_payment_methods",
      "list_payment_accounts",
    ]) {
      const start = sql.indexOf(
        `create or replace function "better_supabase"."${name}"(`,
      );

      expect(sql.slice(start, sql.indexOf("as $$", start))).toContain(
        "security invoker",
      );
    }
  });
});

describe("payments over PGlite", { timeout: 180_000 }, () => {
  it("runs a payment from intent to refund and dispute, once per event, and settles the invoice", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_payment jsonb;
  v_again jsonb;
  v_refund jsonb;
  v_result jsonb;
  v_failed boolean;
begin
  ${SERVICE}
  v_invoice := ${invoice(TENANT, "Repair")};

  ${as(ALICE)}
  if (better_supabase.save_payment_account('${TENANT}', 'stripe', 'acct_A', 'active') ->> 'isDefault')::boolean is not true then
    raise exception 'the first account is not the default';
  end if;
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 10000, 'EUR', 'checkout-1', 'stripe');
  if v_payment ->> 'status' <> 'requires_action' or v_payment ->> 'accountReference' <> 'acct_A' then
    raise exception 'opened: %', v_payment;
  end if;
  v_again := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 10000, 'EUR', 'checkout-1', 'stripe');
  if v_again ->> 'id' <> v_payment ->> 'id' or ${events("payment.created")} <> 1 then
    raise exception 'the same key opened a second payment';
  end if;
  v_failed := false;
  begin
    perform better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 500, 'EUR', 'checkout-1', 'stripe');
  exception when sqlstate 'PT409' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'the same key took another amount';
  end if;
  v_failed := false;
  begin
    perform better_supabase.open_payment('${TENANT}', 'invoice', gen_random_uuid()::text, 500, 'EUR', 'checkout-2', 'stripe');
  exception when sqlstate '22023' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'an unknown payable was accepted';
  end if;
  perform better_supabase.sync_payment((v_payment ->> 'id')::uuid, 'pi_1', 'requires_action');

  -- Bob, in another organization, sees nothing of it.
  ${as(BOB)}
  execute 'set local role authenticated';
  if (select count(*) from better_supabase.payments) <> 0 or (select count(*) from better_supabase.payment_accounts) <> 0 then
    raise exception 'RLS showed another organization''s payments';
  end if;
  v_failed := false;
  begin
    perform better_supabase.get_payment((v_payment ->> 'id')::uuid);
  exception when sqlstate 'P0002' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'Bob read the payment';
  end if;
  v_failed := false;
  begin
    perform better_supabase.sync_payment((v_payment ->> 'id')::uuid, 'pi_x', 'succeeded');
  exception when sqlstate 'P0002' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'Bob changed the payment';
  end if;
  v_failed := false;
  begin
    perform ${event("evt_bob", '"type": "payment.succeeded", "paymentId": "pi_1"')};
  exception when sqlstate '42501' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a user applied a provider event';
  end if;
  execute 'reset role';

  ${as(ALICE)}
  execute 'set local role authenticated';
  if (select count(*) from better_supabase.payments) <> 1
    or jsonb_array_length(better_supabase.list_payments('${TENANT}')) <> 1 then
    raise exception 'Alice could not read her payment';
  end if;
  execute 'reset role';

  ${SERVICE}
  v_result := ${event("evt_1", '"type": "payment.succeeded", "paymentId": "pi_1", "amount": "10000"')};
  if v_result ->> 'outcome' <> 'applied' then
    raise exception 'applied: %', v_result;
  end if;
  v_result := ${event("evt_1", '"type": "payment.succeeded", "paymentId": "pi_1", "amount": "10000"')};
  if v_result ->> 'outcome' <> 'duplicate' or ${events("payment.succeeded")} <> 1 then
    raise exception 'a redelivered event applied twice: %', v_result;
  end if;
  v_payment := better_supabase.get_payment((v_payment ->> 'id')::uuid);
  if v_payment ->> 'status' <> 'succeeded' or v_payment ->> 'captured' <> '10000' or v_payment ->> 'settledAt' is null then
    raise exception 'succeeded: %', v_payment;
  end if;
  if (select x.status from better_supabase.invoices x where x.id = v_invoice) <> 'paid' then
    raise exception 'the invoice was not settled';
  end if;
  -- A late failure never moves a succeeded payment back.
  perform ${event("evt_late", '"type": "payment.failed", "paymentId": "pi_1", "failureCode": "card_declined"')};
  if better_supabase.get_payment((v_payment ->> 'id')::uuid) ->> 'status' <> 'succeeded' then
    raise exception 'a late failure moved the payment back';
  end if;

  ${as(ALICE)}
  v_refund := better_supabase.open_payment_refund((v_payment ->> 'id')::uuid, 4000, 'damaged', 'refund-1');
  if v_refund ->> 'status' <> 'pending' or v_refund ->> 'paymentReference' <> 'pi_1' then
    raise exception 'refund: %', v_refund;
  end if;
  v_failed := false;
  begin
    perform better_supabase.open_payment_refund((v_payment ->> 'id')::uuid, 7000);
  exception when sqlstate '22023' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a refund past what is left was accepted';
  end if;
  perform better_supabase.sync_payment_refund((v_refund ->> 'id')::uuid, 're_1', 'pending');

  ${SERVICE}
  perform ${event("evt_2", '"type": "refund.succeeded", "paymentId": "pi_1", "refundId": "re_1", "amount": "4000"')};
  v_payment := better_supabase.get_payment((v_payment ->> 'id')::uuid);
  if v_payment ->> 'refunded' <> '4000' or ${events("payment_refund.succeeded")} <> 1 then
    raise exception 'refunded: %', v_payment;
  end if;
  if (select x.paid_total from better_supabase.invoices x where x.id = v_invoice) <> 6000 then
    raise exception 'the refund was not recorded on the invoice';
  end if;
  -- A refund made in the provider's dashboard arrives only as an event.
  perform ${event("evt_3", '"type": "refund.succeeded", "paymentId": "pi_1", "refundId": "re_2", "amount": "1000"')};
  if better_supabase.get_payment((v_payment ->> 'id')::uuid) ->> 'refunded' <> '5000' then
    raise exception 'a dashboard refund was lost';
  end if;

  perform ${event("evt_4", '"type": "dispute.created", "paymentId": "pi_1", "amount": "5000", "dispute": {"id": "dp_1", "status": "needs_response", "reason": "fraudulent"}')};
  perform ${event("evt_5", '"type": "dispute.closed", "paymentId": "pi_1", "amount": "5000", "dispute": {"id": "dp_1", "status": "lost"}')};
  v_result := better_supabase.list_payment_disputes('${TENANT}') -> 0;
  if v_result ->> 'status' <> 'lost' or v_result ->> 'reason' <> 'fraudulent' or v_result ->> 'closedAt' is null
    or ${events("payment_dispute.created")} <> 1 or ${events("payment_dispute.closed")} <> 1 then
    raise exception 'dispute: %', v_result;
  end if;

  perform ${event("evt_6", '"type": "account.updated", "account": {"id": "acct_A", "status": "restricted", "capabilities": {"card_payments": "inactive"}}')};
  if better_supabase.list_payment_accounts('${TENANT}') -> 0 ->> 'status' <> 'restricted' or ${events("payment_account.updated")} <> 1 then
    raise exception 'the account update was lost';
  end if;
  if ${event("evt_7", '"type": "payment.succeeded", "paymentId": "pi_unknown"')} ->> 'outcome' <> 'ignored' then
    raise exception 'an unknown payment was not ignored';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("finds a payment by its id before the provider reference is stored, and saves methods per payer", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_payment jsonb;
  v_method jsonb;
  v_failed boolean;
begin
  ${SERVICE}
  v_invoice := ${invoice(TENANT, "Visit")};

  ${as(ALICE)}
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 2500, 'EUR', 'visit-1', 'stripe', capture_method => 'manual');
  if v_payment ->> 'accountId' is not null then
    raise exception 'a payment without an account took one';
  end if;

  ${SERVICE}
  perform better_supabase.apply_payment_event('stripe', jsonb_build_object('id', 'evt_a', 'type', 'payment.authorized',
    'paymentId', 'pi_9', 'reference', v_payment ->> 'id'));
  v_payment := better_supabase.get_payment((v_payment ->> 'id')::uuid);
  if v_payment ->> 'status' <> 'authorized' or v_payment ->> 'reference' <> 'pi_9' or v_payment ->> 'settledAt' is not null then
    raise exception 'authorized: %', v_payment;
  end if;
  perform better_supabase.apply_payment_event('stripe', '{"id": "evt_b", "type": "payment.canceled", "paymentId": "pi_9"}'::jsonb);
  if better_supabase.get_payment((v_payment ->> 'id')::uuid) ->> 'status' <> 'cancelled' or ${events("payment.cancelled")} <> 1 then
    raise exception 'the cancellation was lost';
  end if;

  ${as(ALICE)}
  v_method := better_supabase.save_payment_method('${TENANT}', 'invoice', v_invoice::text, 'stripe',
    '{"reference": "pm_1", "type": "sepa_debit", "last4": "3000", "mandateReference": "MD-1", "mandateStatus": "active", "isDefault": true}');
  perform better_supabase.save_payment_method('${TENANT}', 'invoice', v_invoice::text, 'stripe',
    '{"reference": "pm_2", "type": "card", "brand": "visa", "last4": "4242", "expires": "2030-12", "isDefault": true}');
  if jsonb_array_length(better_supabase.list_payment_methods('${TENANT}', 'invoice', v_invoice::text)) <> 2
    or (select count(*) from better_supabase.payment_methods where is_default) <> 1
    or ${events("payment_method.created")} <> 2 then
    raise exception 'methods: %', better_supabase.list_payment_methods('${TENANT}');
  end if;
  v_failed := false;
  begin
    perform better_supabase.save_payment_method('${TENANT}', 'invoice', v_invoice::text, 'stripe',
      '{"reference": "pm_3", "type": "card", "last4": "4242424242424242"}');
  exception when sqlstate '22023' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a card number was stored';
  end if;
  perform better_supabase.delete_payment_method((v_method ->> 'id')::uuid);
  if ${events("payment_method.deleted")} <> 1 then
    raise exception 'the deletion recorded no event';
  end if;

  ${as(BOB)}
  v_failed := false;
  begin
    perform better_supabase.save_payment_account('${TENANT}', 'stripe', 'acct_B', 'active');
  exception when sqlstate '42501' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'Bob connected an account to another organization';
  end if;
  perform better_supabase.save_payment_account('${OTHER}', 'stripe', 'acct_B', 'active');
  v_failed := false;
  begin
    perform better_supabase.save_payment_account('${OTHER}', 'stripe', 'acct_A_taken', 'active');
    ${as(ALICE)}
    perform better_supabase.save_payment_account('${TENANT}', 'stripe', 'acct_A_taken', 'active');
  exception when sqlstate 'PT409' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'two organizations share one provider account';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps SEPA mandates: capture by a first payment, sequence, retries after a reversal and revocation", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_payment jsonb;
  v_mandate jsonb;
  v_failed boolean;
begin
  ${SERVICE}
  v_invoice := ${invoice(TENANT, "Repair")};

  ${as(ALICE)}
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 100, 'EUR', 'first-1', 'stripe');
  v_mandate := better_supabase.create_payment_mandate('${TENANT}', 'invoice', v_invoice::text,
    '{"reference": "MND-1", "debtorName": "A. Jansen", "debtorIban": "nl91 abna 0417 1643 00"}'::jsonb);
  if v_mandate ->> 'status' <> 'pending' or v_mandate ->> 'sequence' <> 'FRST' or v_mandate ->> 'debtorIban' <> 'NL91ABNA0417164300'
    or (v_mandate ->> 'retryAfterDays')::int <> 3 or (v_mandate ->> 'retryMaxAttempts')::int <> 3 then
    raise exception 'created: %', v_mandate;
  end if;
  v_failed := false;
  begin
    perform better_supabase.create_payment_mandate('${TENANT}', 'invoice', v_invoice::text,
      '{"reference": "MND-1", "debtorName": "B", "debtorIban": "DE89370400440532013000"}'::jsonb);
  exception when sqlstate 'PT409' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a reference was taken twice';
  end if;
  if better_supabase.create_payment_mandate('${TENANT}', 'invoice', v_invoice::text,
    '{"reference": "MND-1", "debtorName": "A. Jansen", "debtorIban": "NL91ABNA0417164300"}'::jsonb) ->> 'id' <> v_mandate ->> 'id'
    or ${events("payment_mandate.created")} <> 1 then
    raise exception 'saving the reference again made a second mandate';
  end if;
  v_failed := false;
  begin
    perform better_supabase.record_payment_mandate_collection((v_mandate ->> 'id')::uuid, current_date);
  exception when sqlstate 'PT409' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a pending mandate was collected';
  end if;
  perform better_supabase.link_payment_mandate((v_mandate ->> 'id')::uuid, (v_payment ->> 'id')::uuid);
  ${SERVICE}
  perform better_supabase.apply_payment_event('stripe', ('{"id": "evt_m1", "type": "payment.succeeded", "paymentId": "pi_m1", "reference": "' || (v_payment ->> 'id') || '", "amount": "100"}')::jsonb);
  ${as(ALICE)}
  v_mandate := better_supabase.get_payment_mandate((v_mandate ->> 'id')::uuid);
  if v_mandate ->> 'status' <> 'active' or v_mandate ->> 'firstPaymentId' <> v_payment ->> 'id' or ${events("payment_mandate.activated")} <> 1 then
    raise exception 'the first payment did not activate it: %', v_mandate;
  end if;
  v_mandate := better_supabase.record_payment_mandate_collection((v_mandate ->> 'id')::uuid, current_date);
  if v_mandate ->> 'sequence' <> 'RCUR' or (v_mandate ->> 'collections')::int <> 1 then
    raise exception 'collected: %', v_mandate;
  end if;
  -- Three retries, each 3 days after the reversal, then a payment request.
  for i in 1..3 loop
    v_mandate := better_supabase.reverse_payment_mandate_collection((v_mandate ->> 'id')::uuid, date '2026-12-01');
    if v_mandate ->> 'nextRetryOn' <> '2026-12-04' or (v_mandate ->> 'requestDue')::boolean or (v_mandate ->> 'retryAttempts')::int <> i then
      raise exception 'retry %: %', i, v_mandate;
    end if;
    v_mandate := better_supabase.record_payment_mandate_collection((v_mandate ->> 'id')::uuid, date '2026-12-04');
  end loop;
  v_mandate := better_supabase.reverse_payment_mandate_collection((v_mandate ->> 'id')::uuid, date '2026-12-01');
  if v_mandate ->> 'nextRetryOn' is not null or not (v_mandate ->> 'requestDue')::boolean then
    raise exception 'no payment request after the last retry: %', v_mandate;
  end if;
  if jsonb_array_length(better_supabase.list_payment_mandates('${TENANT}', '{"requestDue": true}'::jsonb)) <> 1 then
    raise exception 'the request is not listed';
  end if;
  -- Collecting after the request clears it; the retry count stays.
  v_mandate := better_supabase.record_payment_mandate_collection((v_mandate ->> 'id')::uuid, current_date);
  if (v_mandate ->> 'retryAttempts')::int <> 3 or (v_mandate ->> 'requestDue')::boolean then
    raise exception 'collecting a request: %', v_mandate;
  end if;
  v_mandate := better_supabase.revoke_payment_mandate((v_mandate ->> 'id')::uuid, current_date, 'asked by the payer');
  if v_mandate ->> 'status' <> 'revoked' then
    raise exception 'revoked: %', v_mandate;
  end if;
  v_failed := false;
  begin
    perform better_supabase.record_payment_mandate_collection((v_mandate ->> 'id')::uuid, current_date + 1);
  exception when sqlstate 'PT409' then
    v_failed := true;
  end;
  if not v_failed then
    raise exception 'a revoked mandate was collected';
  end if;

  ${as(BOB)}
  execute 'set local role authenticated';
  if (select count(*) from better_supabase.payment_mandates) <> 0 then
    raise exception 'RLS showed another organization''s mandates';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("scopes payment events by accountId, reconciles refund races, updates mandates and stores payouts", async () => {
    await expect(
      run(`
do $$
declare
  v_invoice uuid;
  v_payment jsonb;
  v_refund jsonb;
  v_method jsonb;
  v_res jsonb;
  v_payouts jsonb;
begin
  ${SERVICE}
  v_invoice := (better_supabase.issue_invoice((better_supabase.create_invoice('${TENANT}', '{"title": "Connect Sale", "currency": "EUR"}'::jsonb,
    '[{"description": "Item", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id')::uuid, current_date) ->> 'id')::uuid;

  ${as(ALICE)}
  perform better_supabase.save_payment_account('${TENANT}', 'stripe', 'acct_tenant_A', 'active');
  v_payment := better_supabase.open_payment('${TENANT}', 'invoice', v_invoice::text, 10000, 'EUR', 'conn-1', 'stripe');
  perform better_supabase.sync_payment((v_payment ->> 'id')::uuid, 'pi_conn_1', 'requires_action');

  v_method := better_supabase.save_payment_method('${TENANT}', 'invoice', v_invoice::text, 'stripe',
    '{"reference": "pm_sepa_1", "type": "sepa_debit", "mandateReference": "mandate_1", "mandateStatus": "pending"}'::jsonb);

  ${SERVICE}
  -- Event carrying a different connected accountId is ignored (cross-tenant isolation).
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_wrong_acct", "type": "payment.succeeded", "paymentId": "pi_conn_1", "accountId": "acct_other", "amount": "10000"}'::jsonb);
  if v_res ->> 'outcome' <> 'ignored' then
    raise exception 'event from another accountId was not ignored: %', v_res;
  end if;

  -- Event carrying the matching accountId settles the payment.
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_right_acct", "type": "payment.succeeded", "paymentId": "pi_conn_1", "accountId": "acct_tenant_A", "amount": "10000"}'::jsonb);
  if v_res ->> 'outcome' <> 'applied' then
    raise exception 'event from matching accountId was not applied: %', v_res;
  end if;

  -- Webhook-before-response refund race: open a local refund without provider
  -- reference yet, then receive refund.succeeded before sync_payment_refund.
  ${as(ALICE)}
  v_refund := better_supabase.open_payment_refund((v_payment ->> 'id')::uuid, 4000, 'partial', 'ref-key-1');

  ${SERVICE}
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_re_race", "type": "refund.succeeded", "paymentId": "pi_conn_1", "accountId": "acct_tenant_A", "refundId": "re_race_1", "amount": "4000"}'::jsonb);
  if v_res ->> 'outcome' <> 'applied' or v_res -> 'result' ->> 'id' <> v_refund ->> 'id' then
    raise exception 'refund webhook did not bind to pending local refund: %', v_res;
  end if;
  if (select count(*) from better_supabase.payment_refunds where payment_id = (v_payment ->> 'id')::uuid) <> 1 then
    raise exception 'refund race created a duplicate refund row';
  end if;

  -- mandate.updated updates payment_methods.mandate_status.
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_mnd_upd", "type": "mandate.updated", "accountId": "acct_tenant_A", "mandate": {"reference": "mandate_1", "status": "active"}}'::jsonb);
  if v_res ->> 'outcome' <> 'applied' or v_res -> 'result' ->> 'mandateStatus' <> 'active' then
    raise exception 'mandate.updated did not update payment method: %', v_res;
  end if;

  -- payout.created and payout.paid upsert payment_payouts and emit events.
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_po_1", "type": "payout.created", "accountId": "acct_tenant_A", "payout": {"id": "po_1", "amount": "9500", "currency": "EUR", "status": "pending", "arrivalDate": "2026-10-10"}}'::jsonb);
  if v_res ->> 'outcome' <> 'applied' then
    raise exception 'payout.created was not applied: %', v_res;
  end if;
  v_res := better_supabase.apply_payment_event('stripe',
    '{"id": "evt_po_2", "type": "payout.paid", "accountId": "acct_tenant_A", "payout": {"id": "po_1", "amount": "9500", "currency": "EUR", "status": "paid", "arrivalDate": "2026-10-10"}}'::jsonb);
  if v_res ->> 'outcome' <> 'applied' or v_res -> 'result' ->> 'status' <> 'paid' then
    raise exception 'payout.paid was not applied: %', v_res;
  end if;

  ${as(ALICE)}
  v_payouts := better_supabase.list_payment_payouts('${TENANT}', 'paid');
  if jsonb_array_length(v_payouts) <> 1 or v_payouts -> 0 ->> 'reference' <> 'po_1' then
    raise exception 'list_payment_payouts did not return po_1: %', v_payouts;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { StripeClient } from "../../src/blocks/billing/index.ts";

import { createBilling, sqlTransport } from "../../src/blocks/billing/index.ts";
import { EventHub } from "../../src/core/events.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

describe.skipIf(!live)("billing", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("links customers, syncs seats and handles Stripe events", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "billing", "entitlements"], {
        modules: { billing: { options: { seatRoles: ["owner", "member"] } } },
      });
      const owner = await s.user("owner");
      const member = await s.user("member");
      const organization = await s.organization(owner, { member });
      await s.service();

      // The Stripe Sync Engine's tables, when the local stack has none.
      if (
        !(await s.value<boolean>(
          "to_regclass('stripe.subscription_items') is not null",
        ))
      ) {
        await s.rows(`create schema if not exists stripe;
          create table stripe.subscriptions (id text primary key, customer text, status text, created bigint);
          create table stripe.subscription_items (id text primary key, subscription text, price text, quantity integer, created bigint)`);
      }

      const calls: [string, unknown][] = [];

      const stripe = {
        customers: {
          create: async (params: unknown) => {
            calls.push(["customers.create", params]);

            return { id: "cus_test1" };
          },
        },
        checkout: {
          sessions: {
            create: async (params: unknown) => {
              calls.push(["checkout.create", params]);

              return { id: "cs_1", url: "https://checkout.stripe.com/c/cs_1" };
            },
          },
        },
        subscriptionItems: {
          update: async (id: string, params: unknown, options: unknown) => {
            calls.push(["items.update", { id, params, options }]);

            return { id };
          },
        },
      } as unknown as StripeClient;

      const events = new EventHub();
      const seen: string[] = [];
      events.on("block", (event) => seen.push(event.type));

      const billing = createBilling({
        stripe,
        transport: sqlTransport(s.sql),
        events,
      });

      const session = await billing
        .checkout({
          organizationId: organization,
          options: {
            price: "price_seat",
            quantity: "seats",
            successUrl: "https://app.test/billing",
          },
        })
        .orThrow();

      expect(session).toEqual({
        id: "cs_1",
        url: "https://checkout.stripe.com/c/cs_1",
      });
      expect(calls[1]).toMatchObject([
        "checkout.create",
        {
          customer: "cus_test1",
          line_items: [{ price: "price_seat", quantity: 2 }],
          metadata: { organization_id: organization },
        },
      ]);
      expect(await billing.customer(organization).orThrow()).toBe("cus_test1");
      // A second checkout reuses the customer.
      await billing
        .checkout({
          organizationId: organization,
          options: { price: "price_seat", successUrl: "https://app.test" },
        })
        .orThrow();
      expect(
        calls.filter(([name]) => name === "customers.create"),
      ).toHaveLength(1);
      // The entitlements module now reads billing_customers.
      expect(
        await s.value(
          `better_supabase.tenant_stripe_customer('${organization}')`,
        ),
      ).toBe("cus_test1");

      await s.rows(`insert into stripe.subscriptions (id, customer, status, created) values ('sub_1', 'cus_test1', 'active', 1);
        insert into stripe.subscription_items (id, subscription, price, quantity, created) values ('si_1', 'sub_1', 'price_seat', 1, 1)`);
      expect(
        await billing
          .syncSeats({ organizationId: organization, key: "evt" })
          .orThrow(),
      ).toEqual({ quantity: 2, previousQuantity: 1, changed: true });
      expect(calls.at(-1)).toEqual([
        "items.update",
        {
          id: "si_1",
          params: { quantity: 2, proration_behavior: "create_prorations" },
          options: { idempotencyKey: "seats:si_1:1:2:evt" },
        },
      ]);
      const status = await billing.status(organization).orThrow();
      expect(status).toMatchObject({
        customerId: "cus_test1",
        seats: 2,
        subscription: { itemId: "si_1", quantity: 1, status: "active" },
      });

      const outcome = await billing
        .handleStripeEvent({
          id: "evt_1",
          type: "customer.subscription.updated",
          data: {
            object: { id: "sub_1", customer: "cus_test1", status: "past_due" },
          },
        })
        .orThrow();

      expect(outcome).toMatchObject({
        event: "billing.subscription_updated",
        organizationId: organization,
      });
      expect(seen).toEqual([
        "billing.customer_linked",
        "billing.seats_synced",
        "billing.subscription_updated",
      ]);

      expect(await billing.subscription(organization).orThrow()).toMatchObject({
        id: "sub_1",
        status: "active",
        items: [{ id: "si_1", price: "price_seat" }],
      });

      const all = await billing
        .allSubscriptions({ status: "active" })
        .orThrow();

      expect(
        all.find((entry) => entry.organizationId === organization),
      ).toMatchObject({ customerId: "cus_test1", row: { id: "sub_1" } });
      expect(
        await billing.allSubscriptions({ status: "canceled" }).orThrow(),
      ).not.toContainEqual(
        expect.objectContaining({ organizationId: organization }),
      );
      const staff = await s.user("staff");
      await s.asRole(staff, { platform_permissions: ["billing.read"] });
      expect((await billing.subscription(organization).orThrow())?.["id"]).toBe(
        "sub_1",
      );
      expect(
        (await billing.allSubscriptions().orThrow()).some(
          (entry) => entry.organizationId === organization,
        ),
      ).toBe(true);
      await s.asRole(staff);
      expect(await billing.subscription(organization)).toMatchObject({
        error: { hint: "BILLING_FORBIDDEN" },
      });
      expect(await billing.allSubscriptions()).toMatchObject({
        error: { hint: "BILLING_FORBIDDEN" },
      });
      await s.service();

      // Members without billing.read cannot read the status.
      await s.asRole(member);
      expect(await billing.status(organization)).toMatchObject({
        ok: false,
        error: { hint: "BILLING_FORBIDDEN" },
      });
    } finally {
      await s.close();
    }
  });

  it("prices plans from the catalog and reads Stripe rows for readers only", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.rows(
        `create table public.bsb_test_plan_prices (
           plan_key text not null, billing_interval text not null,
           price_id text not null, live boolean not null default true,
           pack text
         );
         insert into public.bsb_test_plan_prices values
           ('pro', 'month', 'price_pro_m', true, null),
           ('pro', 'year', 'price_pro_y', true, null),
           ('old', 'month', 'price_old', false, null),
           ('credits', 'month', 'price_credits_5000', true, '5000'),
           ('credits', 'month', 'price_credits_1000', true, '1000'),
           ('credits', 'month', 'price_credits_base', true, null);`,
      );
      await s.install(["organizations", "billing"], {
        modules: {
          billing: {
            options: {
              plans: {
                table: "bsb_test_plan_prices",
                key: "plan_key",
                price: "price_id",
                interval: "billing_interval",
                active: "live",
                variant: "pack",
              },
            },
          },
        },
      });
      const owner = await s.user("owner");
      const member = await s.user("member");
      const organization = await s.organization(owner, { member });
      await s.service();

      if (
        !(await s.value<boolean>("to_regclass('stripe.invoices') is not null"))
      ) {
        await s.rows(`create schema if not exists stripe;
          create table stripe.invoices (id text primary key, customer text, status text, total bigint, created bigint);
          create table stripe.payment_methods (id text primary key, customer text, type text, created bigint);
          create table if not exists stripe.customers (id text primary key, email text, name text, created bigint)`);
      }

      await s.rows(
        `select better_supabase.link_billing_customer($1, 'cus_bs_plans')`,
        [organization],
      );
      await s.rows(`insert into stripe.invoices (id, customer, status, total, created) values
          ('in_bs_1', 'cus_bs_plans', 'paid', 1000, 1), ('in_bs_2', 'cus_bs_plans', 'open', 500, 2),
          ('in_bs_x', 'cus_someone_else', 'open', 1, 3)`);

      const price = (
        plan: string,
        interval: string | null = null,
        variant: string | null = null,
      ) =>
        s.value<string | null>(
          "better_supabase.billing_plan_price($1, $2, $3)",
          [plan, interval, variant],
        );

      expect(await price("pro")).toBe("price_pro_m");
      expect(await price("pro", "year")).toBe("price_pro_y");
      expect(await price("old")).toBeNull();
      expect(await price("credits", null, "1000")).toBe("price_credits_1000");
      expect(await price("credits")).toBe("price_credits_base");
      expect(await price("credits", null, "9")).toBeNull();

      const billing = createBilling({
        stripe: { secretKey: "sk_test_unused" },
        transport: sqlTransport(s.sql),
      });

      await s.asRole(owner);

      const invoices = await billing
        .invoices({ organizationId: organization })
        .orThrow();

      expect(invoices.map((row) => row["id"])).toEqual(["in_bs_2", "in_bs_1"]);
      await s.asRole(member);
      expect(
        (await billing.invoices({ organizationId: organization })).ok,
      ).toBe(false);
      expect(await billing.allInvoices()).toMatchObject({
        error: { hint: "BILLING_FORBIDDEN" },
      });
      await s.service();
      const staff = await s.user("staff");
      await s.asRole(staff, { platform_permissions: ["billing.read"] });
      expect(
        (
          await billing.invoices({ organizationId: organization }).orThrow()
        ).map((row) => row["id"]),
      ).toEqual(["in_bs_2", "in_bs_1"]);
      const open = await billing.allInvoices({ status: "open" }).orThrow();
      expect(
        open
          .filter((entry) => entry.organizationId === organization)
          .map((entry) => entry.row["id"]),
      ).toEqual(["in_bs_2"]);
      expect(open.some((entry) => entry.row["id"] === "in_bs_x")).toBe(false);
      expect(
        (await billing.allInvoices({ cursor: 2, limit: 5 }).orThrow()).map(
          (entry) => entry.row["id"],
        ),
      ).toContain("in_bs_1");

      await s.service();
      await s.rows(`create table if not exists stripe.tax_ids (
          id text primary key, customer text, type text, value text, country text,
          verification jsonb, created bigint);
        insert into stripe.tax_ids (id, customer, type, value, country, verification, created) values
          ('txi_bs_1', 'cus_bs_plans', 'eu_vat', 'DE123456789', 'DE', '{"status": "verified"}', 1),
          ('txi_bs_2', 'cus_bs_plans', 'gb_vat', 'GB123456789', 'GB', null, 2),
          ('txi_bs_x', 'cus_someone_else', 'eu_vat', 'NL1', 'NL', null, 3)`);
      await s.asRole(owner);
      expect(
        await billing
          .taxIds({ organizationId: organization, options: { from: "sync" } })
          .orThrow(),
      ).toEqual([
        {
          id: "txi_bs_2",
          type: "gb_vat",
          value: "GB123456789",
          country: "GB",
          verification: null,
          created: 2,
        },
        {
          id: "txi_bs_1",
          type: "eu_vat",
          value: "DE123456789",
          country: "DE",
          verification: { status: "verified" },
          created: 1,
        },
      ]);
      await s.asRole(member);
      expect(
        await billing.taxIds({
          organizationId: organization,
          options: { from: "sync" },
        }),
      ).toMatchObject({ error: { hint: "BILLING_FORBIDDEN" } });

      await s.service();

      for (const [table, columns] of [
        [
          "subscriptions",
          "id text primary key, customer text, status text, created bigint",
        ],
        [
          "subscription_items",
          "id text primary key, subscription text, price text, quantity integer, created bigint",
        ],
        ["prices", "id text primary key, unit_amount bigint, currency text"],
      ] as const) {
        if (
          !(await s.value<boolean>(
            `to_regclass('stripe.${table}') is not null`,
          ))
        ) {
          await s.rows(`create table stripe.${table} (${columns})`);
        }
      }

      await s.rows(`insert into stripe.subscriptions (id, customer, status, created) values
          ('sub_bs_old', 'cus_bs_plans', 'canceled', 1), ('sub_bs_new', 'cus_bs_plans', 'active', 5);
        insert into stripe.subscription_items (id, subscription, price, quantity, created) values
          ('si_bs_new', 'sub_bs_new', 'price_pro_y', 3, 5);
        insert into stripe.prices (id, unit_amount, currency) values ('price_pro_y', 1200, 'eur')`);
      await s.rows(`alter table stripe.subscriptions add column if not exists current_period_start bigint;
        alter table stripe.prices add column if not exists recurring jsonb;
        alter table stripe.invoices add column if not exists amount_remaining bigint;
        alter table stripe.invoices add column if not exists hosted_invoice_url text;
        alter table stripe.invoices add column if not exists invoice_pdf text;
        alter table stripe.invoices add column if not exists customer_email text;
        alter table stripe.invoices add column if not exists status_transitions jsonb;
        alter table stripe.invoices add column if not exists customer_name text;
        alter table stripe.invoices add column if not exists updated_at timestamptz;
        alter table stripe.prices add column if not exists metadata jsonb;
        insert into stripe.customers (id, email, name, created)
          values ('cus_bs_plans', 'owner@example.com', 'Example Ltd', 1)
          on conflict (id) do update set email = excluded.email, name = excluded.name;
        update stripe.prices set metadata = '{"plan": "pro"}' where id = 'price_pro_y';
        update stripe.subscriptions set current_period_start = 4 where id = 'sub_bs_new';
        update stripe.prices set recurring = '{"interval": "year", "interval_count": 1}' where id = 'price_pro_y';
        update stripe.invoices set amount_remaining = 0, hosted_invoice_url = 'https://invoice.stripe.com/i/in_bs_1',
          invoice_pdf = 'https://pay.stripe.com/invoice/in_bs_1/pdf', customer_email = 'billing@example.com',
          status_transitions = '{"finalized_at": 6, "paid_at": 7}', updated_at = to_timestamp(8)
          where id = 'in_bs_1'`);
      await s.asRole(staff, { platform_permissions: ["billing.read"] });
      expect(
        await s.rows(
          `select s.subscription, s.customer_email, s.customer_name, s.status, s.price, s.price_metadata,
             s.plan, s.quantity, s.amount, s.currency,
             s.recurring_interval, s.current_period_start = to_timestamp(4) as period_start,
             s.created = to_timestamp(5) as created, s.cancel_at_period_end
           from better_supabase.billing_platform_subscriptions() s
           where s.tenant = $1`,
          [organization],
        ),
      ).toEqual([
        {
          subscription: "sub_bs_new",
          customer_email: "owner@example.com",
          customer_name: "Example Ltd",
          status: "active",
          price: "price_pro_y",
          price_metadata: { plan: "pro" },
          plan: "pro",
          quantity: "3",
          amount: "3600",
          currency: "eur",
          recurring_interval: "year",
          period_start: true,
          created: true,
          cancel_at_period_end: false,
        },
      ]);
      await s.service();
      expect(
        await s.rows(
          `select o.name, s.plan from better_supabase.billing_platform_subscriptions() s
           join better_supabase.organizations o on o.id = s.tenant
           where s.tenant = $1`,
          [organization],
        ),
      ).toEqual([{ name: expect.any(String), plan: "pro" }]);
      expect(
        await s.rows(
          `select i.invoice, i.amount_remaining, i.finalized_at = to_timestamp(6) as finalized,
             i.paid_at = to_timestamp(7) as paid, i.hosted_invoice_url, i.invoice_pdf, i.customer_email,
             i.customer_name, i.updated_at = to_timestamp(8) as updated
           from better_supabase.billing_platform_invoices() i
           where i.tenant = $1 order by i.invoice`,
          [organization],
        ),
      ).toEqual([
        {
          invoice: "in_bs_1",
          amount_remaining: "0",
          finalized: true,
          paid: true,
          hosted_invoice_url: "https://invoice.stripe.com/i/in_bs_1",
          invoice_pdf: "https://pay.stripe.com/invoice/in_bs_1/pdf",
          customer_email: "billing@example.com",
          customer_name: "Example Ltd",
          updated: true,
        },
        {
          invoice: "in_bs_2",
          amount_remaining: null,
          finalized: null,
          paid: null,
          hosted_invoice_url: null,
          invoice_pdf: null,
          customer_email: "owner@example.com",
          customer_name: "Example Ltd",
          updated: null,
        },
      ]);
      expect(
        await s.rows(
          `select i.status, count(*)::int as n, sum(i.total)::int as total
           from better_supabase.billing_platform_invoices() i
           where i.tenant = $1 group by i.status order by i.status`,
          [organization],
        ),
      ).toEqual([
        { status: "open", n: 1, total: 500 },
        { status: "paid", n: 1, total: 1000 },
      ]);
      await s.asRole(member);
      expect(
        await s.hint(
          "select * from better_supabase.billing_platform_invoices()",
        ),
      ).toBe("BILLING_FORBIDDEN");
    } finally {
      await s.close();
    }
  });

  it("reads a tenant's subscription for the app's definer functions only", async () => {
    const s = await BlockSession.open(pool);
    const fn = `public.bsb_plan_of_${crypto.randomUUID().slice(0, 8)}`;

    try {
      await s.install(["organizations", "billing"]);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const organization = await s.organization(owner, { member });
      await s.service();

      if (
        !(await s.value<boolean>(
          "to_regclass('stripe.subscription_items') is not null",
        ))
      ) {
        await s.rows(`create schema if not exists stripe;
          create table stripe.subscriptions (id text primary key, customer text, status text, created bigint);
          create table stripe.subscription_items (id text primary key, subscription text, price text, quantity integer, created bigint)`);
      }

      await s.rows(
        "select better_supabase.link_billing_customer($1, 'cus_bs_internal')",
        [organization],
      );
      await s.rows(`insert into stripe.subscriptions (id, customer, status, created) values ('sub_bs_internal', 'cus_bs_internal', 'active', 1);
        insert into stripe.subscription_items (id, subscription, price, quantity, created) values ('si_bs_internal', 'sub_bs_internal', 'price_team', 1, 1)`);
      await s.client.query(`
        create function ${fn}(tenant uuid) returns text
        language sql stable security definer set search_path = '' as $$
          select better_supabase.billing_tenant_subscription(tenant) -> 'items' -> 0 ->> 'price'
        $$;
        grant execute on function ${fn}(uuid) to authenticated;`);
      await s.asRole(member);
      expect(
        await s.hint("better_supabase.billing_subscription($1)", [
          organization,
        ]),
      ).toBe("BILLING_FORBIDDEN");
      expect(await s.value(`${fn}($1)`, [organization])).toBe("price_team");
      expect(
        await s.hint("better_supabase.billing_tenant_subscription($1)", [
          organization,
        ]),
      ).toMatch(/permission denied for function billing_tenant_subscription/);
      await s.service();
      await s.client.query("set local role service_role");
      expect(
        await s.hint("better_supabase.billing_tenant_subscription($1)", [
          organization,
        ]),
      ).toMatch(/permission denied/);
      await s.client.query("reset role");
      await s.asRole(owner);
      expect(
        await s.value("better_supabase.billing_subscription($1) ->> 'id'", [
          organization,
        ]),
      ).toBe("sub_bs_internal");
    } finally {
      await s.close();
    }
  });

  it("reads the tables of Stripe Sync Engine 1.x", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "billing"]);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const organization = await s.organization(owner, { member });
      await s.service();

      // The shape @stripe/sync-engine 1.0.32 creates for Stripe API 2026-11-01:
      // the object in _raw_data and a generated column per field. The
      // rollback in close() restores the local stack's 0.48 stubs.
      await s.rows(`drop table if exists stripe.customers, stripe.subscriptions,
        stripe.subscription_items, stripe.prices, stripe.invoices,
        stripe.payment_methods, stripe.tax_ids cascade;
        create schema if not exists stripe;
        ${syncEngineTables}`);
      await s.rows(
        "select better_supabase.link_billing_customer($1, 'cus_1x')",
        [organization],
      );

      const item = (id: string, price: string, quantity: number) => ({
        id,
        object: "subscription_item",
        subscription: "sub_1x",
        price: { id: price, object: "price", unit_amount: 1200 },
        quantity,
        created: 2_240_000_000,
        current_period_start: 2_240_000_000,
        current_period_end: 2_242_592_000,
      });

      const rows: [string, object][] = [
        [
          "customers",
          {
            id: "cus_1x",
            object: "customer",
            email: "owner@example.com",
            name: "Example Ltd",
            created: 2_240_000_000,
            customer_account: "acct_1x",
          },
        ],
        [
          "subscriptions",
          {
            id: "sub_1x",
            object: "subscription",
            customer: "cus_1x",
            status: "active",
            created: 2_240_000_000,
            cancel_at_period_end: false,
            currency: "eur",
            items: {
              object: "list",
              data: [item("si_1x_new", "price_pro", 3)],
            },
          },
        ],
        // The engine stores an item's price as its id.
        [
          "subscription_items",
          { ...item("si_1x_new", "price_pro", 3), price: "price_pro" },
        ],
        [
          "subscription_items",
          {
            ...item("si_1x_old", "price_old", 9),
            price: "price_old",
            deleted: true,
          },
        ],
        [
          "prices",
          {
            id: "price_pro",
            object: "price",
            unit_amount: 1200,
            currency: "eur",
            recurring: { interval: "month", interval_count: 1 },
            metadata: { plan: "pro" },
          },
        ],
        [
          "invoices",
          {
            id: "in_1x",
            object: "invoice",
            customer: "cus_1x",
            status: "paid",
            total: 3600,
            created: 2_240_000_100,
            parent: {
              type: "subscription_details",
              subscription_details: { subscription: "sub_1x" },
            },
          },
        ],
        [
          "payment_methods",
          {
            id: "pm_1x",
            object: "payment_method",
            customer: "cus_1x",
            type: "card",
            card: { brand: "visa", last4: "4242" },
            created: 2_240_000_000,
          },
        ],
        [
          "tax_ids",
          {
            id: "txi_1x",
            object: "tax_id",
            customer: { id: "cus_1x", object: "customer" },
            type: "eu_vat",
            value: "DE123456789",
            country: "DE",
            verification: { status: "verified" },
            created: 2_240_000_000,
          },
        ],
      ];

      for (const [table, row] of rows) {
        await s.rows(
          `insert into stripe.${table} (_raw_data, _account_id) values ($1, 'acct_test')`,
          [JSON.stringify(row)],
        );
      }

      const calls: unknown[] = [];

      const billing = createBilling({
        stripe: {
          subscriptionItems: {
            update: async (id: string, params: unknown) => {
              calls.push({ id, params });

              return { id };
            },
          },
        } as unknown as StripeClient,
        transport: sqlTransport(s.sql),
      });

      await s.asRole(owner);
      expect(await billing.status(organization).orThrow()).toMatchObject({
        customerId: "cus_1x",
        subscription: {
          subscriptionId: "sub_1x",
          itemId: "si_1x_new",
          price: "price_pro",
          quantity: 3,
          status: "active",
        },
      });

      const subscription = await billing.subscription(organization).orThrow();

      expect(subscription).toMatchObject({
        id: "sub_1x",
        currency: "eur",
        _account_id: "acct_test",
        items: [
          {
            id: "si_1x_new",
            price: "price_pro",
            current_period_end: 2_242_592_000,
          },
        ],
      });
      expect(subscription).not.toHaveProperty("_raw_data");
      expect(
        (
          await billing.invoices({ organizationId: organization }).orThrow()
        ).map((row) => [row["id"], row["created"]]),
      ).toEqual([["in_1x", 2_240_000_100]]);
      expect(
        (await billing.paymentMethods(organization).orThrow()).map(
          (row) => (row["card"] as { last4: string }).last4,
        ),
      ).toEqual(["4242"]);
      expect(
        await billing
          .taxIds({ organizationId: organization, options: { from: "sync" } })
          .orThrow(),
      ).toMatchObject([
        { id: "txi_1x", type: "eu_vat", verification: { status: "verified" } },
      ]);
      expect(
        (await billing.customerDetails(organization).orThrow())?.[
          "customer_account"
        ],
      ).toBe("acct_1x");

      await s.service();
      expect(
        await billing
          .syncSeats({ organizationId: organization, key: "1x" })
          .orThrow(),
      ).toEqual({ quantity: 2, previousQuantity: 3, changed: true });
      expect(calls).toMatchObject([
        { id: "si_1x_new", params: { quantity: 2 } },
      ]);
      expect(
        await s.rows(
          `select s.price, s.plan, s.quantity, s.amount, s.recurring_interval,
             s.current_period_end = to_timestamp(2242592000) as period_end, s.customer_email
           from better_supabase.billing_platform_subscriptions() s where s.tenant = $1`,
          [organization],
        ),
      ).toEqual([
        {
          price: "price_pro",
          plan: null,
          quantity: "3",
          amount: "3600",
          recurring_interval: "month",
          period_end: true,
          customer_email: "owner@example.com",
        },
      ]);
      expect(
        await s.rows(
          `select i.invoice, i.subscription, i.created = to_timestamp(2240000100) as created
           from better_supabase.billing_platform_invoices() i where i.tenant = $1`,
          [organization],
        ),
      ).toEqual([{ invoice: "in_1x", subscription: "sub_1x", created: true }]);
      expect(
        (await billing.allSubscriptions({ status: "active" }).orThrow())
          .filter((entry) => entry.organizationId === organization)
          .map((entry) => entry.row["id"]),
      ).toEqual(["sub_1x"]);
    } finally {
      await s.close();
    }
  });

  it("lists every linked customer for platform staff", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "billing"]);
      const owner = await s.user("owner");
      const first = await s.organization(owner);
      const second = await s.organization(owner);
      await s.service();

      if (
        !(await s.value<boolean>("to_regclass('stripe.customers') is not null"))
      ) {
        await s.rows(`create schema if not exists stripe;
          create table stripe.customers (id text primary key, email text, name text, created bigint)`);
      }

      await s.rows(
        `select better_supabase.link_billing_customer($1, 'cus_bs_list_1'), better_supabase.link_billing_customer($2, 'cus_bs_list_2')`,
        [first, second],
      );
      await s.rows(
        "insert into stripe.customers (id, email, name, created) values ('cus_bs_list_1', 'billing@first.test', 'First', 1767225600)",
      );

      const billing = createBilling({
        stripe: { secretKey: "sk_test_unused" },
        transport: sqlTransport(s.sql),
      });

      await s.asRole(owner);
      expect(await billing.allCustomers()).toMatchObject({
        error: { hint: "BILLING_FORBIDDEN" },
      });
      await s.service();
      const staff = await s.user("staff");
      await s.asRole(staff, { platform_permissions: ["billing.read"] });

      const listed = (await billing.allCustomers().orThrow()).filter(
        (entry) =>
          entry.organizationId === first || entry.organizationId === second,
      );

      expect(
        listed.map((entry) => ({
          ...entry,
          created: entry.created?.toString(),
        })),
      ).toEqual(
        [
          {
            organizationId: first,
            customerId: "cus_bs_list_1",
            email: "billing@first.test",
            name: "First",
            created: "2026-01-01T00:00:00Z",
          },
          {
            organizationId: second,
            customerId: "cus_bs_list_2",
            email: undefined,
            name: undefined,
            created: undefined,
          },
        ].toSorted((a, b) => a.organizationId.localeCompare(b.organizationId)),
      );

      const rows = await s.rows<Record<string, unknown>>(
        "select tenant::text, customer, email from better_supabase.billing_platform_customers() where tenant = any ($1::uuid[]) order by customer",
        [[first, second]],
      );

      expect(rows).toEqual([
        {
          tenant: first,
          customer: "cus_bs_list_1",
          email: "billing@first.test",
        },
        { tenant: second, customer: "cus_bs_list_2", email: null },
      ]);
    } finally {
      await s.close();
    }
  });

  it("bills a tenant as a Stripe Accounts v2 account and records its customer", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "billing", "entitlements"]);
      const owner = await s.user("owner");
      const organization = await s.organization(owner);
      const legacy = await s.organization(owner);
      await s.service();

      const calls: [string, unknown][] = [];

      const stripe = {
        customers: {
          create: async () => {
            throw new Error("account mode never creates a v1 customer");
          },
        },
        checkout: {
          sessions: {
            create: async (params: unknown) => {
              calls.push(["checkout.create", params]);

              return { id: "cs_1", url: "https://checkout.stripe.com/c/cs_1" };
            },
          },
        },
        billingPortal: {
          sessions: {
            create: async (params: unknown) => {
              calls.push(["portal.create", params]);

              return { id: "bps_1", url: "https://billing.stripe.com/p/1" };
            },
          },
        },
        v2: {
          core: {
            accounts: {
              create: async (params: unknown) => {
                calls.push(["accounts.create", params]);

                return { id: "acct_bs_test1" };
              },
            },
          },
        },
      } as unknown as StripeClient;

      const billing = createBilling({
        stripe,
        transport: sqlTransport(s.sql),
        customerAccounts: true,
      });

      await billing
        .checkout({
          organizationId: organization,
          options: {
            price: "price_seat",
            successUrl: "https://app.test/billing",
          },
        })
        .orThrow();
      expect(calls.at(-1)).toMatchObject([
        "checkout.create",
        { customer_account: "acct_bs_test1" },
      ]);
      expect(await billing.account(organization).orThrow()).toBe(
        "acct_bs_test1",
      );
      expect(await billing.customer(organization).orThrow()).toBeUndefined();
      expect(
        await s.value(
          `better_supabase.tenant_stripe_customer('${organization}')`,
        ),
      ).toBeNull();

      const refused = async (sql: string): Promise<string> => {
        await s.client.query("savepoint refused");

        try {
          await s.client.query(sql, [legacy]);

          return "";
        } catch (error) {
          return error instanceof Error ? error.message : String(error);
        } finally {
          await s.client.query("rollback to savepoint refused");
        }
      };

      expect(
        await refused(
          "insert into better_supabase.billing_customers (tenant_id) values ($1)",
        ),
      ).toMatch(/bsb_billing_customers_party/);
      expect(
        await refused(
          "select better_supabase.link_billing_account($1, 'cus_not_an_account')",
        ),
      ).toMatch(/check constraint/);

      const outcome = await billing
        .handleStripeEvent({
          id: "evt_1",
          type: "customer.subscription.created",
          data: {
            object: {
              id: "sub_1",
              status: "active",
              customer: "cus_bs_made",
              customer_account: "acct_bs_test1",
            },
          },
        })
        .orThrow();

      expect(outcome).toMatchObject({
        event: "billing.subscription_created",
        organizationId: organization,
        customerId: "cus_bs_made",
        accountId: "acct_bs_test1",
      });
      expect(await billing.customer(organization).orThrow()).toBe(
        "cus_bs_made",
      );
      expect(
        await s.value(
          `better_supabase.tenant_stripe_customer('${organization}')`,
        ),
      ).toBe("cus_bs_made");
      expect(
        await s.value(
          "better_supabase.link_billing_customer($1, 'cus_bs_other')",
          [organization],
        ),
      ).toBe("cus_bs_made");
      expect(await billing.status(organization).orThrow()).toMatchObject({
        customerId: "cus_bs_made",
        accountId: "acct_bs_test1",
      });

      await billing.portal({
        organizationId: organization,
        options: { returnUrl: "https://app.test" },
      });
      expect(calls.at(-1)).toEqual([
        "portal.create",
        { customer_account: "acct_bs_test1", return_url: "https://app.test" },
      ]);

      await s.value("better_supabase.link_billing_customer($1, 'cus_bs_old')", [
        legacy,
      ]);
      await billing
        .checkout({
          organizationId: legacy,
          options: { price: "price_seat", successUrl: "https://a" },
        })
        .orThrow();
      expect(calls.at(-1)).toMatchObject([
        "checkout.create",
        { customer: "cus_bs_old" },
      ]);
    } finally {
      await s.close();
    }
  });
});

// One table as @stripe/sync-engine 1.0.32 creates it: `_raw_data`, the sync
// metadata, and a generated column per field. Expandable references hold the
// id; objects and arrays are jsonb; integers are bigint.
const syncEngineTable = (
  name: string,
  columns: Record<string, "text" | "ref" | "jsonb" | "bigint" | "boolean">,
): string => {
  const generated = Object.entries(columns).map(([column, type]) => {
    const value =
      type === "ref"
        ? `case when jsonb_typeof(_raw_data -> '${column}') = 'object' and _raw_data -> '${column}' ? 'id' then _raw_data -> '${column}' ->> 'id' else _raw_data ->> '${column}' end`
        : type === "jsonb"
          ? `_raw_data -> '${column}'`
          : type === "text"
            ? `_raw_data ->> '${column}'`
            : `nullif(_raw_data ->> '${column}', '')::${type}`;

    return `"${column}" ${type === "ref" ? "text" : type} generated always as (${value}) stored`;
  });

  return `create table stripe.${name} (
    _raw_data jsonb not null,
    _last_synced_at timestamptz,
    _updated_at timestamptz not null default now(),
    _account_id text not null,
    id text generated always as (_raw_data ->> 'id') stored primary key,
    ${generated.join(",\n    ")}
  );`;
};

const syncEngineTables = [
  syncEngineTable("customers", {
    email: "text",
    name: "text",
    created: "bigint",
    deleted: "boolean",
    customer_account: "text",
  }),
  syncEngineTable("subscriptions", {
    customer: "ref",
    status: "text",
    created: "bigint",
    cancel_at_period_end: "boolean",
    currency: "text",
    items: "jsonb",
  }),
  syncEngineTable("subscription_items", {
    subscription: "text",
    price: "jsonb",
    quantity: "bigint",
    created: "bigint",
    deleted: "boolean",
    current_period_start: "bigint",
    current_period_end: "bigint",
  }),
  syncEngineTable("prices", {
    unit_amount: "bigint",
    currency: "text",
    recurring: "jsonb",
    metadata: "jsonb",
  }),
  syncEngineTable("invoices", {
    customer: "ref",
    status: "text",
    total: "bigint",
    created: "bigint",
    parent: "jsonb",
  }),
  syncEngineTable("payment_methods", {
    customer: "ref",
    type: "text",
    card: "jsonb",
    created: "bigint",
  }),
  syncEngineTable("tax_ids", {
    customer: "ref",
    type: "text",
    value: "text",
    country: "text",
    verification: "jsonb",
    created: "bigint",
  }),
].join("\n");

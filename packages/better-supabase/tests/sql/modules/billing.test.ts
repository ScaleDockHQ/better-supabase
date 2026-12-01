import { describe, expect, it } from "vitest";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const billing = (options?: Record<string, unknown>) =>
  moduleBody("billing", { modules: options ? { billing: { options } } : {} })!;

describe("billing module", () => {
  it("renders webhook subscriptions with and without a plan catalog", () => {
    const bare = billing({ subscriptions: "webhook" });

    expect(bare).toContain("billing_subscriptions");
    expect(bare).toContain("select null::text");

    const planned = billing({
      subscriptions: "webhook",
      plans: { table: "app.plans", key: "slug", price: "price" },
    });

    expect(planned).toContain(`p."price"::text`);
    expect(() => billing({ subscriptions: "polling" })).toThrow(
      'must be "sync-engine" or "webhook"',
    );
  });

  it("resolves plan keys through the app's catalog", () => {
    expect(billing()).toContain("select null::text");

    const sql = billing({
      plans: {
        table: "app.plans",
        key: "slug",
        price: "price",
        interval: "every",
        active: "on_sale",
      },
    });

    expect(unnamedChecks(sql)).toContain(`from "app"."plans" p`);
    expect(unnamedChecks(sql)).toContain(
      `p."slug"::text = billing_plan_price.plan`,
    );
    expect(unnamedChecks(sql)).toContain(
      `p."every"::text = billing_plan_price.billing_interval`,
    );
    expect(unnamedChecks(sql)).toContain(`and p."on_sale"`);

    const variants = billing({
      plans: { table: "plans", interval: "every", variant: "pack" },
    });

    expect(variants).toContain(
      `and (billing_plan_price.variant is null or p."pack"::text = billing_plan_price.variant)`,
    );
    expect(variants).toContain(
      `order by (p."pack" is null) desc, (p."every"::text = 'month') desc, 1`,
    );
    expect(billing({ plans: { table: "plans" } })).toContain(
      `select p."stripe_price_id"::text from "public"."plans" p`,
    );
    expect(() => billing({ plans: [] })).toThrow(/must be \{ table/);
    expect(() => billing({ plans: { table: "a.b.c" } })).toThrow(
      /"table" or "schema.table"/,
    );
    expect(() =>
      billing({ plans: { table: "plans", key: "Bad Key" } }),
    ).toThrow(/lowercase identifier/);
  });

  it("references the tenant table through the mapping", () => {
    expect(billing()).not.toContain("billing_customers_tenant_fkey");
    expect(billing({ tenantKey: "app.accounts.account_id" })).toContain(
      `foreign key ("tenant_id") references "app"."accounts" ("account_id") on delete cascade`,
    );

    const withOrganizations = renderBlocks(["organizations", "billing"]).find(
      (file) => file.module === "billing" && file.kind === "schema",
    )!.contents;

    expect(withOrganizations).toContain(
      'add constraint "billing_customers_tenant_fkey"\n  foreign key ("tenant_id") references "better_supabase"."organizations" ("id") on delete cascade;',
    );

    const off = renderBlocks(["organizations", "billing"], {
      modules: { billing: { options: { tenantKey: false } } },
    }).find((file) => file.module === "billing" && file.kind === "schema")!;

    expect(off.contents).not.toContain("billing_customers_tenant_fkey");
    expect(() => billing({ tenantKey: "accounts" })).toThrow(
      /schema.table.column/,
    );
    expect(() => billing({ tenantKey: 1 })).toThrow(/or false/);
  });

  it("reads invoices, payment methods and the customer from the Sync Engine", () => {
    const sql = billing();
    expect(unnamedChecks(sql)).toContain(
      "'invoices', 'payment_methods', 'subscriptions', 'customers', 'tax_ids'",
    );
    expect(unnamedChecks(sql)).toContain(
      `"billing_stripe_rows"(billing_tax_ids.tenant, 'tax_ids', 100)`,
    );
    expect(unnamedChecks(sql)).toContain("'created', t -> 'created'");
    expect(unnamedChecks(sql)).toContain(
      "select (coalesce(to_jsonb(x.*) -> ''_raw_data'', ''{}''::jsonb) || (to_jsonb(x.*) - ''_raw_data'')) as row from stripe.%I x",
    );
    expect(unnamedChecks(sql)).toContain(
      `grant execute on function "better_supabase"."billing_tax_ids"(uuid) to authenticated, service_role;`,
    );
    expect(unnamedChecks(sql)).toContain(
      `"billing_stripe_rows"(billing_invoices.tenant, 'invoices'`,
    );
    expect(unnamedChecks(sql)).toContain("BILLING_FORBIDDEN");
  });

  it("reads Sync Engine 1.x and 0.48 subscription items alike", () => {
    const sql = unnamedChecks(billing());
    const start = sql.indexOf('"billing_subscription_item"(tenant');
    const item = sql.slice(start, sql.indexOf("$$;", start));
    const price = "coalesce(r.item -> 'price' ->> 'id', r.item ->> 'price')";

    expect(item).toContain(
      "cross join lateral (select (coalesce(to_jsonb(i.*) -> '_raw_data', '{}'::jsonb) || (to_jsonb(i.*) - '_raw_data')) as item) r",
    );
    expect(item).toContain(`'price', ${price}`);
    expect(item).toContain(`($2::text is null or ${price} = $2)`);
    expect(item).toContain(
      "and not coalesce((r.item ->> 'deleted')::boolean, false)",
    );
    expect(item).not.toContain("i.price");
    expect(sql).toContain(
      "where i.subscription = s.id and not coalesce((r.item ->> 'deleted')::boolean, false)",
    );
    expect(sql).toContain("($1::text is null or s.status::text = $1)");
    expect(sql).toContain("($1::text is null or x.status::text = $1)");
    expect(sql).toContain(
      "x.row -> 'parent' -> 'subscription_details' ->> 'subscription'",
    );
  });

  it("compares the Sync Engine's enum statuses as text in the platform lists", () => {
    const sql = billing();

    expect(sql).toContain("($1::text is null or s.status::text = $1)");
    expect(sql).toContain("($1::text is null or x.status::text = $1)");
    expect(sql).not.toMatch(/\b[sx]\.status = \$1/u);
  });

  it("composes the billing page from the status, invoice and usage reads", () => {
    const sql = billing();
    expect(unnamedChecks(sql)).toContain(
      `"billing_status"(billing_overview.tenant)`,
    );
    expect(unnamedChecks(sql)).toContain(
      `"billing_invoices"(billing_overview.tenant, billing_overview.invoice_limit)`,
    );
    expect(unnamedChecks(sql)).toContain(
      `grant execute on function "better_supabase"."billing_overview"(uuid, integer) to authenticated, service_role;`,
    );
  });

  it("reads a tenant's subscription unchecked for the owner's functions only", () => {
    const sql = billing();
    expect(unnamedChecks(sql)).toContain(
      'create or replace function "better_supabase"."billing_tenant_subscription"(tenant uuid)',
    );
    expect(unnamedChecks(sql)).toContain(
      'revoke execute on function "better_supabase"."billing_tenant_subscription"(uuid) from public, anon, authenticated, service_role;',
    );
    expect(unnamedChecks(sql)).not.toMatch(
      /grant execute on function "better_supabase"\."billing_tenant_subscription"/,
    );
    expect(unnamedChecks(sql)).toContain(
      'return "better_supabase"."billing_tenant_subscription"(billing_subscription.tenant);',
    );
  });

  it("lists every linked customer for platform staff", () => {
    const sql = billing();
    expect(unnamedChecks(sql)).toContain(
      'create or replace function "better_supabase"."billing_platform_customers"()',
    );
    expect(unnamedChecks(sql)).toContain(
      "Not allowed to read every tenant''s billing",
    );
    expect(unnamedChecks(sql)).toContain(
      'from "better_supabase"."billing_platform_customers"() c',
    );
    expect(unnamedChecks(sql)).toContain(
      'grant execute on function "better_supabase"."billing_all_customers"() to authenticated, service_role;',
    );
  });

  it("checks readAll with the read key unless readAll is set", () => {
    const sql = (permissions: Record<string, string>) =>
      moduleBody("billing", { modules: { billing: { permissions } } })!;

    expect(sql({ read: "billing.view" })).toContain(
      "better_supabase.is_platform('billing.view')",
    );
    expect(
      sql({ read: "billing.view", readAll: "platform.billing" }),
    ).toContain("better_supabase.is_platform('platform.billing')");
  });

  it("stores a Stripe Accounts v2 account and upgrades the table in place", () => {
    const sql = billing();
    const table = '"better_supabase"."billing_customers"';

    expect(unnamedChecks(sql)).toContain(
      `"stripe_customer_id" text unique check ("stripe_customer_id" ~ '^cus_')`,
    );
    expect(unnamedChecks(sql)).toContain(
      `"stripe_customer_account_id" text unique check ("stripe_customer_account_id" ~ '^acct_')`,
    );
    expect(unnamedChecks(sql)).toContain(
      `alter table ${table} alter column "stripe_customer_id" drop not null;`,
    );
    expect(sql).toContain(
      `add constraint bsb_billing_customers_party check ("stripe_customer_id" is not null or "stripe_customer_account_id" is not null);`,
    );
    expect(unnamedChecks(sql)).toContain(
      `on conflict ("tenant_id") do update set "stripe_customer_id" = excluded."stripe_customer_id"\n    where b."stripe_customer_id" is null;`,
    );
    expect(unnamedChecks(sql)).toContain(
      `or b."stripe_customer_account_id" = billing_customer_tenant.customer`,
    );
    expect(unnamedChecks(sql)).toContain(
      'grant execute on function "better_supabase"."link_billing_account"(uuid, text) to service_role;',
    );
    expect(unnamedChecks(sql)).toContain(
      'grant execute on function "better_supabase"."billing_account"(uuid) to authenticated, service_role;',
    );
  });
});

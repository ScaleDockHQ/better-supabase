import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const body = () => moduleBody("vercel-marketplace", { modules: {} })!;
const fn = (name: string) => `"better_supabase"."${name}"`;

describe("vercel-marketplace module", () => {
  it("keeps installations, resources, plans, invoices and meter reports", () => {
    const sql = body();

    for (const table of [
      "marketplace_installations",
      "marketplace_resources",
      "marketplace_plans",
      "marketplace_invoices",
      "marketplace_meter_reports",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
    }
  });

  it("guards invoices by event time so an older event never wins", () => {
    expect(body()).toMatch(/where [^\n]*"event_at" <= excluded\."event_at"/);
  });

  it("grants every function but the two tenant reads to the service role only", () => {
    const sql = body();

    expect(sql).toContain(
      `grant execute on function ${fn("record_marketplace_invoice")}(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;`,
    );

    expect(
      sql.match(/grant execute on function [^;]*to [^;]*authenticated[^;]*;/g),
    ).toEqual([
      `grant execute on function ${fn("marketplace_installation_for")}(text) to authenticated, service_role;`,
      `grant execute on function ${fn("marketplace_resources_for")}(text) to authenticated, service_role;`,
    ]);
  });

  it("stores the invoice total in minor units with an ISO 4217 currency", () => {
    const sql = body();

    expect(sql).toContain('"total_minor" bigint not null default 0');
    expect(sql).toContain(`"currency" text not null default 'USD'`);
    expect(sql).toContain(`check ("currency" ~ '^[A-Z]{3}$')`);
  });

  it("upgrades stored totals with each currency's minor units", () => {
    const [plan] = upgradePlan([{ module: "vercel-marketplace", version: 3 }], {
      modules: { "vercel-marketplace": {} },
    });

    const sql = plan?.steps.map((step) => step.sql).join("\n") ?? "";

    expect(plan?.to).toBe(4);
    expect(sql).toContain(`set "currency" = upper("currency")`);
    expect(sql).toContain("power(10::numeric, (select c.units from (values");
    expect(sql).toContain("drop column total;");
  });

  it("refuses a default currency that is not a code", () => {
    expect(() =>
      moduleBody("vercel-marketplace", {
        modules: { "vercel-marketplace": { options: { currency: "dollar" } } },
      }),
    ).toThrow(/ISO 4217/);
  });

  it("answers the tenant reads for members and leaves out secret handles", () => {
    const sql = body();

    expect(sql).toContain(
      "where m.id::text = marketplace_installation_for.tenant",
    );
    expect(sql).toContain("- 'access_token_secret_id'");
    expect(sql).toContain("- 'secret_refs'");
  });
});

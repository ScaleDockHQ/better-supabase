import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import {
  createDataLifecycle,
  createFiscalRetention,
  createOrganizationPurger,
  sqlTransport,
} from "../../src/blocks/data-lifecycle/index.ts";
import { createInvoices } from "../../src/blocks/invoices/index.ts";
import { money } from "../../src/commerce/money.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const eur = (amount: bigint) => money(amount, "EUR");

describe.skipIf(!live)("fiscal retention", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  const setup = async (s: BlockSession) => {
    const owner = await s.user("owner");
    await s.install(["organizations", "invoices", "data-lifecycle"]);
    const org = await s.organization(owner);
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });
    const customer = { type: "company", id: crypto.randomUUID() };
    await s.as(owner);

    const draft = async (title: string) =>
      invoices
        .create({
          organizationId: org,
          input: { title, note: "Jane Doe, Main Street 1" },
          lines: [{ description: "Work", unitAmount: eur(1000n) }],
        })
        .orThrow();

    const issued = await invoices
      .issue({ invoiceId: (await draft("Issued")).id })
      .orThrow();

    const open = await draft("Draft");

    // No record type backs the company here, so the test names it directly.
    await s.client.query(
      "update better_supabase.invoices set company_type = $2, company_id = $3 where tenant_id = $1",
      [org, customer.type, customer.id],
    );

    return { owner, org, customer, invoices, issued, open, transport };
  };

  it("stamps retain_until at the end of the fiscal year plus 7 or 10 years", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { org, issued } = await setup(s);
      await s.service();
      await s.client.query("set local role service_role");
      const fiscal = createFiscalRetention({ transport: sqlTransport(s.sql) });

      const stamped = await fiscal.stamp(org).orThrow();

      expect(stamped["better_supabase.invoices"]).toBe(1);

      const expected = async (years: number) =>
        s.value<string>(
          `(date_trunc('year', current_date) + interval '${String(years + 1)} years' - interval '1 day')::date::text`,
        );

      const until = () =>
        s.value<string>(
          "(select retain_until::text from better_supabase.fiscal_retained where table_name = 'better_supabase.invoices' and row_key = $1)",
          [issued.id],
        );

      expect(await until()).toBe(await expected(7));
      expect((await fiscal.organization(org).orThrow()).years).toBe(7);

      await fiscal
        .setOrganization({ organizationId: org, extended: true })
        .orThrow();

      expect(await until()).toBe(await expected(10));
      expect(await fiscal.organization(org).orThrow()).toMatchObject({
        extended: true,
        years: 10,
      });

      // A shorter period never shortens a stamp.
      await fiscal
        .setOrganization({ organizationId: org, extended: false })
        .orThrow();
      await fiscal.stamp(org).orThrow();

      expect(await until()).toBe(await expected(10));
    } finally {
      await s.close();
    }
  });

  it("anonymizes held invoices and deletes the unheld ones in an erasure", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { org, customer, issued, open } = await setup(s);
      await s.service();
      await s.client.query("set local role service_role");
      const lifecycle = createDataLifecycle({ transport: sqlTransport(s.sql) });

      const request = await lifecycle
        .openDataSubjectRequest({
          organizationId: org,
          kind: "erasure",
          requester: "jane@example.test",
          subject: customer,
        })
        .orThrow();

      await lifecycle
        .verifyDataSubjectRequest({ requestId: request.id, method: "email" })
        .orThrow();

      const result = await lifecycle
        .executeErasure({ requestId: request.id })
        .orThrow();

      expect(result.blanked["better_supabase.invoices"]).toBe(1);
      expect(result.removed["better_supabase.invoices"]).toBe(1);

      const rows = await s.rows<{ id: string; note: string | null }>(
        "select id, note from better_supabase.invoices where tenant_id = $1",
        [org],
      );

      expect(rows).toEqual([{ id: issued.id, note: null }]);
      expect(rows.some((row) => row.id === open.id)).toBe(false);
    } finally {
      await s.close();
    }
  });

  it("archives held rows, exports them and removes the rest on organization deletion", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { org, issued } = await setup(s);
      await s.service();
      await s.client.query("set local role service_role");
      const transport = sqlTransport(s.sql);
      const lifecycle = createDataLifecycle({ transport });
      await lifecycle
        .requestOrganizationDeletion({
          organizationId: org,
          options: { grace: "0 seconds" },
        })
        .orThrow();

      const uploads = new Map<string, string>();

      const storage = {
        from: () => ({
          upload: async (path: string, body: Blob) => {
            uploads.set(path, await body.text());

            return { data: { path }, error: null };
          },
          createSignedUrl: () => Promise.resolve({ data: null, error: null }),
          list: () => Promise.resolve({ data: [], error: null }),
          remove: () => Promise.resolve({ data: [], error: null }),
        }),
      };

      const purger = createOrganizationPurger({
        transport,
        fiscalArchive: { storage },
      });

      const purge = await purger.purge(org).orThrow();

      expect(purge.fiscalArchive?.files).toContain(
        `fiscal-archive/${org}/better_supabase.invoices.ndjson`,
      );
      expect(
        uploads.get(`fiscal-archive/${org}/better_supabase.invoices.ndjson`),
      ).toContain(issued.id);

      expect(
        await s.value<number>(
          "(select count(*)::int from better_supabase.invoices where tenant_id = $1)",
          [org],
        ),
      ).toBe(0);

      const fiscal = createFiscalRetention({ transport });
      const page = await fiscal.archiveRows({ organizationId: org }).orThrow();
      const invoice = page.rows.find((row) => row.key === issued.id);

      expect(invoice?.table).toBe("better_supabase.invoices");
      expect(
        page.rows.some((row) => row.table.endsWith(".invoice_lines")),
      ).toBe(true);
      expect(invoice?.data).toMatchObject({ title: "Issued" });
      expect((await fiscal.organization(org).orThrow()).archived).toBe(
        page.rows.length,
      );
      expect(await fiscal.purgeArchive().orThrow()).toBe(0);
    } finally {
      await s.close();
    }
  });
});

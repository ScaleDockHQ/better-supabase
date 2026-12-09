import { describe, expect, it } from "vitest";

import {
  createFiscalRetention,
  createOrganizationPurger,
} from "../../../src/blocks/data-lifecycle/index.ts";

const recorder = (reply: (fn: string) => unknown) => {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(reply(fn));
      },
    },
  };
};

describe("createFiscalRetention", () => {
  it("sets the 10-year flag and reads the status", async () => {
    const { calls, transport } = recorder((fn) =>
      fn === "set_fiscal_retention"
        ? { tenant_id: "o1", extended: true }
        : {
            extended: true,
            years: 10,
            held: 3,
            archived: 1,
            retainUntil: "2036-12-31",
          },
    );

    const fiscal = createFiscalRetention({ transport });

    expect(
      await fiscal
        .setOrganization({ organizationId: "o1", extended: true })
        .orThrow(),
    ).toEqual({ organizationId: "o1", extended: true });

    expect(await fiscal.organization("o1").orThrow()).toEqual({
      organizationId: "o1",
      extended: true,
      years: 10,
      held: 3,
      archived: 1,
      retainUntil: "2036-12-31",
    });

    expect(calls).toEqual([
      ["set_fiscal_retention", { tenant: "o1", extended: true }],
      ["get_fiscal_retention", { tenant: "o1" }],
    ]);
  });

  it("exports the archive as one NDJSON file per table", async () => {
    const pages = [
      {
        rows: [
          {
            id: "a1",
            table: "public.invoices",
            key: "i1",
            data: { title: "One" },
            retainUntil: "2034-12-31",
            archivedAt: "2027-01-01T00:00:00Z",
          },
        ],
        after: "a1",
      },
      {
        rows: [
          {
            id: "a2",
            table: "public.invoice_lines",
            key: "l1",
            data: { description: "Work" },
            retainUntil: "2034-12-31",
            archivedAt: "2027-01-01T00:00:00Z",
          },
        ],
        after: null,
      },
    ];

    const { calls, transport } = recorder((fn) =>
      fn === "archive_fiscal_rows"
        ? { "public.invoices": 1 }
        : (pages.shift() ?? { rows: [], after: null }),
    );

    const uploads = new Map<string, string>();

    const storage = {
      from: (bucket: string) => ({
        upload: async (path: string, body: Blob) => {
          uploads.set(`${bucket}/${path}`, await body.text());

          return { data: { path }, error: null };
        },
        createSignedUrl: () => Promise.resolve({ data: null, error: null }),
        list: () => Promise.resolve({ data: [], error: null }),
        remove: () => Promise.resolve({ data: [], error: null }),
      }),
    };

    const result = await createFiscalRetention({ transport })
      .exportArchive({ organizationId: "o1", storage })
      .orThrow();

    expect(result).toEqual({
      organizationId: "o1",
      bucket: "data-exports",
      files: [
        "fiscal-archive/o1/public.invoices.ndjson",
        "fiscal-archive/o1/public.invoice_lines.ndjson",
      ],
      rows: 2,
    });

    expect(
      JSON.parse(
        uploads.get("data-exports/fiscal-archive/o1/public.invoices.ndjson") ??
          "",
      ),
    ).toMatchObject({ key: "i1", data: { title: "One" } });

    expect(calls.map(([fn]) => fn)).toEqual([
      "archive_fiscal_rows",
      "list_fiscal_archive",
      "list_fiscal_archive",
    ]);
    expect(calls[2]?.[1]).toMatchObject({ after: "a1" });
  });

  it("stamps, archives, pages and purges through the service functions", async () => {
    const replies: Record<string, unknown> = {
      list_fiscal_archive: { rows: [], after: null },
      purge_fiscal_archive: { deleted: 3 },
    };

    const { calls, transport } = recorder(
      (fn) => replies[fn] ?? { "public.invoices": 2 },
    );

    const fiscal = createFiscalRetention({ transport });

    expect(await fiscal.stamp("o1").orThrow()).toEqual({
      "public.invoices": 2,
    });
    expect(await fiscal.stamp().orThrow()).toEqual({ "public.invoices": 2 });
    expect(await fiscal.archive("o1").orThrow()).toEqual({
      "public.invoices": 2,
    });

    expect(
      await fiscal
        .archiveRows({
          organizationId: "o1",
          table: "public.invoices",
          after: "a1",
          pageSize: 5,
        })
        .orThrow(),
    ).toEqual({ rows: [], after: undefined });

    expect(await fiscal.purgeArchive(10).orThrow()).toBe(3);

    expect(calls).toEqual([
      ["stamp_fiscal_retention", { tenant: "o1" }],
      ["stamp_fiscal_retention", { tenant: undefined }],
      ["archive_fiscal_rows", { tenant: "o1" }],
      [
        "list_fiscal_archive",
        {
          tenant: "o1",
          table_name: "public.invoices",
          after: "a1",
          page_size: 5,
        },
      ],
      ["purge_fiscal_archive", { max_rows: 10 }],
    ]);
  });

  it("stops the export when an upload fails", async () => {
    const { transport } = recorder((fn) =>
      fn === "list_fiscal_archive"
        ? {
            rows: [
              {
                id: "a1",
                table: "public.invoices",
                key: "i1",
                data: {},
                retainUntil: "2034-12-31",
                archivedAt: "2027-01-01T00:00:00Z",
              },
            ],
            after: null,
          }
        : {},
    );

    const storage = {
      from: () => ({
        upload: () =>
          Promise.resolve({ data: null, error: { message: "full" } }),
        createSignedUrl: () => Promise.resolve({ data: null, error: null }),
        list: () => Promise.resolve({ data: [], error: null }),
        remove: () => Promise.resolve({ data: [], error: null }),
      }),
    };

    const result = await createFiscalRetention({ transport }).exportArchive({
      organizationId: "o1",
      storage,
      bucket: "archive",
    });

    expect(result.ok).toBe(false);
  });
});

describe("the purger's fiscal archive", () => {
  const uploads: string[] = [];

  const storage = {
    from: () => ({
      upload: (path: string) => {
        uploads.push(path);

        return Promise.resolve({ data: { path }, error: null });
      },
      createSignedUrl: () => Promise.resolve({ data: null, error: null }),
      list: () => Promise.resolve({ data: [], error: null }),
      remove: () => Promise.resolve({ data: [], error: null }),
    }),
  };

  const replies: Record<string, unknown> = {
    organization_credential_refs: [],
    list_fiscal_archive: {
      rows: [
        {
          id: "a1",
          table: "public.invoices",
          key: "i1",
          data: {},
          retainUntil: "2034-12-31",
          archivedAt: "2027-01-01T00:00:00Z",
        },
      ],
      after: null,
    },
    purge_organization: { organizationId: "o1", deleted: {} },
  };

  const reply = (fn: string): unknown => replies[fn] ?? {};

  it("writes the archive export before it purges", async () => {
    const { calls, transport } = recorder(reply);

    const purge = await createOrganizationPurger({
      transport,
      schema: "app",
      fiscalArchive: { storage },
    })
      .purge("o1")
      .orThrow();

    expect(purge.fiscalArchive?.files).toEqual([
      "fiscal-archive/o1/public.invoices.ndjson",
    ]);
    expect(uploads).toEqual(["fiscal-archive/o1/public.invoices.ndjson"]);

    const order = calls.map(([fn]) => fn);

    expect(order.indexOf("list_fiscal_archive")).toBeLessThan(
      order.indexOf("purge_organization"),
    );
  });

  it("does not purge when the archive export fails", async () => {
    const { calls, transport } = recorder((fn) => {
      if (fn === "archive_fiscal_rows") {
        throw new Error("down");
      }

      return reply(fn);
    });

    const result = await createOrganizationPurger({
      transport,
      fiscalArchive: { storage },
    }).purge("o1");

    expect(result.ok).toBe(false);
    expect(calls.map(([fn]) => fn)).not.toContain("purge_organization");
  });
});

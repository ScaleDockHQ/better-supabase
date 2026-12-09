import { describe, expect, it } from "vitest";

import { createFiscalRetention } from "../../../src/blocks/data-lifecycle/index.ts";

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
});

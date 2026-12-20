import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { describe, expect, it } from "vitest";

import type { DataExporterOptions } from "../../../src/blocks/data-lifecycle/index.ts";

import { createDataExporter } from "../../../src/blocks/data-lifecycle/index.ts";
import { parseCsv } from "../../../src/core/csv.ts";

const ID = "11111111-1111-4111-8111-111111111111";
const ORG = "22222222-2222-4222-8222-222222222222";
const PROJECT = "33333333-3333-4333-8333-333333333333";

const column = (
  name: string,
  type: string,
  nullable = false,
  values: readonly string[] | null = null,
) => ({ name, type, nullable, values });

const TABLES = [
  {
    name: "public.projects",
    columns: [
      column("id", "uuid"),
      column("organization_id", "uuid"),
      column("name", "text"),
      column("budget", "numeric", true),
      column("tags", "text[]", true),
      column("settings", "jsonb"),
      column("status", "public.project_status", false, ["open", "on hold (x)"]),
      column("created_at", "timestamp with time zone"),
    ],
    keyColumns: ["id"],
    references: [],
  },
  {
    name: "public.tasks",
    columns: [
      column("id", "bigint"),
      column("project_id", "uuid", true),
      column("_rank", "public.ltree", true),
      column("due_on", "date", true),
    ],
    keyColumns: ["organization_id", "id"],
    references: [
      {
        table: "public.projects",
        columns: ["project_id"],
        targetColumns: ["id"],
      },
      // Its column is left out of the export.
      {
        table: "public.projects",
        columns: ["secret_id"],
        targetColumns: ["id"],
      },
      // The requester may not export this table.
      { table: "hr.contracts", columns: ["project_id"], targetColumns: ["id"] },
    ],
  },
  {
    name: "public.kinds",
    columns: [
      column("small", "smallint"),
      column("whole", "integer"),
      column("ratio", "double precision"),
      column("active", "boolean"),
      column("starts_at", "timestamp without time zone"),
      column("opens", "time without time zone"),
      column("email", "extensions.citext"),
      column("scores", "integer[]"),
      { name: "odd" },
    ],
    keyColumns: null,
    references: null,
  },
  {
    name: "public.empty",
    columns: [column("id", "uuid")],
    keyColumns: ["id"],
    references: [],
  },
];

const ROWS: Record<string, readonly Record<string, unknown>[]> = {
  "public.projects": [
    {
      id: PROJECT,
      name: "-Launch",
      budget: 12.5,
      status: "on hold (x)",
      tags: ["a", "b"],
      settings: { color: "red" },
      created_at: "2026-01-01T00:00:00.123456+00:00",
      organization_id: ORG,
    },
  ],
  "public.tasks": [
    { id: 1, project_id: PROJECT, _rank: "a", due_on: "2026-02-01" },
  ],
  "public.kinds": [
    {
      small: 1,
      whole: 2,
      ratio: 0.5,
      active: true,
      starts_at: "2026-01-01T09:00:00",
      opens: "09:00:00",
      email: "ada@example.com",
      scores: [1, 2],
      odd: "x",
    },
  ],
  "public.empty": [],
  customer: [{ name: "Ada", note: null }],
};

interface Upload {
  readonly text: string;
  readonly contentType: string;
}

/** Runs an export of `tables` and returns the files it stored. */
async function exported(
  options: Partial<DataExporterOptions>,
  tables: readonly string[] = ["public.projects", "public.tasks"],
) {
  const files = new Map<string, Upload>();
  const calls: string[] = [];

  const row = {
    id: ID,
    subject: "organization",
    user_id: null,
    tenant_id: ORG,
    bucket: "data-exports",
    error: null,
    requested_by: null,
    requested_at: "2026-10-06T12:00:00Z",
    completed_at: null,
    expires_at: null,
  };

  const done = await createDataExporter({
    transport: {
      call: (_schema, fn, args) => {
        calls.push(fn);

        switch (fn) {
          case "claim_data_export": {
            return Promise.resolve({
              ...row,
              status: "running",
              files: [],
              tables,
            });
          }

          case "data_export_columns": {
            return Promise.resolve(TABLES);
          }

          case "data_export_rows": {
            return Promise.resolve({
              rows: ROWS[String(args["table_name"])],
              after: null,
            });
          }

          default: {
            return Promise.resolve({
              ...row,
              status: "ready",
              files: args["files"],
            });
          }
        }
      },
    },
    storage: {
      from: () => ({
        upload: async (
          path: string,
          body: Blob,
          { contentType }: { contentType: string },
        ) => {
          files.set(path.replace(`${ID}/`, ""), {
            text: await body.text(),
            contentType,
          });

          return { data: { path }, error: null };
        },
      }),
      // SAFETY: the exporter only uploads.
    } as unknown as DataExporterOptions["storage"],
    ...options,
  })
    .run({ exportId: ID })
    .orThrow();

  const json = (name: string): Record<string, unknown> =>
    JSON.parse(files.get(name)?.text ?? "null");

  return { files, calls, json, paths: done.files };
}

describe("export metadata", () => {
  it("is off by default", async () => {
    const { files, calls } = await exported({});

    expect([...files.keys()]).toEqual([
      "public.projects.ndjson",
      "public.tasks.ndjson",
    ]);
    expect(calls).not.toContain("data_export_columns");
  });

  it("writes a JSON Schema the NDJSON lines validate against", async () => {
    const { files, json, paths } = await exported({
      metadata: {
        schemaBaseUrl: "https://app.example.com/schemas/",
        describe: ({ table, column: name }) =>
          table === "public.projects" && name === "budget"
            ? "In euros"
            : undefined,
      },
    });

    expect(paths).toEqual(
      [
        "public.projects.ndjson",
        "public.tasks.ndjson",
        "catalog.jsonld",
        "public.projects.schema.json",
        "public.tasks.schema.json",
      ].map((name) => `${ID}/${name}`),
    );

    const schema = json("public.projects.schema.json");
    const ajv = new Ajv2020({ strict: false });
    addFormats(ajv);
    const validate = ajv.compile(schema);
    const line = JSON.parse(files.get("public.projects.ndjson")?.text ?? "");

    expect([validate(line), validate.errors]).toEqual([true, null]);
    expect(validate({ ...line, status: "closed" })).toBe(false);
    expect(validate({ ...line, id: "1" })).toBe(false);

    expect(schema).toMatchObject({
      $schema: "https://json-schema.org/draft/2020-12/schema",
      $id: "https://app.example.com/schemas/public.projects.schema.json",
      title: "public.projects",
      properties: { budget: { description: "In euros" } },
      "x-primaryKey": ["id"],
    });

    // A key with an omitted column says nothing, and a reference needs both ends.
    const tasks = json("public.tasks.schema.json");

    expect(tasks).not.toHaveProperty("x-primaryKey");
    expect(tasks["x-foreignKeys"]).toEqual([
      {
        table: "public.projects",
        columns: ["project_id"],
        targetColumns: ["id"],
      },
    ]);
    // A type without a JSON form accepts any value.
    expect(tasks["properties"]).toMatchObject({ _rank: {} });
  });

  it("writes CSVW metadata that matches the CSV headers", async () => {
    const { files, json, paths } = await exported({
      format: "csv",
      metadata: true,
    });

    expect(paths.slice(2)).toEqual([
      `${ID}/catalog.jsonld`,
      `${ID}/csv-metadata.json`,
    ]);
    expect(files.get("csv-metadata.json")?.contentType).toBe(
      "application/csvm+json",
    );

    const group = json("csv-metadata.json") as {
      "@context": string;
      tables: {
        url: string;
        tableSchema: {
          columns: { titles: string; name: string }[];
          primaryKey?: string[];
          foreignKeys?: unknown;
        };
      }[];
    };

    expect(group["@context"]).toBe("http://www.w3.org/ns/csvw");

    for (const { url, tableSchema } of group.tables) {
      const [header] = parseCsv(files.get(url)?.text ?? "");

      expect(tableSchema.columns.map(({ titles }) => titles)).toEqual(header);
    }

    const [projects, tasks] = group.tables;

    expect(projects?.tableSchema).toEqual({
      columns: [
        {
          name: "id",
          titles: "id",
          datatype: expect.objectContaining({ base: "string" }),
          required: true,
        },
        {
          name: "organization_id",
          titles: "organization_id",
          datatype: expect.objectContaining({ base: "string" }),
          required: true,
        },
        // Empty text is an empty cell, so it is not `required`.
        { name: "name", titles: "name" },
        { name: "budget", titles: "budget", datatype: "decimal" },
        { name: "tags", titles: "tags", datatype: "json" },
        {
          name: "settings",
          titles: "settings",
          datatype: "json",
          required: true,
        },
        {
          name: "status",
          titles: "status",
          datatype: {
            base: "string",
            format: String.raw`^(open|on hold \(x\))$`,
          },
          required: true,
        },
        {
          name: "created_at",
          titles: "created_at",
          datatype: "dateTimeStamp",
          required: true,
        },
      ],
      primaryKey: ["id"],
    });

    // A CSVW name can't start with an underscore.
    expect(tasks?.tableSchema.columns[2]).toEqual({
      name: "%5Frank",
      titles: "_rank",
    });
    expect(tasks?.tableSchema.foreignKeys).toEqual([
      {
        columnReference: ["project_id"],
        reference: { resource: "public.projects.csv", columnReference: ["id"] },
      },
    ]);
  });

  it("keeps the header of an empty table and describes the others", async () => {
    const { files, json } = await exported({ format: "csv", metadata: true }, [
      "public.tasks",
      "public.empty",
    ]);

    expect(files.get("public.empty.csv")?.text).toBe("id\r\n");
    // A CSVW table has a row, and the projects are not in this export.
    expect(json("csv-metadata.json")["tables"]).toEqual([
      expect.objectContaining({
        url: "public.tasks.csv",
        tableSchema: expect.not.objectContaining({
          foreignKeys: expect.anything(),
        }),
      }),
    ]);
  });

  it("lists every file in a DCAT catalog", async () => {
    const { files, json } = await exported({
      metadata: {
        title: "Acme export",
        publisher: { name: "Acme", url: "https://acme.example" },
        license: "https://acme.example/terms",
        describe: ({ table, column: name }) =>
          name === undefined && table === "public.tasks"
            ? "What is left to do"
            : undefined,
      },
    });

    const catalog = json("catalog.jsonld");

    expect(files.get("catalog.jsonld")?.contentType).toBe(
      "application/ld+json",
    );
    expect(catalog).toMatchObject({
      "@id": `urn:uuid:${ID}`,
      "@type": "dcat:Catalog",
      "dcterms:title": "Acme export",
      "dcterms:publisher": {
        "@id": "https://acme.example",
        "@type": "foaf:Agent",
        "foaf:name": "Acme",
      },
      "dcat:dataset": [
        {
          "@type": "dcat:Dataset",
          "dcterms:title": "public.projects",
          "dcat:distribution": {
            "@type": "dcat:Distribution",
            "dcat:downloadURL": { "@id": "public.projects.ndjson" },
            "dcterms:format": { "dcterms:title": "application/x-ndjson" },
            "dcterms:conformsTo": { "@id": "public.projects.schema.json" },
            "dcterms:license": { "@id": "https://acme.example/terms" },
            "dcat:byteSize": {
              "@value": String(
                new TextEncoder().encode(
                  files.get("public.projects.ndjson")?.text,
                ).length,
              ),
            },
          },
        },
        {
          "dcterms:title": "public.tasks",
          "dcterms:description": "What is left to do",
        },
      ],
    });
  });

  it("describes a record export by the names its rows have", async () => {
    const csv = await exported({ format: "csv", metadata: true }, ["customer"]);

    expect(csv.json("csv-metadata.json")).toEqual({
      "@context": "http://www.w3.org/ns/csvw",
      tables: [
        {
          url: "customer.csv",
          "dc:title": "customer",
          tableSchema: {
            columns: [
              { name: "name", titles: "name" },
              { name: "note", titles: "note" },
            ],
          },
        },
      ],
    });

    // NDJSON rows hold their names already, so a schema would add nothing.
    const ndjson = await exported({ metadata: true }, ["customer"]);

    expect([...ndjson.files.keys()]).toEqual([
      "customer.ndjson",
      "catalog.jsonld",
    ]);
    expect(JSON.stringify(ndjson.json("catalog.jsonld"))).not.toContain(
      "conformsTo",
    );
  });

  it("gives each Postgres type its JSON Schema and CSVW type", async () => {
    const ndjson = await exported({ metadata: true }, ["public.kinds"]);
    const schema = ndjson.json("public.kinds.schema.json");
    const ajv = new Ajv2020({ strict: false });
    addFormats(ajv);
    const validate = ajv.compile(schema);
    const [row] = ROWS["public.kinds"] ?? [];

    expect([validate(row), validate.errors]).toEqual([true, null]);
    expect(validate({ ...row, whole: "two" })).toBe(false);
    expect(validate({ ...row, active: "yes" })).toBe(false);
    expect(validate({ ...row, scores: ["a"] })).toBe(false);
    expect(schema).not.toHaveProperty("x-primaryKey");
    expect(schema).not.toHaveProperty("x-foreignKeys");

    const csv = await exported({ format: "csv", metadata: true }, [
      "public.kinds",
    ]);

    expect(csv.json("csv-metadata.json")).toMatchObject({
      tables: [
        {
          tableSchema: {
            columns: [
              { name: "small", datatype: "short" },
              { name: "whole", datatype: "int" },
              { name: "ratio", datatype: "double" },
              { name: "active", datatype: "boolean" },
              { name: "starts_at", datatype: "datetime" },
              { name: "opens", datatype: "time" },
              { name: "email" },
              { name: "scores", datatype: "json" },
              { name: "odd" },
            ],
          },
        },
      ],
    });
  });
});

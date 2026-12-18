import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import type { LiveDatabase } from "../../../src/cli/doctor/live.ts";
import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { CliError } from "../../../src/cli/core/errors.ts";
import { RULES } from "../../../src/cli/doctor/rules.ts";
import { primeStatements } from "../../../src/cli/schema-reader/index.ts";
import { supabaseConfigFromText } from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";

const PGDELTA = "[experimental.pgdelta]\nenabled = true\n";

async function run(
  code: string,
  files: Record<string, string>,
  database?: DoctorContext["database"],
  enums?: readonly {
    readonly schema: string;
    readonly name: string;
    readonly enums: readonly string[];
  }[],
) {
  await primeStatements(Object.values(files));

  const rule = RULES.find((candidate) => candidate.code === code)!;

  const context = {
    config: resolveConfig({}, "/project"),
    configToml: supabaseConfigFromText(PGDELTA),
    sqlFiles: Object.entries(files).map(([path, text]) => ({ path, text })),
    ...(database === undefined ? {} : { database }),
    snapshot: { generator: { types: enums ?? [] } },
  };

  // SAFETY: these rules read only `config`, `configToml`, `sqlFiles`, `database` and `snapshot`.
  return rule.check(context as unknown as DoctorContext);
}

const fixture = (name: string): string =>
  readFileSync(new URL(`fixtures/bs735/${name}`, import.meta.url), "utf-8");

/** The not valid constraints the database holds, as BS735 reads them. */
const NOT_VALID = [
  { schema: "billing", table: "invoices", name: "invoices_total_positive" },
  { schema: "billing", table: "invoices", name: "invoices_customer_fk" },
  { schema: "billing", table: "invoices", name: "invoices_id_check" },
  { schema: "billing", table: "invoices", name: "invoices_ghost" },
  { schema: "billing", table: "invoices", name: "invoices_old_check" },
  { schema: "public", table: "lines", name: "lines_amount_check" },
  { schema: "billing", table: "payments", name: "payments_amount_check" },
];

const liveDatabase = (
  rows: readonly unknown[] | Error,
  seen: string[] = [],
): LiveDatabase => ({
  describe: "test",
  session: true,
  // SAFETY: the rule reads the rows it asks for, and these match its columns.
  query: (async (sql: string) => {
    seen.push(sql);

    if (rows instanceof Error) {
      throw rows;
    }

    return rows;
  }) as LiveDatabase["query"],
});

const schema = (name: string) => `supabase/schemas/${name}`;

describe("pg-delta trap rules (BS735 to BS738)", () => {
  it("BS735 flags validate constraint in a schema file, with its line", async () => {
    const found = await run("BS735", {
      [schema("a.sql")]:
        "create table t (id int);\nalter table t validate constraint t_id_check;",
    });

    expect(found).toHaveLength(1);
    expect(found[0]?.location).toEqual({ file: schema("a.sql"), line: 2 });
    expect(found[0]?.message).toContain("pg-toolbelt#726");
  });

  it("BS735 leaves not valid, migrations, _custom files and comments alone", async () => {
    expect(
      await run("BS735", {
        [schema("a.sql")]:
          "-- alter table t validate constraint c;\nalter table t add constraint c check (id > 0) not valid;",
        [schema("_custom/b.sql")]: "alter table t validate constraint c;",
        "supabase/migrations/1_a.sql": "alter table t validate constraint c;",
      }),
    ).toEqual([]);
  });

  it("BS735 flags a declaration without not valid of a constraint the database holds as not valid", async () => {
    const seen: string[] = [];

    const found = await run(
      "BS735",
      { [schema("billing.sql")]: fixture("billing.sql") },
      liveDatabase(NOT_VALID, seen),
    );

    expect(seen).toHaveLength(1);
    expect(seen[0]).toContain("not c.convalidated");
    expect(found.map((finding) => [finding.target, finding.location])).toEqual([
      [
        "billing.invoices:invoices_total_positive",
        { file: schema("billing.sql"), line: 5 },
      ],
      [
        "billing.invoices:invoices_id_check",
        { file: schema("billing.sql"), line: 11 },
      ],
      [
        "public.lines:lines_amount_check",
        { file: schema("billing.sql"), line: 13 },
      ],
    ]);
    expect(found[0]).toMatchObject({
      object: { kind: "table", schema: "billing", name: "invoices" },
    });
    expect(found[0]?.message).toBe(
      'The database holds the constraint invoices_total_positive on billing.invoices as not valid, but supabase/schemas/billing.sql declares it without `not valid`. A declarative sync plans that as a drop and an add, which validates it under an exclusive lock and leaves the table without the constraint in between (supabase/pg-toolbelt#726). Validate it first in a hand-written migration with `alter table "billing"."invoices" validate constraint "invoices_total_positive";`, which keeps writes running, or keep `not valid` in the schema file until then.',
    );
  });

  it("BS735 stays silent on the database case without a database", async () => {
    const files = { [schema("billing.sql")]: fixture("billing.sql") };

    expect(await run("BS735", files)).toEqual([]);
    expect(await run("BS735", files, { skipped: "a file" })).toEqual([]);
    expect(
      await run(
        "BS735",
        files,
        liveDatabase(new CliError("not_found", "No database to connect to.")),
      ),
    ).toEqual([]);
  });

  it("BS735 reports a database it cannot read", async () => {
    const found = await run(
      "BS735",
      { [schema("billing.sql")]: fixture("billing.sql") },
      liveDatabase(new Error("permission denied for pg_constraint")),
    );

    expect(found.map((finding) => finding.message)).toEqual([
      "Could not read the not valid constraints (test): permission denied for pg_constraint",
    ]);
  });

  it("BS735 reads no database when no managed schema file declares a constraint", async () => {
    const seen: string[] = [];

    expect(
      await run(
        "BS735",
        { [schema("a.sql")]: "create table t (id int);" },
        liveDatabase(NOT_VALID, seen),
      ),
    ).toEqual([]);
    expect(seen).toEqual([]);
  });

  it("BS736 flags an enum label rename and passes a label list", async () => {
    const found = await run("BS736", {
      [schema("a.sql")]:
        "alter type public.status rename value 'open' to 'active';",
    });

    expect(found).toHaveLength(1);
    expect(found[0]?.message).toContain("pg-toolbelt#727");

    expect(
      await run("BS736", {
        [schema("a.sql")]:
          "create type public.status as enum ('active', 'closed');\nalter type public.status add value 'paused';",
      }),
    ).toEqual([]);
  });

  it("BS737 flags statistics, attribute options and cluster on", async () => {
    const found = await run("BS737", {
      [schema("a.sql")]: [
        "alter table t alter column tenant set statistics 1000;",
        "alter table t alter column tenant set (n_distinct = -0.1);",
        "alter table t cluster on t_pkey;",
      ].join("\n"),
    });

    expect(found.map((finding) => finding.location?.line)).toEqual([1, 2, 3]);
    expect(found[2]?.message).toContain("pg-toolbelt#656");
  });

  it("BS737 leaves column defaults and not null alone", async () => {
    expect(
      await run("BS737", {
        [schema("a.sql")]: [
          "alter table t alter column tenant set default 1;",
          "alter table t alter column tenant set not null;",
          "alter table t set (autovacuum_vacuum_scale_factor = 0);",
        ].join("\n"),
      }),
    ).toEqual([]);
  });

  it("BS738 flags an owner other than postgres", async () => {
    const found = await run("BS738", {
      [schema("a.sql")]: [
        "alter table public.t owner to app_owner;",
        "create schema reporting authorization reporter;",
      ].join("\n"),
    });

    expect(found).toHaveLength(2);
    expect(found[0]?.message).toContain("app_owner");
    expect(found[1]?.message).toContain("reporter");
  });

  it("BS738 passes objects owned by postgres", async () => {
    expect(
      await run("BS738", {
        [schema("a.sql")]: [
          "alter table public.t owner to postgres;",
          'alter function public.f() owner to "postgres";',
          "create schema reporting authorization postgres;",
        ].join("\n"),
      }),
    ).toEqual([]);
  });

  it("BS741 accepts appended enum labels and skips new types or missing baselines", async () => {
    const types = [
      { schema: "public", name: "meter", enums: ["tokens", "requests"] },
    ];

    expect(
      await run(
        "BS741",
        {
          [schema("types.sql")]: [
            "create type public.meter as enum ('tokens', 'requests', 'voice_seconds');",
            "create type public.brand_new as enum ('a', 'b');",
          ].join("\n"),
        },
        undefined,
        types,
      ),
    ).toEqual([]);

    expect(
      await run("BS741", {
        [schema("types.sql")]:
          "create type public.meter as enum ('requests', 'tokens');",
      }),
    ).toEqual([]);
  });

  it("BS741 distinguishes middle insertions from destructive reorders and removals", async () => {
    const types = [
      { schema: "public", name: "meter", enums: ["tokens", "requests"] },
    ];

    const inserted = await run(
      "BS741",
      {
        [schema("types.sql")]:
          "\ncreate type public.meter as enum ('tokens', 'voice_seconds', 'requests');",
      },
      undefined,
      types,
    );

    expect(inserted).toHaveLength(1);
    expect(inserted[0]?.target).toBe("public.meter");
    expect(inserted[0]?.location).toEqual({
      file: schema("types.sql"),
      line: 2,
    });
    expect(inserted[0]?.message).toContain(
      "inserts enum label 'voice_seconds' before 'requests'",
    );
    expect(inserted[0]?.message).toContain("add value 'voice_seconds' before");

    const reordered = await run(
      "BS741",
      {
        [schema("types.sql")]:
          "create type public.meter as enum ('requests', 'tokens');",
      },
      undefined,
      types,
    );

    expect(reordered).toHaveLength(1);
    expect(reordered[0]?.message).toContain(
      "reorders enum public.meter at 'requests' (expected 'tokens'",
    );
    expect(reordered[0]?.message).toContain("destructive type rebuild");

    const removed = await run(
      "BS741",
      { [schema("types.sql")]: "create type public.meter as enum ('tokens');" },
      undefined,
      types,
    );

    expect(removed).toHaveLength(1);
    expect(removed[0]?.message).toContain("removes enum label 'requests'");
    expect(removed[0]?.message).toContain("destructive type rebuild");
  });
});

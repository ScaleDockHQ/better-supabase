import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { RULES } from "../../../src/cli/doctor/rules.ts";
import { primeStatements } from "../../../src/cli/schema-reader/index.ts";
import { supabaseConfigFromText } from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";

const PGDELTA = "[experimental.pgdelta]\nenabled = true\n";

async function run(code: string, files: Record<string, string>) {
  await primeStatements(Object.values(files));

  const rule = RULES.find((candidate) => candidate.code === code)!;

  const context = {
    config: resolveConfig({}, "/project"),
    configToml: supabaseConfigFromText(PGDELTA),
    sqlFiles: Object.entries(files).map(([path, text]) => ({ path, text })),
  };

  // SAFETY: these rules read only `config`, `configToml` and `sqlFiles`.
  return rule.check(context as unknown as DoctorContext);
}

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
});

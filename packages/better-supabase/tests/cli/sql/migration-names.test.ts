import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";

import {
  hasMigrationSuffix,
  markMigration,
  migrationFile,
  migrationMarker,
  migrationStamp,
  stampAfter,
  withoutMarker,
} from "../../../src/cli/sql/migration-names.ts";

describe("migrationStamp", () => {
  it("is the UTC timestamp the Supabase CLI prefixes migrations with", () => {
    expect(migrationStamp(new Date("2026-03-04T05:06:07.890Z"))).toBe(
      "20260304050607",
    );
  });
});

describe("stampAfter", () => {
  const now = new Date("2026-03-04T05:06:07.000Z");

  it("uses the clock when no migration is newer", () => {
    expect(stampAfter(["20250101000000_init.sql"], now)).toBe("20260304050607");
  });

  it("moves one second past a migration with the same stamp", () => {
    expect(stampAfter(["20260304050607_schema.sql"], now)).toBe(
      "20260304050608",
    );
  });

  it("counts any name that starts with 14 digits", () => {
    expect(stampAfter(["20260304050700-seeds.sql", "notes.md"], now)).toBe(
      "20260304050701",
    );
  });
});

describe("migrationFile", () => {
  const now = new Date("2026-03-04T05:06:07.000Z");
  const suffix = "_better_supabase_block_upgrade.sql";

  it("puts a hash of the statements before .sql and a free stamp first", async () => {
    const first = await migrationFile(
      ["20260304050607_other.sql"],
      now,
      suffix,
      "select 1;",
    );

    expect(first.exists).toBe(false);
    expect(first.name).toMatch(
      /^20260304050608_better_supabase_block_upgrade_[0-9a-f]{8}\.sql$/,
    );
  });

  it("returns the file an earlier run wrote for the same statements", async () => {
    const written = (await migrationFile([], now, suffix, "-- a\nselect  1;"))
      .name;

    expect(
      await migrationFile(
        [written],
        new Date(now.getTime() + 9e6),
        suffix,
        "-- b\nselect 1;",
      ),
    ).toEqual({ name: written, exists: true });
  });

  it("treats statements that differ only in case, quoting and spacing as the same", async () => {
    const written = (
      await migrationFile(
        [],
        now,
        suffix,
        'create table "public"."t" (id int);',
      )
    ).name;

    expect(
      (
        await migrationFile(
          [written],
          now,
          suffix,
          "CREATE TABLE public.t (\n  id INT\n);",
        )
      ).exists,
    ).toBe(true);
  });

  it("recognizes the file a release that hashed the text wrote", async () => {
    const legacy = `20260101000000${suffix.replace(".sql", `_${createHash("sha256").update("select 1;").digest("hex").slice(0, 8)}.sql`)}`;

    expect(
      await migrationFile([legacy], now, suffix, "-- note\nselect  1;"),
    ).toEqual({ name: legacy, exists: true });
    expect(hasMigrationSuffix(legacy, suffix)).toBe(true);
  });

  it("hashes the text itself when it does not parse", async () => {
    const result = await migrationFile([], now, suffix, "selec 1;");

    expect(result.name).toMatch(/_[0-9a-f]{8}\.sql$/);
    expect(result.name).not.toContain("v2-");
  });

  it("recognizes the file a release up to 0.127 wrote", async () => {
    const { name } = await migrationFile([], now, suffix, "select 1;");
    const tagged = name.replace(/_([0-9a-f]{8}\.sql)$/, "_v2-$1");

    expect(tagged).toContain("_v2-");
    expect(await migrationFile([tagged], now, suffix, "select 1;")).toEqual({
      name: tagged,
      exists: true,
    });
  });

  it("writes a new file when the statements change", async () => {
    const written = (await migrationFile([], now, suffix, "select 1;")).name;
    const next = await migrationFile([written], now, suffix, "select 2;");

    expect(next.exists).toBe(false);
    expect(next.name).not.toBe(written);
    expect(next.name.slice(0, 14) > written.slice(0, 14)).toBe(true);
  });
});

describe("hasMigrationSuffix", () => {
  it("matches names with and without the hash", () => {
    const suffix = "_better_supabase_module_data.sql";

    expect(hasMigrationSuffix(`20260304050607${suffix}`, suffix)).toBe(true);
    expect(
      hasMigrationSuffix(
        "20260304050607_better_supabase_module_data_0a1b2c3d.sql",
        suffix,
      ),
    ).toBe(true);
    expect(
      hasMigrationSuffix(
        "20260304050607_better_supabase_module_data_v2-0a1b2c3d.sql",
        suffix,
      ),
    ).toBe(true);
    expect(hasMigrationSuffix("20260304050607_other.sql", suffix)).toBe(false);
  });
});

describe("stampAfter with pg-delta multi-file migrations", () => {
  it("stamps after files that carry the _1 and _2 suffixes", () => {
    expect(
      stampAfter(
        [
          "20260601000010_init_1.sql",
          "20260601000010_init_2.sql",
          "20260601000010_init_10.sql",
        ],
        new Date("2026-06-01T00:00:05Z"),
      ),
    ).toBe("20260601000011");
  });
});

describe("the library's migration marker", () => {
  const body = "-- better-supabase sql: the SQL modules notes.\n\nselect 1;\n";

  it("puts the kind and version first in a library migration", () => {
    const marked = markMigration("_better_supabase_modules.sql", body, "1.2.3");

    expect(marked.split("\n")[0]).toBe("-- @bsb-migration modules 1.2.3");
    expect(migrationMarker(marked)).toEqual({
      kind: "modules",
      version: "1.2.3",
    });
    expect(withoutMarker(marked)).toBe(body);
  });

  it("leaves a project's suffix and an already marked text alone", () => {
    expect(markMigration("_notes.sql", body, "1.2.3")).toBe(body);

    const marked = markMigration("_better_supabase_modules.sql", body, "1.2.3");

    expect(markMigration("_better_supabase_modules.sql", marked, "1.2.4")).toBe(
      marked,
    );
    expect(migrationMarker(body)).toBeUndefined();
  });

  it("keeps the file name a marked migration gets", async () => {
    const plain = await migrationFile(
      [],
      new Date("2026-03-04T05:06:07.000Z"),
      "_better_supabase_modules.sql",
      body,
    );

    const marked = await migrationFile(
      [],
      new Date("2026-03-04T05:06:07.000Z"),
      "_better_supabase_modules.sql",
      markMigration("_better_supabase_modules.sql", body, "1.2.3"),
    );

    expect(marked.name).toBe(plain.name);
  });
});

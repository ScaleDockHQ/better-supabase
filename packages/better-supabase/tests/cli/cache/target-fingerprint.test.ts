import { readdirSync, readFileSync, statSync } from "node:fs";
import { findPackageJSON } from "node:module";
import { dirname, join } from "node:path";
import { describe, expect, it } from "vitest";

import type { PgQueryable } from "../../../src/cli/db.ts";

import {
  fingerprintSql,
  IN_PLACE_COLUMNS,
  PG_DELTA_DATA_RELATIONS,
  SKIPPED_CATALOGS,
  targetFingerprint,
} from "../../../src/cli/cache/target-fingerprint.ts";

const CATALOGS = [
  { name: "pg_class", shared: false },
  { name: "pg_database", shared: true },
  { name: "pg_authid", shared: true },
  { name: "pg_shdepend", shared: true },
  { name: "pg_statistic", shared: false },
];

function fakeClient(
  answers: Record<string, readonly Record<string, unknown>[]>,
  fail?: string,
): { client: PgQueryable; statements: string[] } {
  const statements: string[] = [];

  return {
    statements,
    client: {
      query: <R>(text: string) => {
        statements.push(text);

        if (fail !== undefined && text.includes(fail)) {
          return Promise.reject(new Error("permission denied"));
        }

        const key = Object.keys(answers).find((part) => text.includes(part));

        // SAFETY: the fake answers with the rows each test names.
        const rows = (key === undefined ? [] : answers[key]) as R[];

        return Promise.resolve({ rows });
      },
    },
  };
}

const LISTED = {
  "relkind = 'r'": [
    { name: "pg_class", shared: false },
    { name: "pg_authid", shared: true },
  ],
  "pg_extension e": [{ name: "cron.job" }],
};

describe("fingerprintSql", () => {
  it("digests the row versions of every catalog but the statistics", () => {
    const sql = fingerprintSql(CATALOGS, []);

    expect(sql).toContain("from pg_catalog.pg_class");
    expect(sql).toContain("from pg_catalog.pg_authid");
    expect(sql).toContain("ctid::text || ':' || xmin::text");
    expect(sql).not.toContain("pg_catalog.pg_statistic ");
    expect(SKIPPED_CATALOGS).toEqual([
      "pg_largeobject",
      "pg_statistic",
      "pg_statistic_ext_data",
    ]);
  });

  it("counts only this database's rows of the per-database shared catalogs", () => {
    const sql = fingerprintSql(CATALOGS, []);

    expect(sql).toMatch(
      /from pg_catalog\.pg_database where oid = \(select oid from pg_catalog\.pg_database where datname = current_database\(\)\)/u,
    );
    expect(sql).toMatch(/from pg_catalog\.pg_shdepend where dbid in \(0,/u);
    // Roles are cluster wide, and the shadow load sees every one of them. The
    // stack rewrites the postgres role with the same values while planning, so
    // roles count by content.
    expect(sql).toMatch(
      /string_agg\(t::text, ',' order by t::text\).*from pg_catalog\.pg_authid as t\)/u,
    );
  });

  it("digests the extension tables pg-delta reads, and the cluster", () => {
    const sql = fingerprintSql(CATALOGS, [
      "cron.job",
      '"my partman".part_config',
    ]);

    expect(sql).toContain("from cron.job");
    expect(sql).toContain('from "my partman".part_config');
    expect(sql).toContain("version()");
    expect(sql).toContain("pg_control_system()");
    expect(sql).toContain("pg_available_extension_versions");
    expect(sql).toContain("reset_val");
    expect(sql).toContain("pg_current_snapshot()");
  });
});

describe("targetFingerprint", () => {
  it("reads one snapshot, read only, and hashes the rows", async () => {
    const { client, statements } = fakeClient({
      ...LISTED,
      "union all": [{ part: "pg_class", rows: "10", digest: "a" }],
    });

    const value = await targetFingerprint(client);

    expect(value).toMatch(/^[0-9a-f]{64}$/u);
    expect(statements[0]).toBe(
      "begin isolation level repeatable read read only",
    );
    expect(statements.at(-1)).toBe("commit");
    expect(statements.some((text) => text.includes("from cron.job"))).toBe(
      true,
    );
  });

  it("changes when one digest changes", async () => {
    const before = await targetFingerprint(
      fakeClient({
        ...LISTED,
        "union all": [{ part: "pg_class", rows: "10", digest: "a" }],
      }).client,
    );

    const after = await targetFingerprint(
      fakeClient({
        ...LISTED,
        "union all": [{ part: "pg_class", rows: "10", digest: "b" }],
      }).client,
    );

    expect(after).not.toBe(before);
  });

  it("rolls back and fails when a table cannot be read", async () => {
    const { client, statements } = fakeClient(LISTED, "union all");

    await expect(targetFingerprint(client)).rejects.toThrow(
      "permission denied",
    );
    expect(statements.at(-1)).toBe("rollback");
  });
});

/** Every `.js` file of the installed pg-delta's `dist`. */
function pgDeltaSources(): readonly { file: string; text: string }[] {
  const manifest = findPackageJSON("@supabase/pg-delta", import.meta.url);

  if (manifest === undefined) {
    throw new Error("pg-delta is not installed");
  }

  const walk = (folder: string): string[] =>
    readdirSync(folder).flatMap((name) => {
      const path = join(folder, name);

      if (statSync(path).isDirectory()) {
        return walk(path);
      }

      return path.endsWith(".js") ? [path] : [];
    });

  return walk(join(dirname(manifest), "dist")).map((file) => ({
    file,
    text: readFileSync(file, "utf-8"),
  }));
}

/**
 * Views pg-delta reads whose rows the fingerprint covers: views over the
 * catalogs, and the settings and available extensions it hashes itself.
 * `pg_stat_activity` and `pg_prepared_xacts` are read by `apply` only.
 */
const COVERED_VIEWS = new Set([
  "pg_available_extension_versions",
  "pg_available_extensions",
  "pg_control_system",
  "pg_get_ruledef",
  "pg_partition_tree",
  "pg_prepared_xacts",
  "pg_roles",
  "pg_settings",
  "pg_stat_activity",
  "pg_user_mappings",
]);

// A pg-delta release that reads another relation outside the catalog, or a
// column Postgres updates in place, can plan differently on a database whose
// fingerprint did not move. The version is in the key, so an old entry is never
// read; these tests make the bump review the fingerprint (ADR 1317).
describe("the installed pg-delta reads only what the fingerprint covers", () => {
  const sources = pgDeltaSources();

  it("reads no relation outside pg_catalog but the listed extension tables", () => {
    const qualified =
      /\b(?:from|join)\s+((?:\$\{[^}]+\}|"?[a-z_][a-z0-9_]*"?)\.(?:"?[a-z_][a-z0-9_]*"?))/giu;

    const found = new Set<string>();

    for (const { text } of sources) {
      for (const match of text.matchAll(qualified)) {
        const relation = match[1] ?? "";

        if (!/^(?:pg_catalog|information_schema)\./iu.test(relation)) {
          found.add(relation.replace(/^\$\{[^}]+\}/u, "<schema>"));
        }
      }
    }

    expect([...found].toSorted()).toEqual(
      [
        // Comments and column references, not relations.
        "_realtime.extensions",
        "dd.privileges",
        "ini.grantable",
        "ini.privileges",
        "pg_class.reloptions",
        ...PG_DELTA_DATA_RELATIONS,
      ].toSorted(),
    );
  });

  it("reads only catalog tables and the covered views", () => {
    const names = /\b(?:from|join)\s+(?:pg_catalog\.)?(pg_[a-z_]+)\b/giu;
    const found = new Set<string>();

    for (const { text } of sources) {
      for (const match of text.matchAll(names)) {
        found.add((match[1] ?? "").toLowerCase());
      }
    }

    // Catalog tables are all digested; the rest has to be a covered view.
    const views = [...found].filter(
      (name) => !CATALOG_TABLES.has(name) && !COVERED_VIEWS.has(name),
    );

    expect(views).toEqual([]);
  });

  it("reads no column Postgres updates in place", () => {
    const hits = sources.flatMap(({ file, text }) =>
      IN_PLACE_COLUMNS.filter((column) =>
        new RegExp(String.raw`\b${column}\b`, "u").test(text),
      ).map((column) => `${column} in ${file}`),
    );

    expect(hits).toEqual([]);
  });
});

/** The heap tables of `pg_catalog` on Postgres 17 that pg-delta names. */
const CATALOG_TABLES = new Set([
  "pg_aggregate",
  "pg_am",
  "pg_attrdef",
  "pg_attribute",
  "pg_auth_members",
  "pg_cast",
  "pg_class",
  "pg_collation",
  "pg_constraint",
  "pg_database",
  "pg_db_role_setting",
  "pg_default_acl",
  "pg_depend",
  "pg_enum",
  "pg_event_trigger",
  "pg_extension",
  "pg_foreign_data_wrapper",
  "pg_foreign_server",
  "pg_foreign_table",
  "pg_index",
  "pg_inherits",
  "pg_init_privs",
  "pg_language",
  "pg_namespace",
  "pg_opclass",
  "pg_operator",
  "pg_parameter_acl",
  "pg_partitioned_table",
  "pg_policy",
  "pg_proc",
  "pg_publication",
  "pg_publication_namespace",
  "pg_publication_rel",
  "pg_range",
  "pg_rewrite",
  "pg_seclabel",
  "pg_sequence",
  "pg_shseclabel",
  "pg_subscription",
  "pg_trigger",
  "pg_type",
  "pg_user_mapping",
]);

import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { BlockSqlFile } from "../../src/sql/module-types.ts";

import { renderBlocks } from "../../src/sql/render.ts";
import { blockSet, renderSet } from "../fixtures/block-configs.ts";
import { ownTablesOf } from "../fixtures/own-tables.ts";
import { assertProperty } from "../fixtures/property.ts";
import { sqlInvariantViolations } from "../fixtures/sql-invariants.ts";

/** The schema and data files in the order a migration applies them. */
const applied = (files: readonly BlockSqlFile[]): string =>
  files
    .filter((file) => file.kind !== "test")
    .map((file) => file.contents)
    .join("\n");

async function violations(
  names: readonly string[],
  modules: AnyBlocksConfig,
  overApp = false,
): Promise<readonly string[]> {
  const files = renderBlocks(names, {
    modules,
    ...(overApp ? { ownTables: ownTablesOf(modules, names) } : {}),
  });

  return sqlInvariantViolations(applied(files));
}

// A block set renders in about 0.2 s, and three times that with coverage, so
// these runs stay few; the shrunk counterexamples below pin what they found.
describe("renderBlocks properties", { timeout: 60_000 }, () => {
  it("keeps every table locked and indexed and every definer pinned, for any options", async () => {
    await assertProperty(
      fc.property(blockSet, async (set) => {
        const files = renderSet(set);
        fc.pre(files !== undefined);

        expect(await sqlInvariantViolations(applied(files))).toEqual([]);
      }),
      { numRuns: 20 },
    );
  });

  it("renders the same files for the same options, in any module order", async () => {
    await assertProperty(
      fc.property(blockSet, (set) => {
        const files = renderSet(set);
        fc.pre(files !== undefined);

        expect(renderSet(structuredClone(set), set.names.toReversed())).toEqual(
          files,
        );
      }),
      { numRuns: 10 },
    );
  });
});

describe("renderBlocks counterexamples", () => {
  // Each case is a shrunk counterexample of the property above.

  it("creates a moved block's schema before its tables", async () => {
    for (const block of [
      "audit",
      "impersonation",
      "partners",
      "record-shares",
    ]) {
      expect(
        await violations([block], { [block]: { schema: "app_private" } }),
      ).toEqual([]);
    }
  });

  it("enables row level security on the partners and projects tables", async () => {
    expect(await violations(["partners"], {})).toEqual([]);
    expect(await violations(["projects"], {})).toEqual([]);
  });

  it("enables row level security on the asset custody and holds tables", async () => {
    expect(
      await violations(["assets"], {
        assets: { options: { custody: true, holds: true } },
      }),
    ).toEqual([]);
  });

  it("grants a read only where a policy or the tenant scope bounds it", async () => {
    expect(await violations(["share-links"], {})).toEqual([]);
    expect(await violations(["reminders"], {})).toEqual([]);
    expect(await violations(["tags"], { tags: { scope: "none" } })).toEqual([]);
  });

  it("indexes the key and foreign key columns it adds to the app's tables", async () => {
    expect(
      await violations(
        ["time-rules"],
        { "time-rules": { schema: "app_private" } },
        true,
      ),
    ).toEqual([]);
    expect(
      await violations(
        ["inbox", "messaging"],
        { inbox: { schema: "app_private" } },
        true,
      ),
    ).toEqual([]);
  });

  it("refuses an empty role or priority list instead of writing broken SQL", () => {
    expect(() =>
      renderBlocks(["audit"], {
        modules: { audit: { options: { eventRoles: [] } } },
      }),
    ).toThrow("blocks.audit.options.eventRoles must name at least one role");
    expect(() =>
      renderBlocks(["notifications"], {
        modules: { notifications: { options: { priorities: [] } } },
      }),
    ).toThrow(
      "blocks.notifications.options.priorities must name at least one priority",
    );
  });
});

describe("sqlInvariantViolations", () => {
  it("names each broken invariant", async () => {
    const sql = `
create schema if not exists s;
create table s.t (id uuid primary key, o uuid references s.o (id));
create table s.u (id uuid primary key);
alter table s.u enable row level security;
revoke all on s.u from public, anon, authenticated;
grant select, truncate on s.u to authenticated;
create policy p on s.u as restrictive for insert to authenticated with check (true);
create table x.v (id uuid);
create function s.f() returns int language sql security definer as $$ select 1 $$;
`;

    expect(await sqlInvariantViolations(sql)).toEqual([
      "s.t: no row level security",
      "s.t: no revoke from anon",
      "s.t: no revoke from authenticated",
      "x.v: no row level security",
      "x.v: no revoke from anon",
      "x.v: no revoke from authenticated",
      "s.u: grants select to authenticated without a policy",
      "s.u: grants truncate to authenticated, which no policy covers",
      "x.v: created before its schema",
      "s.f: security definer without search_path",
      "s.t (o): foreign key without a leading index",
    ]);
  });

  it("accepts a table its schema's default privileges close", async () => {
    const sql = `
create schema if not exists s;
alter default privileges for role postgres in schema s revoke all on tables from public, anon, authenticated;
create table s.t (id uuid primary key, o uuid references s.o (id));
create index t_o_idx on s.t (o, id);
alter table s.t enable row level security;
grant select on s.t to authenticated;
create policy p on s.t for select to authenticated using (true);
create function s.f() returns int language sql security definer set search_path = '' as $$ select 1 $$;
`;

    expect(await sqlInvariantViolations(sql)).toEqual([]);
  });
});

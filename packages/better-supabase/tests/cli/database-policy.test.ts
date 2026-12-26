import { describe, expect, it } from "vitest";

import type { DatabasePolicy } from "../../src/cli/database-policy.ts";

import {
  UNRECORDED_POLICY,
  holdToPolicy,
  levelAllows,
  getDatabasePolicy,
  getPolicyOf,
  refuseForbidden,
  requireStrategy,
  strictestPolicy,
} from "../../src/cli/database-policy.ts";
import { fakeConnect } from "./fixtures/fake-connect.ts";
import { withPolicy } from "./fixtures/fake-policy.ts";

const none = { query: () => Promise.reject(new Error("unexpected query")) };

const recorded = (policy: Partial<DatabasePolicy> = {}): DatabasePolicy => ({
  ...UNRECORDED_POLICY,
  recorded: true,
  ...policy,
});

const EFFECTS = {
  source: "a.sql",
  schema: [],
  dataLoss: [],
  accessWidening: [],
  opaque: [],
  policy: [],
};

describe("getDatabasePolicy", () => {
  it("reads a database without the table, or with an empty one, as unrecorded", async () => {
    expect(await getDatabasePolicy(withPolicy(none))).toEqual(
      UNRECORDED_POLICY,
    );
    expect(await getDatabasePolicy(withPolicy(none, { row: null }))).toEqual(
      UNRECORDED_POLICY,
    );
  });

  it("reads the recorded row", async () => {
    const policy = await getDatabasePolicy(
      withPolicy(none, {
        row: { change: ["migrate"], data_loss: "forbidden" },
      }),
    );

    expect(policy).toEqual({
      recorded: true,
      change: ["migrate"],
      dataLoss: "forbidden",
      accessWidening: "consent",
      updatedAt: "2026-10-21 08:00:00+00",
      updatedBy: "postgres",
    });
  });

  it.each([
    ["row level security hides the row", { row: null, hidden: true }],
    ["the strategy is unknown", { row: { change: ["push"] } }],
    ["no strategy is left", { row: { change: [] } }],
    ["the strategies are not a list", { row: { change: "migrate" } }],
    ["the data loss level is unknown", { row: { data_loss: "maybe" } }],
    ["the access level is unknown", { row: { access_widening: null } }],
  ])("fails closed when %s", async (_, policy) => {
    await expect(
      getDatabasePolicy(withPolicy(none, policy)),
    ).rejects.toMatchObject({ code: "policy_unreadable" });
  });

  it("fails closed when a query is refused", async () => {
    await expect(getDatabasePolicy(none)).rejects.toMatchObject({
      code: "policy_unreadable",
      message: expect.stringContaining("unexpected query"),
    });
  });
});

describe("getPolicyOf", () => {
  it("opens the database, reads and closes", async () => {
    const open = fakeConnect(withPolicy(none, { row: {} }));

    expect(await getPolicyOf("postgresql://h/db", open.connect)).toMatchObject({
      recorded: true,
    });
    expect(open.closed()).toBe(1);
  });

  it("fails closed when the database can't be reached", async () => {
    await expect(
      getPolicyOf("postgresql://h/db", () =>
        Promise.reject(new Error("ECONNREFUSED")),
      ),
    ).rejects.toMatchObject({
      code: "policy_unreadable",
      message: expect.stringContaining("ECONNREFUSED"),
    });
  });
});

describe("strictestPolicy", () => {
  it("keeps the shared strategies and the stricter levels", () => {
    expect(
      strictestPolicy(
        recorded({ change: ["migrate"], dataLoss: "permitted" }),
        recorded({ dataLoss: "consent", accessWidening: "forbidden" }),
      ),
    ).toEqual({
      recorded: true,
      change: ["migrate"],
      dataLoss: "consent",
      accessWidening: "forbidden",
    });
  });
});

describe("levelAllows", () => {
  it("lets consent pass only with a flag, and forbidden never", () => {
    expect(levelAllows("permitted", false)).toBe(true);
    expect(levelAllows("consent", false)).toBe(false);
    expect(levelAllows("consent", true)).toBe(true);
    expect(levelAllows("forbidden", true)).toBe(false);
  });
});

describe("refusals", () => {
  it("names every refused operation and the ways out in one error", () => {
    let error: unknown;

    try {
      refuseForbidden(
        recorded({ dataLoss: "forbidden", accessWidening: "forbidden" }),
        "db diff",
        { dataLoss: ["drop table t"], accessWidening: ["anon gets SELECT"] },
      );
    } catch (error_) {
      error = error_;
    }

    expect(error).toMatchObject({
      code: "policy_forbids",
      exitCode: 1,
      problem: { issues: ["drop table t", "anon gets SELECT"] },
    });
    expect(String(error)).toMatchInlineSnapshot(`
      "CliError: db diff was refused: the database policy forbids data loss and access widening, and no flag overrides it.
        [data loss] drop table t
        [access widening] anon gets SELECT
      Ways out:
        - record a rename with \`-- bsb: rename old -> new\` in a migration when the data only moves
        - leave the operation out, for example keep the old column and stop using it
        - leave the operation out, or write it so that nobody gains access
        - keep the policies and grants of a new table in the change that creates it
        - ask a person to change the policy with better-supabase db policy set --data-loss consent --access-widening consent"
    `);
  });

  it("lets operations through that are not forbidden", () => {
    expect(() => {
      refuseForbidden(recorded({ dataLoss: "forbidden" }), "db diff", {
        dataLoss: [],
        accessWidening: ["anon gets SELECT"],
      });
    }).not.toThrow();
  });

  it("says how to change the database when the strategy is left out", () => {
    const direct = recorded({ change: ["reconcile"] });

    expect(() => {
      requireStrategy(direct, "reconcile", "db reset");
    }).not.toThrow();
    expect(() => {
      requireStrategy(direct, "migrate", "db diff");
    }).toThrow(/allows only reconcile[\s\S]*--change migrate,reconcile/u);
    expect(() => {
      requireStrategy(recorded({ change: [] }), "migrate", "db diff");
    }).toThrow("no strategy both databases share");
  });
});

describe("holdToPolicy", () => {
  it("leaves a database without a recorded policy alone", () => {
    expect(
      holdToPolicy(UNRECORDED_POLICY, "db query", [
        { ...EFFECTS, dataLoss: ["drop table t"], policy: ["x"] },
      ]),
    ).toEqual([]);
  });

  it("never lets SQL change the policy itself", () => {
    expect(() =>
      holdToPolicy(
        recorded({ dataLoss: "permitted", accessWidening: "permitted" }),
        "db query",
        [{ ...EFFECTS, policy: ["update better_supabase.database_policies"] }],
      ),
    ).toThrow("db policy set");
  });

  it("refuses code it can't read only while something is forbidden", () => {
    const effects = [{ ...EFFECTS, opaque: ["do $$ begin end $$"] }];

    expect(holdToPolicy(recorded(), "db query", effects)).toEqual([]);
    expect(() =>
      holdToPolicy(
        recorded({ accessWidening: "forbidden" }),
        "db query",
        effects,
      ),
    ).toThrow("runs code that can't be checked");
    expect(() =>
      holdToPolicy(recorded({ change: ["migrate"] }), "db query", effects),
    ).toThrow("reconcile");
  });

  it("returns what needs consent and skips what is permitted", () => {
    expect(
      holdToPolicy(recorded({ accessWidening: "permitted" }), "db query", [
        {
          ...EFFECTS,
          dataLoss: ["drop table t"],
          accessWidening: ["drop policy p on t"],
        },
      ]),
    ).toEqual(["db query causes data loss (a.sql: drop table t)"]);
  });
});

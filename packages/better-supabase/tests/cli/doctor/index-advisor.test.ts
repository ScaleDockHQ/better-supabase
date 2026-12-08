import { describe, expect, it } from "vitest";

import type { LiveDatabase } from "../../../src/cli/doctor/live.ts";
import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { LIVE_CODES } from "../../../src/cli/doctor/live-source.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const snapshot = await parseSnapshot(fixture);

const context = (
  database: LiveDatabase | undefined,
  stats = true,
): DoctorContext => ({
  config: resolveConfig({}, "/project"),
  snapshot,
  configToml: undefined,
  envFiles: [],
  gitignore: "",
  sources: [],
  sqlFiles: [],
  ...(stats ? { stats } : {}),
  ...(database === undefined ? {} : { database }),
});

const EXTENSIONS = [
  { extname: "index_advisor", schema: "extensions" },
  { extname: "hypopg", schema: "extensions" },
];

const STATEMENT = {
  queryid: "42",
  query: "select * from public.notes where owner_id = $1",
};

function database(
  answer: (sql: string) => readonly object[] | Error | undefined,
  options: { readonly session?: boolean } = {},
): LiveDatabase & { readonly sent: string[] } {
  const sent: string[] = [];

  return {
    describe: "test database",
    session: options.session ?? true,
    sent,
    // SAFETY: each answer holds the columns the query selects.
    query: ((sql: string) => {
      sent.push(sql);
      const rows = answer(sql) ?? [];

      return rows instanceof Error
        ? Promise.reject(rows)
        : Promise.resolve(rows);
    }) as LiveDatabase["query"],
  };
}

const answers =
  (advice: object | Error, extensions: readonly object[] = EXTENSIONS) =>
  (sql: string): readonly object[] | Error | undefined => {
    if (sql.includes("from pg_extension e") && sql.includes("index_advisor")) {
      return extensions;
    }

    if (sql.includes("e.extname = 'pg_stat_statements'")) {
      return [{ schema: "extensions" }];
    }

    if (sql.includes("pg_stat_statements s")) {
      return [STATEMENT];
    }

    if (sql.includes(".index_advisor(")) {
      return advice instanceof Error ? advice : [advice];
    }

    return undefined;
  };

const ADVICE = {
  total_cost_before: "1520.5",
  total_cost_after: 8.3,
  index_statements: ["CREATE INDEX ON public.notes USING btree (owner_id)"],
  errors: [],
};

const run = (ctx: DoctorContext) =>
  runRules(
    ctx,
    RULES.filter((rule) => rule.code === "BS248"),
  );

describe("BS248", () => {
  it("is a live check", () => {
    expect(LIVE_CODES.has("BS248")).toBe(true);
  });

  it("runs only with --stats and a direct connection", async () => {
    const db = database(answers(ADVICE));

    expect(await run(context(db, false))).toEqual([]);
    expect(await run(context(undefined))).toEqual([]);
    expect(
      await run(context(database(answers(ADVICE), { session: false }))),
    ).toEqual([]);
    expect(db.sent).toEqual([]);
  });

  it("stays silent when index_advisor, hypopg or the statistics are missing", async () => {
    expect(
      await run(context(database(answers(ADVICE, [EXTENSIONS[0]!])))),
    ).toEqual([]);

    const noStats = database((sql) =>
      sql.includes("pg_stat_statements'") ? [] : answers(ADVICE)(sql),
    );

    expect(await run(context(noStats))).toEqual([]);
    expect(noStats.sent.some((sql) => sql.includes("index_advisor("))).toBe(
      false,
    );
  });

  it("stays silent when the catalog or the statistics cannot be read", async () => {
    const failing = (match: string) =>
      database((sql) =>
        sql.includes(match) ? new Error("down") : answers(ADVICE)(sql),
      );

    expect(await run(context(failing("from pg_extension e")))).toEqual([]);
    expect(await run(context(failing("pg_stat_statements s")))).toEqual([]);

    const noRow = database((sql) =>
      sql.includes(".index_advisor(") ? [] : answers(ADVICE)(sql),
    );

    expect(await run(context(noRow))).toEqual([]);
  });

  it("asks as authenticated with real OIDs, rolled back, and names the index", async () => {
    const db = database(answers(ADVICE));
    const findings = await run(context(db));

    expect(findings).toEqual([
      expect.objectContaining({
        code: "BS248",
        target: "pg_stat_statements:42",
        message: expect.stringContaining(
          "from 1521 to 8 with CREATE INDEX ON public.notes USING btree (owner_id) (planned as authenticated)",
        ),
      }),
    ]);

    const advised = db.sent.findIndex((sql) => sql.includes("index_advisor("));

    expect(db.sent.slice(advised - 5, advised + 2)).toEqual([
      "begin",
      "set local statement_timeout = '30s'",
      "set local hypopg.use_real_oids = on",
      `select set_config('request.jwt.claims', '{"role":"authenticated"}', true)`,
      "set local role authenticated",
      `select total_cost_before, total_cost_after, index_statements, errors from "extensions".index_advisor('select * from public.notes where owner_id = $1')`,
      "rollback",
    ]);
  });

  it("plans as the connecting role when authenticated cannot use every schema", async () => {
    let calls = 0;

    const db = database((sql) => {
      if (sql.includes(".index_advisor(")) {
        calls += 1;

        return [
          calls === 1
            ? {
                ...ADVICE,
                index_statements: [],
                errors: ["permission denied for schema _realtime"],
              }
            : ADVICE,
        ];
      }

      return answers(ADVICE)(sql);
    });

    const findings = await run(context(db));

    expect(findings).toEqual([
      expect.objectContaining({
        message: expect.stringContaining(
          "planned as the connecting role, without RLS",
        ),
      }),
    ]);

    const second = db.sent.lastIndexOf("begin");

    expect(db.sent.slice(second, second + 3)).toEqual([
      "begin",
      "set local statement_timeout = '30s'",
      "set local hypopg.use_real_oids = on",
    ]);
    expect(db.sent.slice(second)).not.toContain("set local role authenticated");
  });

  it("reads text[] as text and skips advice with errors or no gain", async () => {
    const asText = await run(
      context(
        database(
          answers({
            ...ADVICE,
            index_statements:
              '{"CREATE INDEX ON public.notes USING btree (owner_id)"}',
            errors: "{}",
          }),
        ),
      ),
    );

    expect(asText).toHaveLength(1);

    for (const advice of [
      { ...ADVICE, errors: ["could not plan"] },
      { ...ADVICE, total_cost_after: 1520.5 },
      { ...ADVICE, index_statements: [] },
      { ...ADVICE, index_statements: null, errors: null },
    ]) {
      expect(await run(context(database(answers(advice))))).toEqual([]);
    }
  });

  it("reports a failing call once, as info", async () => {
    const findings = await run(
      context(database(answers(new Error("permission denied for function")))),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "info",
        message: expect.stringContaining("Could not run index_advisor"),
      }),
    ]);
  });
});

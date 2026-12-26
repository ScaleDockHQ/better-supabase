import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { PgQueryable } from "../../src/cli/db.ts";
import type { PgDelta } from "../../src/cli/in-stack-diff.ts";
import type {
  PlanDeltaLike,
  PlanIdLike,
} from "../../src/create/access-widening.ts";

import { createPlanStore } from "../../src/cli/cache/plan-store.ts";
import { UNRECORDED_POLICY } from "../../src/cli/database-policy.ts";
import {
  CloneRefusedError,
  cloneStackDatabase,
  extractDiffWarnings,
  findSchemaDml,
  inStackDiff,
  isShadowFailure,
  MIGRATION_HEADER,
  getPgDelta,
  openPgPool,
  migrationFiles,
  migrationVersion,
  pendingMigrations,
  validateRunnerSegments,
} from "../../src/cli/in-stack-diff.ts";
import { fakeConnect } from "./fixtures/fake-connect.ts";
import { withPolicy } from "./fixtures/fake-policy.ts";

const STACK_URL = "postgresql://postgres:postgres@127.0.0.1:54322/postgres";

/** What the co-located shadow invents on a clean Supabase stack. */
const PLATFORM_ACTIONS = [
  {
    sql: 'ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "anon";',
    verb: "alter",
    change: { kind: "attribute", name: "acl" },
    dataLoss: "none",
    subject: {
      kind: "defaultPrivilege",
      role: "postgres",
      schema: "public",
      objtype: "r",
      grantee: "anon",
    },
  },
  {
    sql: 'REVOKE ALL ON TABLE "public"."todos" FROM "anon";',
    verb: "drop",
    dataLoss: "none",
    subject: {
      kind: "acl",
      grantee: "anon",
      target: { kind: "table", schema: "public", name: "todos" },
    },
  },
  {
    sql: 'REVOKE ALL ON SCHEMA "public" FROM "anon";',
    verb: "drop",
    dataLoss: "none",
    subject: {
      kind: "acl",
      grantee: "anon",
      target: { kind: "schema", name: "public" },
    },
  },
  {
    sql: 'DROP EXTENSION "uuid-ossp";',
    verb: "drop",
    dataLoss: "none",
    subject: { kind: "extension", name: "uuid-ossp" },
  },
];

describe("in-stack diff helpers", () => {
  it("recognises a shadow database that could not start", () => {
    expect(
      isShadowFailure(
        "FATAL: could not create shared memory segment: No space left on device",
      ),
    ).toBe(true);
    expect(isShadowFailure("ERROR: syntax error at or near")).toBe(false);
  });

  it("lists the migrations the stack has not applied", () => {
    expect(
      pendingMigrations(
        [
          "supabase/migrations/20260101000000_a.sql",
          "supabase/migrations/20260102000000_b.sql",
          "supabase/migrations/notes.sql",
        ],
        new Set(["20260101000000"]),
      ),
    ).toEqual(["supabase/migrations/20260102000000_b.sql"]);
  });

  it("loads pg-delta and opens a pool without connecting", async () => {
    const delta = await getPgDelta();
    const pool = await openPgPool(STACK_URL);

    expect(typeof delta.planSchemaFiles).toBe("function");
    // The --prove clone ends idle sessions; an unheard pool error exits.
    expect(pool.listenerCount("error")).toBe(1);

    await pool.end();
  });

  it("says to reinstall better-supabase when pg-delta does not load", async () => {
    await expect(
      getPgDelta(() => Promise.reject(new Error("Cannot find package"))),
    ).rejects.toMatchObject({ code: "dependency_missing" });
  });

  it("formats the migration version in UTC", () => {
    expect(migrationVersion(new Date("2026-10-21T08:09:10Z"))).toBe(
      "20261021080910",
    );
  });
});

interface FakeCandidate {
  readonly kind: string;
  readonly from: { kind: string; schema: string; name: string };
  readonly to: { kind: string; schema: string; name: string };
  readonly status: "unambiguous" | "ambiguous" | "nearMiss";
  readonly reason?: string;
}

const table = (name: string): FakeCandidate["from"] => ({
  kind: "table",
  schema: "public",
  name,
});

describe("inStackDiff", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-in-stack-"));
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/a.sql"), "create table a ();");
    await writeFile(
      join(root, "supabase/migrations/20260101000000_init.sql"),
      "",
    );
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  function harness(
    options: {
      applied?: string[];
      candidates?: FakeCandidate[];
      destructive?: boolean;
      /** Adds the statements a co-located shadow invents on a Supabase stack. */
      platform?: boolean;
      /** Rejects the plan the way pg-delta's shadow load does. */
      loadFails?: boolean;
      provisionFails?: boolean;
      loadDiagnostics?: {
        code: string;
        severity: "error" | "warning";
        message: string;
        context?: Record<string, unknown>;
      }[];
      /** What pg-delta's unmodeled identity probe finds on the target. */
      identities?: Record<string, string[]>;
      verdict?: Record<string, unknown>;
      /** What the stack records about how it may change; nothing by default. */
      policy?: Parameters<typeof withPolicy>[1];
      /** The plan's structured changes, for the access gate. */
      deltas?: readonly PlanDeltaLike[];
    } = {},
  ): {
    events: string[];
    accepted: unknown[][];
    profiles: string[];
    base: Parameters<typeof inStackDiff>[0];
  } {
    const events: string[] = [];
    const accepted: unknown[][] = [];
    const profiles: string[] = [];

    const client = withPolicy(
      {
        query: <R>(text: string) => {
          events.push(text.startsWith("select version") ? "applied" : text);

          // SAFETY: inStackDiff selects the version column only.
          const rows = (options.applied ?? ["20260101000000"]).map(
            (version) => ({ version }),
          ) as R[];

          return Promise.resolve({ rows });
        },
      },
      options.policy,
    );

    const pool = (name: string, url: string) => ({
      name,
      url,
      end: () => {
        events.push(`end ${name}`);

        return Promise.resolve();
      },
      query: () => Promise.resolve({ rows: [{ major: 17 }] }),
    });

    const delta = {
      supabaseProfile: { id: "supabase", policy: { id: "supabase" } },
      flattenPolicy: () => ({
        assumedDefaultGrants: [
          {
            creatingRole: "postgres",
            schema: "public",
            objtype: "r",
            grantee: "anon",
          },
          {
            creatingRole: "postgres",
            schema: null,
            objtype: "r",
            grantee: "anon",
          },
        ],
      }),
      isBlockingDiagnostic: (
        item: { code: string; severity: string },
        flags: { strictCoverage?: boolean },
      ) =>
        item.severity === "error" ||
        (flags.strictCoverage === true && item.code === "unmodeled_kind"),
      provePlan: () => {
        events.push("prove");

        return Promise.resolve({
          ok: true,
          driftDeltas: [],
          dataViolations: [],
          rewriteViolations: [],
          ...options.verdict,
        });
      },
      encodeId: (id: { schema: string; name: string }) =>
        `table:${id.schema}.${id.name}`,
      probeUnmodeledIdentitiesPinned: () => {
        events.push("probe unmodeled");

        return Promise.resolve(
          new Map(Object.entries(options.identities ?? {})),
        );
      },
      serializePlan: (plan: unknown) => JSON.stringify(plan),
      parsePlan: (text: string): unknown => JSON.parse(text),
      provisionCoLocatedShadow: (url: string) => {
        events.push(`shadow ${url}`);

        return options.provisionFails === true
          ? Promise.reject(new Error("permission denied to create database"))
          : Promise.resolve({
              url: "postgresql://shadow",
              name: "shadow",
              cleanup: () => {
                events.push("cleanup");

                return Promise.resolve();
              },
            });
      },
      planSchemaFiles: (
        target: { name?: string; url?: string },
        _shadow: unknown,
        files: { name: string }[],
        planOptions: {
          acceptRenames?: unknown[];
          renames: string;
          profile: { id: string };
        },
      ) => {
        events.push(`plan ${files.map((file) => file.name).join(",")}`);
        accepted.push(planOptions.acceptRenames ?? []);
        profiles.push(planOptions.profile.id);

        if (options.loadFails === true) {
          const error = Object.assign(
            new Error(
              "shadow load stuck after 5 round(s): 1 file(s) cannot apply",
            ),
            {
              name: "ShadowLoadError",
              details: [
                {
                  message:
                    "function extensions.uuid_generate_v4() does not exist",
                },
                { code: "no_message" },
              ],
            },
          );

          return Promise.reject(error);
        }

        const isReplayTarget =
          typeof target.url === "string"
            ? target.url !== STACK_URL && !target.url.includes("drift")
            : events.includes("prove");

        return Promise.resolve({
          plan: {
            renameCandidates: options.candidates ?? [],
            deltas: options.deltas ?? [],
            actions: isReplayTarget
              ? []
              : [
                  {
                    sql: "create table a ()",
                    verb: "create",
                    dataLoss: "none",
                    subject: { kind: "table", schema: "app", name: "a" },
                  },
                  {
                    sql: "drop table b;",
                    verb: "drop",
                    dataLoss:
                      options.destructive === true ? "destructive" : "none",
                    subject: { kind: "table", schema: "app", name: "b" },
                  },
                  ...(options.platform === true ? PLATFORM_ACTIONS : []),
                ],
          },
          loadDiagnostics: options.loadDiagnostics ?? [],
          targetDiagnostics: [],
          driftDiagnostics: [],
          skipped: [],
          profile: { proveOptions: {} },
          extract: () => Promise.resolve({ factBase: {} }),
        });
      },
      renderPlanFiles: (
        plan: { actions: readonly { sql: string }[] },
        _opts: { allowDrops: boolean },
      ) => {
        if (plan.actions.length === 0) {
          return { changes: false, files: [] };
        }

        const body = plan.actions
          .map((action) => {
            const sql = action.sql.trim();

            return sql.endsWith(";") ? sql : `${sql};`;
          })
          .join("\n\n");

        return {
          changes: true,
          files: [
            {
              suffix: null,
              contents: `${body}\n`,
              transactional: true,
              actionCount: plan.actions.length,
            },
          ],
        };
      },
    };

    return {
      events,
      accepted,
      profiles,
      base: {
        url: STACK_URL,
        root,
        env: {},
        files: ["supabase/schemas/a.sql"],
        schemasDir: "supabase/schemas",
        migrations: ["supabase/migrations/20260101000000_init.sql"],
        open: fakeConnect(client).connect,
        // SAFETY: the fake provides the parts of pg-delta that inStackDiff calls.
        loadDelta: () => Promise.resolve(delta as unknown as PgDelta),
        // SAFETY: the fake pool only needs end().
        openPool: (url) =>
          Promise.resolve(
            pool(url.includes("shadow") ? "shadow" : "target", url) as never,
          ),
      },
    };
  }

  it("plans the files in a shadow and joins the actions into SQL", async () => {
    const { base, events } = harness();
    const result = await inStackDiff(base);

    expect(result.sql).toBe("create table a ();\n\ndrop table b;");
    expect(result.gate.blocked).toBe(false);
    expect(events).toContain(`shadow ${STACK_URL}`);
    expect(events).toContain("plan supabase/schemas/a.sql");
    expect(events.at(-1)).toBe("cleanup");
    expect(events).toContain("end shadow");
    expect(events).toContain("end target");
  });

  it("reports _custom/ files that no migration delivers", async () => {
    const custom = join(root, "supabase/schemas/_custom");

    await mkdir(custom, { recursive: true });
    await writeFile(join(custom, "bare.sql"), "create cast (a as b);");
    await writeFile(join(custom, "none.sql"), "-- pgdelta-migration: none\n");
    await writeFile(
      join(custom, "gone.sql"),
      "-- pgdelta-migration: ../../migrations/9_gone.sql\n",
    );
    await writeFile(
      join(custom, "ok.sql"),
      "-- pgdelta-migration: ../../migrations/20260101000000_init.sql\n",
    );

    const listed: string[] = [];

    const result = await inStackDiff({
      ...harness().base,
      loadFrontends: () =>
        Promise.resolve({
          listCustomFiles: (base: string) => {
            listed.push(base);

            return [
              {
                path: "_custom/bare.sql",
                sql: "",
                migrations: [],
                hasNone: false,
                delivered: false,
              },
              {
                path: "_custom/gone.sql",
                sql: "",
                migrations: ["../../migrations/9_gone.sql"],
                hasNone: false,
                delivered: true,
              },
              {
                path: "_custom/none.sql",
                sql: "",
                migrations: [],
                hasNone: true,
                delivered: true,
              },
              {
                path: "_custom/ok.sql",
                sql: "",
                migrations: ["../../migrations/20260101000000_init.sql"],
                hasNone: false,
                delivered: true,
              },
            ];
          },
        }),
    });

    expect(listed).toEqual([join(root, "supabase/schemas")]);
    expect(result.custom).toEqual([
      { path: "_custom/bare.sql", status: "undelivered" },
      {
        path: "_custom/gone.sql",
        status: "dangling",
        migration: "../../migrations/9_gone.sql",
      },
    ]);
  });

  it("does not load the frontends without a _custom/ folder", async () => {
    const result = await inStackDiff({
      ...harness().base,
      loadFrontends: () => Promise.reject(new Error("must not load")),
    });

    expect(result.custom).toEqual([]);
  });

  const unmodeled = {
    code: "unmodeled_kind",
    severity: "warning" as const,
    message: "a user object of a kind pg-delta does not model",
  };

  it("does not stop on unmodeled objects that all lie in an assumed schema", async () => {
    const operators = { ...unmodeled, context: { kind: "operator" } };

    const inStripe = harness({
      loadDiagnostics: [operators],
      identities: {
        operator: ["stripe.===(pg_catalog.int4, pg_catalog.int4)"],
      },
    });

    const passed = await inStackDiff({
      ...inStripe.base,
      assumed: { schemas: ["stripe"] },
    });

    expect(passed.blocking).toEqual([]);
    expect(passed.diagnostics).toEqual([operators]);
    expect(inStripe.events).toContain("probe unmodeled");

    const outside = await inStackDiff({
      ...harness({
        loadDiagnostics: [operators],
        identities: {
          operator: [
            "stripe.===(pg_catalog.int4, pg_catalog.int4)",
            "public.===(pg_catalog.int4, pg_catalog.int4)",
          ],
        },
      }).base,
      assumed: { schemas: ["stripe"] },
    });

    expect(outside.blocking).toEqual([operators]);

    const unscoped = harness({ loadDiagnostics: [operators] });

    await inStackDiff(unscoped.base);

    expect(unscoped.events).not.toContain("probe unmodeled");
  });

  it("stops on an object pg-delta cannot manage unless coverage is relaxed", async () => {
    const stopped = await inStackDiff(
      harness({ loadDiagnostics: [unmodeled] }).base,
    );

    expect(stopped.sql).toBe("");
    expect(stopped.blocking).toEqual([unmodeled]);

    const relaxed = await inStackDiff({
      ...harness({ loadDiagnostics: [unmodeled] }).base,
      strictCoverage: false,
    });

    expect(relaxed.blocking).toEqual([]);
    expect(relaxed.sql).toContain("create table a ()");
  });

  it("proves the plan on a clone and drops the clone", async () => {
    const { base, events } = harness();
    const cleaned: string[] = [];

    const result = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () =>
        Promise.resolve({
          url: "postgresql://clone",
          cleanup: () => {
            cleaned.push("clone");

            return Promise.resolve();
          },
        }),
    });

    expect(events).toContain("prove");
    expect(result.proof).toEqual({ status: "proved" });
    expect(cleaned).toEqual(["clone", "clone"]);
  });

  it("refuses to render or return proved when renderPlanFiles is unavailable", async () => {
    const { base } = harness();
    const originalLoadDelta = base.loadDelta!;

    await expect(
      inStackDiff({
        ...base,
        prove: true,
        loadDelta: async () => {
          const delta = await originalLoadDelta();
          const withoutRenderer = { ...delta };
          delete (withoutRenderer as { renderPlanFiles?: unknown })
            .renderPlanFiles;

          return withoutRenderer;
        },
      }),
    ).rejects.toMatchObject({
      code: "failed",
      message: expect.stringContaining("renderPlanFiles is unavailable"),
    });
  });

  it("distinguishes invalid_routine_body from routine_body_not_validated by code and preserves diagnostics across cache hits", async () => {
    const loadDiagnostics = [
      {
        code: "invalid_routine_body",
        severity: "warning" as const,
        message: "column missing_col does not exist in routine foo()",
        context: { file: "supabase/schemas/foo.sql", line: 12 },
      },
      {
        code: "routine_body_not_validated",
        severity: "warning" as const,
        message: "routine bar() body could not be validated",
        context: { file: "supabase/schemas/bar.sql", line: 4 },
      },
    ];

    const planCache = {
      store: createPlanStore(join(root, "cache-routine"), "1.0.0"),
      tools: "pg-delta@1:pg-topo@1",
    };

    const first = harness({ loadDiagnostics });

    const fresh = await inStackDiff({
      ...first.base,
      planCache,
      fingerprint: () => Promise.resolve("fp-routine-diag"),
    });

    expect(fresh.cache).toBe("miss");
    expect(fresh.warnings).toEqual([
      {
        code: "invalid_routine_body",
        severity: "warning",
        message: "column missing_col does not exist in routine foo()",
        file: "supabase/schemas/foo.sql",
        line: 12,
        routineState: "invalid",
      },
      {
        code: "routine_body_not_validated",
        severity: "warning",
        message: "routine bar() body could not be validated",
        file: "supabase/schemas/bar.sql",
        line: 4,
        routineState: "unvalidated",
      },
    ]);

    const second = harness({ loadDiagnostics });

    const cached = await inStackDiff({
      ...second.base,
      planCache: {
        store: createPlanStore(join(root, "cache-routine"), "1.0.0"),
        tools: "pg-delta@1:pg-topo@1",
      },
      fingerprint: () => Promise.resolve("fp-routine-diag"),
    });

    expect(cached.cache).toBe("hit");
    expect(cached.warnings).toEqual(fresh.warnings);
    expect(cached.diagnostics).toEqual(fresh.diagnostics);
  });

  it("blocks publication when pg-delta reports data_statement diagnostics", async () => {
    const { base } = harness({
      loadDiagnostics: [
        {
          code: "data_statement",
          severity: "warning",
          message: "managed user table public.items contains rows",
          context: { file: "supabase/schemas/items.sql" },
        },
      ],
    });

    const result = await inStackDiff(base);

    expect(result.schemaDml).toEqual([
      {
        file: "supabase/schemas/items.sql",
        stmt: "managed user table public.items contains rows",
      },
    ]);
    expect(result.sql).toBe("");
    expect(result.files).toEqual([]);
  });

  it("replays rendered migration files and handles replay clone errors, apply failures, and residual drift", async () => {
    const renderedFiles = [
      {
        suffix: "0001_tx",
        contents: "create table public.tx_test ();",
        transactional: true,
      },
      {
        suffix: null,
        contents: "create index concurrently idx_x on public.tx_test (id);",
        transactional: false,
      },
    ];

    const { base } = harness();
    const loadBaseDelta = base.loadDelta;
    const origOpen = base.openPool;

    if (loadBaseDelta === undefined || origOpen === undefined) {
      throw new Error("expected harness loadDelta and openPool");
    }

    const withRenderedFiles = async (): ReturnType<typeof loadBaseDelta> => {
      const delta = await loadBaseDelta();

      return {
        ...delta,
        renderPlanFiles: () => ({ files: renderedFiles, changes: [] }),
      } as unknown as Awaited<ReturnType<typeof loadBaseDelta>>;
    };

    let planCalls = 0;

    const clean = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () =>
        Promise.resolve({
          url: "postgresql://clone",
          cleanup: () => Promise.resolve(),
        }),
      loadDelta: async () => {
        const delta = await loadBaseDelta();
        const origPlan = delta.planSchemaFiles;

        return {
          ...delta,
          renderPlanFiles: () => ({ files: renderedFiles, changes: [] }),
          planSchemaFiles: async (...args: Parameters<typeof origPlan>) => {
            planCalls += 1;
            const res = await origPlan(...args);

            return planCalls > 1
              ? { ...res, plan: { ...res.plan, actions: [] } }
              : res;
          },
        } as unknown as typeof delta;
      },
    });

    expect(clean.proof).toEqual({ status: "proved" });

    // Verify replay receives the exact final migration bytes and transaction
    // boundaries written to disk.
    const replayQueries: string[] = [];
    let replayPlanCalls = 0;
    let replayCloneCalls = 0;

    const parity = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () => {
        replayCloneCalls += 1;

        return Promise.resolve({
          url: `postgresql://clone-${String(replayCloneCalls)}`,
          cleanup: () => Promise.resolve(),
        });
      },
      openPool: async (url) => {
        const pool = await origOpen(url);

        if (url !== "postgresql://clone-2") {
          return pool;
        }

        const origQuery = pool.query.bind(pool);

        return {
          query: (text: string) => {
            replayQueries.push(text);

            return origQuery(text);
          },
          end: () => pool.end(),
          // SAFETY: proveOnClone only calls query() and end() on the replay pool.
        } as unknown as typeof pool;
      },
      loadDelta: async () => {
        const delta = await loadBaseDelta();
        const origPlan = delta.planSchemaFiles;

        return {
          ...delta,
          renderPlanFiles: () => ({ files: renderedFiles, changes: [] }),
          planSchemaFiles: async (...args: Parameters<typeof origPlan>) => {
            replayPlanCalls += 1;
            const res = await origPlan(...args);

            return replayPlanCalls > 1
              ? { ...res, plan: { ...res.plan, actions: [] } }
              : res;
          },
        } as unknown as typeof delta;
      },
    });

    expect(parity.proof).toEqual({ status: "proved" });
    expect(replayQueries).toEqual([
      "begin",
      `${MIGRATION_HEADER}\ncreate table public.tx_test ();\n`,
      "commit",
      `${MIGRATION_HEADER}\ncreate index concurrently idx_x on public.tx_test (id);\n`,
    ]);

    let cloneCalls = 0;

    const skippedRefused = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () => {
        cloneCalls += 1;

        if (cloneCalls === 1) {
          return Promise.resolve({
            url: "postgresql://clone-1",
            cleanup: () => Promise.resolve(),
          });
        }

        return Promise.reject(
          new CloneRefusedError(new Error("refused replay clone"), []),
        );
      },
      loadDelta: withRenderedFiles,
    });

    expect(skippedRefused.proof?.status).toBe("skipped");

    let genericCalls = 0;

    const skippedGeneric = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () => {
        genericCalls += 1;

        if (genericCalls === 1) {
          return Promise.resolve({
            url: "postgresql://clone-1",
            cleanup: () => Promise.resolve(),
          });
        }

        return Promise.reject(new Error("boom clone"));
      },
      loadDelta: withRenderedFiles,
    });

    expect(skippedGeneric.proof?.status).toBe("skipped");

    const failedApply = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () =>
        Promise.resolve({
          url: "postgresql://replay-fail",
          cleanup: () => Promise.resolve(),
        }),
      openPool: async (url: string) => {
        const pool = await origOpen(url);

        if (url !== "postgresql://replay-fail") {
          return pool;
        }

        return {
          query: (sql: string) => {
            if (sql.includes("tx_test") || sql === "rollback") {
              return Promise.reject(new Error("syntax error in segment"));
            }

            return Promise.resolve({ rows: [] });
          },
          end: () => pool.end(),
          on: () => pool,
        } as unknown as typeof pool;
      },
      loadDelta: withRenderedFiles,
    });

    expect(failedApply.proof?.status).toBe("failed");

    const failedDrift = await inStackDiff({
      ...base,
      prove: true,
      cloneStack: () =>
        Promise.resolve({
          url: "postgresql://clone-drift",
          cleanup: () => Promise.resolve(),
        }),
      loadDelta: withRenderedFiles,
    });

    expect(failedDrift.proof?.status).toBe("failed");
  });

  it("refuses a plan the proof rejects", async () => {
    const result = await inStackDiff({
      ...harness({
        verdict: {
          ok: false,
          dataViolations: [
            { table: { schema: "public", name: "b" }, before: 3, after: 0 },
          ],
        },
      }).base,
      prove: true,
      cloneStack: () =>
        Promise.resolve({
          url: "postgresql://clone",
          cleanup: () => Promise.resolve(),
        }),
    });

    expect(result.sql).toBe("");
    expect(result.proof).toEqual({
      status: "failed",
      problems: ["public.b lost data (3 rows before, 0 after)"],
    });
  });

  it("skips the proof when the stack cannot be cloned", async () => {
    const result = await inStackDiff({
      ...harness().base,
      prove: true,
      cloneStack: () => Promise.reject(new Error("permission denied")),
    });

    expect(result.sql).toContain("create table a ()");
    expect(result.proof).toMatchObject({ status: "skipped" });
  });

  it("gives the sessions that held the stack as the reason the proof was skipped", async () => {
    const refused = new CloneRefusedError(new Error("in use"), [
      { role: "worker", application: "", superuser: false },
    ]);

    const result = await inStackDiff({
      ...harness().base,
      prove: true,
      cloneStack: () => Promise.reject(refused),
    });

    expect(result.proof).toEqual({
      status: "skipped",
      reason:
        "the stack could not be cloned: `create database ... template` needs the stack's database to have no other session, and a session as worker stayed connected",
    });
  });

  it("refuses the statements the shadow invents unless they are allowed", async () => {
    const refused = await inStackDiff(harness({ platform: true }).base);

    expect(refused.sql).toBe("");
    expect(refused.platformBlocked).toBe(true);
    expect(refused.platform.map((statement) => statement.kind)).toEqual([
      "default privileges",
      "default grant",
      "default grant",
      "extension",
    ]);

    const allowed = await inStackDiff({
      ...harness({ platform: true }).base,
      allowPlatformStatements: true,
    });

    expect(allowed.platformBlocked).toBe(false);
    expect(allowed.sql).toContain('DROP EXTENSION "uuid-ossp";');
    expect(allowed.sql).toContain("create table a ()");
  });

  it("finds nothing to refuse in a plan of the files' own objects", async () => {
    const result = await inStackDiff(harness().base);

    expect(result.platform).toEqual([]);
    expect(result.platformBlocked).toBe(false);
  });

  it("explains a shadow load that fails on an object Supabase starts with", async () => {
    const h = harness({ loadFails: true });

    await expect(inStackDiff(h.base)).rejects.toMatchObject({
      code: "failed",
      message: expect.stringMatching(
        /shadow load stuck[\s\S]*uuid_generate_v4\(\) does not exist[\s\S]*does not start from the baseline[\s\S]*declarative sync/u,
      ),
    });
    expect(h.events).toContain("cleanup");
  });

  it("treats an unreadable migrations table as nothing applied", async () => {
    const h = harness();

    const failing: PgQueryable = {
      query: () => Promise.reject(new Error("no table")),
    };

    await expect(
      inStackDiff({
        ...h.base,
        open: fakeConnect(withPolicy(failing)).connect,
        migrations: ["supabase/migrations/20260101000000_a.sql"],
      }),
    ).rejects.toMatchObject({ code: "check_failed" });
  });

  it("blocks destructive actions unless data loss is allowed", async () => {
    const blocked = await inStackDiff(harness({ destructive: true }).base);

    expect(blocked.sql).toBe("");
    expect(blocked.gate.blocked).toBe(true);
    expect(blocked.issues[0]?.code).toBe("plan_data_loss");

    const allowed = await inStackDiff({
      ...harness({ destructive: true }).base,
      allowDataLoss: true,
    });

    expect(allowed.sql).toContain("drop table b;");
    expect(allowed.gate.blocked).toBe(false);
  });

  it("obeys the policy the stack records", async () => {
    const forbidden = { row: { data_loss: "forbidden" } };

    const blocked = await inStackDiff({
      ...harness({ destructive: true, policy: forbidden }).base,
      allowDataLoss: true,
    });

    expect(blocked.gate.blocked).toBe(true);
    expect(blocked.policy).toMatchObject({
      recorded: true,
      dataLoss: "forbidden",
    });

    const permitted = await inStackDiff(
      harness({
        destructive: true,
        policy: { row: { data_loss: "permitted" } },
      }).base,
    );

    expect(permitted.gate.blocked).toBe(false);

    await expect(
      inStackDiff(harness({ policy: { row: { change: ["reconcile"] } } }).base),
    ).rejects.toMatchObject({ code: "policy_forbids" });
  });

  it("obeys the stricter of the stack's policy and the one passed in", async () => {
    const result = await inStackDiff({
      ...harness({
        destructive: true,
        policy: { row: { data_loss: "permitted" } },
      }).base,
      policy: { ...UNRECORDED_POLICY, recorded: true, dataLoss: "forbidden" },
      allowDataLoss: true,
    });

    expect(result.gate.blocked).toBe(true);
  });

  it("judges a role change by the restrictive policies of the stack", async () => {
    const deltas: PlanDeltaLike[] = [
      {
        verb: "set",
        // SAFETY: a policy id as pg-delta writes it.
        id: {
          kind: "policy",
          schema: "public",
          table: "todos",
          name: "tenant",
        } as PlanIdLike,
        attr: "roles",
        from: ["anon", "authenticated"],
        to: ["authenticated"],
      },
    ];

    const narrowed = await inStackDiff(harness({ deltas }).base);

    expect(narrowed.gate.widening).toEqual([]);

    const opened = await inStackDiff(
      harness({ deltas, policy: { restrictive: ["public.todos.tenant"] } })
        .base,
    );

    expect(opened.gate).toMatchObject({
      blocked: true,
      widening: [{ kind: "policy", object: "public.todos.tenant" }],
    });
  });

  it("asks about a rename nobody confirmed and plans it once", async () => {
    const { base, accepted } = harness({
      candidates: [
        {
          kind: "table",
          from: table("old"),
          to: table("fresh"),
          status: "unambiguous",
        },
      ],
    });

    const result = await inStackDiff(base);

    expect(result.gate.questions).toHaveLength(1);
    expect(accepted).toEqual([[]]);
  });

  it("plans again with a rename a hint confirmed", async () => {
    const candidate: FakeCandidate = {
      kind: "table",
      from: table("old"),
      to: table("fresh"),
      status: "unambiguous",
    };

    const { base, accepted, events } = harness({ candidates: [candidate] });

    const result = await inStackDiff({
      ...base,
      hints: [{ from: "old", to: "fresh" }],
    });

    expect(result.gate.accepted).toHaveLength(1);
    expect(accepted).toEqual([[], [candidate]]);
    // The first plan filled the first shadow, so the second plan gets its own.
    expect(events.filter((event) => event === "cleanup")).toHaveLength(2);
  });

  it("reports an ambiguous rename with its reason", async () => {
    const { base } = harness({
      candidates: [
        {
          kind: "table",
          from: table("old"),
          to: table("fresh"),
          status: "nearMiss",
          reason: "an index names the table",
        },
      ],
    });

    const result = await inStackDiff(base);

    expect(result.gate.unresolved).toHaveLength(1);
    expect(result.issues[0]?.message).toContain("an index names the table");
  });

  it("refuses to diff a stack that lags behind the migrations", async () => {
    const { base } = harness({ applied: [] });

    await expect(
      inStackDiff({
        ...base,
        migrations: [1, 2, 3, 4].map(
          (day) => `supabase/migrations/2026010${String(day)}000000_m.sql`,
        ),
      }),
    ).rejects.toThrow(
      /has not applied 4 migration\(s\) \(.+20260101000000_m\.sql, .+20260102000000_m\.sql, .+20260103000000_m\.sql, \.\.\.\)/,
    );
  });

  it("reports a shadow database it can't create", async () => {
    const { base } = harness({ provisionFails: true });

    await expect(inStackDiff(base)).rejects.toThrow(
      /permission denied to create database/,
    );
  });

  it("lists the migration files in order", async () => {
    await writeFile(
      join(root, "supabase/migrations/20250101000000_older.sql"),
      "",
    );

    expect(await migrationFiles(root, "supabase")).toEqual([
      "supabase/migrations/20250101000000_older.sql",
      "supabase/migrations/20260101000000_init.sql",
    ]);
  });

  const clone = () =>
    Promise.resolve({
      url: "postgresql://clone",
      cleanup: () => Promise.resolve(),
    });

  it.each([
    [{ applyError: new Error("boom") }, ["an action failed: boom"]],
    [{ driftDeltas: [1, 2] }, ["2 difference(s) remain after the plan runs"]],
    [
      { rewriteViolations: [{ table: { schema: "public", name: "b" } }] },
      ["public.b was rewritten by an action that did not declare it"],
    ],
    [{}, ["the plan did not converge"]],
  ])("words the proof's finding %o", async (verdict, problems) => {
    const result = await inStackDiff({
      ...harness({ verdict: { ok: false, ...verdict } }).base,
      prove: true,
      cloneStack: clone,
    });

    expect(result.proof).toEqual({ status: "failed", problems });
  });

  it("names a clone failure that is not an Error", async () => {
    const result = await inStackDiff({
      ...harness().base,
      prove: true,
      cloneStack: () => Promise.reject("no template"),
    });

    expect(result.proof).toEqual({
      status: "skipped",
      reason: "the stack could not be cloned (no template)",
    });
  });

  it("clones through the pools it opens when no cloneStack is given", async () => {
    const queries: string[] = [];
    const h = harness();

    const result = await inStackDiff({
      ...h.base,
      prove: true,
      openPool: () =>
        Promise.resolve({
          query: (text: string) => {
            queries.push(text);

            return Promise.resolve({ rows: [] });
          },
          end: () => Promise.resolve(),
        } as never),
    });

    expect(result.proof).toEqual({ status: "proved" });
    expect(queries.some((text) => text.startsWith("create database"))).toBe(
      true,
    );
    expect(queries.at(-1)).toMatch(
      /^drop database if exists "bsb_proof_\w+" with \(force\)$/u,
    );
  });

  describe("with the plan cache", () => {
    let fingerprint = "a";

    const cached = (
      base: Parameters<typeof inStackDiff>[0],
      tools = "pg-delta@1:pg-topo@1",
    ): Parameters<typeof inStackDiff>[0] => ({
      ...base,
      // A new store per run, as in a new process.
      planCache: {
        store: createPlanStore(join(root, "cache"), "1.0.0"),
        tools,
      },
      fingerprint: () => Promise.resolve(fingerprint),
    });

    /** The result without the cache verdict, as the CLI prints it. */
    const printed = (result: Awaited<ReturnType<typeof inStackDiff>>): string =>
      JSON.stringify({ ...result, cache: undefined });

    beforeEach(() => {
      fingerprint = "a";
    });

    it("stores the plan, then serves it without a shadow or a plan", async () => {
      const first = harness();
      const fresh = await inStackDiff(cached(first.base));

      expect(fresh.cache).toBe("miss");
      expect(first.events).toContain("plan supabase/schemas/a.sql");

      const second = harness();
      const reused = await inStackDiff(cached(second.base));

      expect(reused.cache).toBe("hit");
      expect(
        second.events.filter((event) => /^(shadow|plan) /u.test(event)),
      ).toEqual([]);
      expect(second.events).not.toContain("cleanup");
      expect(printed(reused)).toBe(printed(fresh));
    });

    it("keeps no plan it refused for the statements the shadow invents", async () => {
      const refused = await inStackDiff(
        cached(harness({ platform: true }).base),
      );

      expect(refused.platformBlocked).toBe(true);
      expect(refused.cache).toBe("miss");

      const again = harness({ platform: true });
      const second = await inStackDiff(cached(again.base));

      expect(second.cache).toBe("miss");
      expect(again.events).toContain("plan supabase/schemas/a.sql");

      const allowed = await inStackDiff({
        ...cached(harness({ platform: true }).base),
        allowPlatformStatements: true,
      });

      const hit = await inStackDiff(cached(harness({ platform: true }).base));

      expect(allowed.cache).toBe("miss");
      expect(hit.cache).toBe("hit");
      expect(hit.platformBlocked).toBe(true);
      expect(hit.sql).toBe("");
    });

    it("plans again when the target fingerprint changes", async () => {
      await inStackDiff(cached(harness().base));
      fingerprint = "b";

      const second = harness();
      const result = await inStackDiff(cached(second.base));

      expect(result.cache).toBe("miss");
      expect(second.events).toContain("plan supabase/schemas/a.sql");
    });

    it("skips committing the cache when the post-plan open or fingerprint fails", async () => {
      const first = cached(harness().base);
      const origOpen = first.open;

      if (origOpen === undefined) {
        throw new Error("expected open");
      }

      let openCalls = 0;

      const openFailed = await inStackDiff({
        ...first,
        open: (url: string) => {
          openCalls += 1;

          if (openCalls > 1) {
            return Promise.reject(new Error("connection dropped"));
          }

          return origOpen(url);
        },
      });

      expect(openFailed.cache).toBe("miss");

      const second = cached(harness().base);
      let fpCalls = 0;

      const fpFailed = await inStackDiff({
        ...second,
        fingerprint: () => {
          fpCalls += 1;

          if (fpCalls > 1) {
            return Promise.reject(new Error("fingerprint failed"));
          }

          return Promise.resolve("a");
        },
      });

      expect(fpFailed.cache).toBe("miss");
    });

    it("plans again when a schema file changes", async () => {
      await inStackDiff(cached(harness().base));
      await writeFile(
        join(root, "supabase/schemas/a.sql"),
        "create table a (id int);",
      );

      const result = await inStackDiff(cached(harness().base));

      expect(result.cache).toBe("miss");
    });

    it("plans with the scoped profile and again when the scope changes", async () => {
      const first = harness();

      await inStackDiff(cached(first.base));

      expect(first.profiles).toEqual(["supabase"]);

      const scoped = harness();

      const result = await inStackDiff({
        ...cached(scoped.base),
        assumed: { schemas: ["stripe"], queues: ["stripe_*"] },
      });

      expect(result.cache).toBe("miss");
      expect(scoped.profiles).toEqual(["supabase+assumed"]);

      const same = await inStackDiff({
        ...cached(harness().base),
        assumed: { queues: ["stripe_*"], schemas: ["stripe", "stripe"] },
      });

      expect(same.cache).toBe("hit");

      const wider = await inStackDiff({
        ...cached(harness().base),
        assumed: { schemas: ["stripe", "billing"], queues: ["stripe_*"] },
      });

      expect(wider.cache).toBe("miss");
    });

    it("plans again after a pg-delta or pg-topo upgrade", async () => {
      await inStackDiff(cached(harness().base));

      const result = await inStackDiff(
        cached(harness().base, "pg-delta@2:pg-topo@1"),
      );

      expect(result.cache).toBe("miss");
    });

    it("stores nothing when the database changed while pg-delta planned", async () => {
      let reads = 0;

      const racing = {
        ...cached(harness().base),
        fingerprint: () => {
          reads += 1;

          return Promise.resolve(reads === 1 ? "a" : "b");
        },
      };

      await inStackDiff(racing);
      fingerprint = "a";

      const result = await inStackDiff(cached(harness().base));

      expect(reads).toBe(2);
      expect(result.cache).toBe("miss");
    });

    it("plans without the cache when the fingerprint cannot be read", async () => {
      const { base, events } = harness();

      const result = await inStackDiff({
        ...cached(base),
        fingerprint: () => Promise.reject(new Error("permission denied")),
      });

      expect(result.cache).toBe("off");
      expect(events).toContain("plan supabase/schemas/a.sql");

      const again = await inStackDiff(cached(harness().base));

      expect(again.cache).toBe("miss");
    });

    it("keys the second plan on the renames a hint accepted", async () => {
      const candidate: FakeCandidate = {
        kind: "table",
        from: table("old"),
        to: table("fresh"),
        status: "unambiguous",
      };

      const first = harness({ candidates: [candidate] });

      const fresh = await inStackDiff({
        ...cached(first.base),
        hints: [{ from: "old", to: "fresh" }],
      });

      expect(first.accepted).toEqual([[], [candidate]]);

      const second = harness({ candidates: [candidate] });

      const reused = await inStackDiff({
        ...cached(second.base),
        hints: [{ from: "old", to: "fresh" }],
      });

      expect(second.accepted).toEqual([]);
      expect(reused.cache).toBe("hit");
      expect(printed(reused)).toBe(printed(fresh));
    });

    it("applies the gate to a stored plan, so --allow-data-loss needs no new plan", async () => {
      await inStackDiff(cached(harness({ destructive: true }).base));

      const second = harness({ destructive: true });

      const allowed = await inStackDiff({
        ...cached(second.base),
        allowDataLoss: true,
      });

      expect(allowed.cache).toBe("hit");
      expect(allowed.sql).toContain("drop table b;");
      expect(second.events).not.toContain("plan supabase/schemas/a.sql");
    });

    it("plans fresh for --prove, which needs the extracts", async () => {
      await inStackDiff(cached(harness().base));

      const second = harness();

      const result = await inStackDiff({
        ...cached(second.base),
        prove: true,
        cloneStack: () =>
          Promise.resolve({
            url: "postgresql://clone",
            cleanup: () => Promise.resolve(),
          }),
      });

      expect(result.cache).toBe("off");
      expect(second.events).toContain("prove");
    });

    it("reports the cache as off without a store", async () => {
      const result = await inStackDiff(harness().base);

      expect(result.cache).toBe("off");
    });
  });

  it("reads _custom/ files with pg-delta's own frontends", async () => {
    const custom = join(root, "supabase/schemas/_custom");

    await mkdir(custom, { recursive: true });
    await writeFile(join(custom, "bare.sql"), "create cast (a as b);");

    const result = await inStackDiff(harness().base);

    expect(result.custom).toEqual([
      { path: expect.stringContaining("bare.sql"), status: "undelivered" },
    ]);
  });
});

describe("cloneStackDatabase", () => {
  function fakePool(
    failures: number,
    sessions: Record<string, unknown>[] = [],
  ) {
    const calls: string[] = [];
    let left = failures;

    const pool = {
      query: (text: string, values?: unknown[]) => {
        calls.push(values === undefined ? text : `${text} ${String(values)}`);

        if (text.startsWith("create database") && left > 0) {
          left -= 1;

          return Promise.reject(new Error("source database is being accessed"));
        }

        if (text.startsWith("drop database")) {
          return Promise.reject(new Error("database is in use"));
        }

        if (text.includes("pg_roles")) {
          return Promise.resolve({ rows: sessions });
        }

        return Promise.resolve({ rows: [] });
      },
      end: () => {
        calls.push("end");

        return Promise.resolve();
      },
    };

    const open = (url: string) => {
      calls.push(url);

      return Promise.resolve(pool as never);
    };

    return { calls, open };
  }

  it("copies the database from the admin database, retrying once, and drops it even when the drop fails", async () => {
    const { calls, open } = fakePool(1);

    const cloned = await cloneStackDatabase(
      "postgresql://postgres:pw@127.0.0.1:54322/my%20db",
      open,
    );

    const name = /\/(bsb_proof_\w+)$/u.exec(cloned.url)?.[1];

    expect(cloned.url).toMatch(
      /^postgresql:\/\/postgres:pw@127\.0\.0\.1:54322\/bsb_proof_/u,
    );
    expect(calls[0]).toBe("postgresql://postgres:pw@127.0.0.1:54322/postgres");
    expect(calls.filter((call) => call.startsWith("create database"))).toEqual([
      `create database "${String(name)}" template "my db"`,
      `create database "${String(name)}" template "my db"`,
    ]);
    expect(calls[1]).toContain("pg_terminate_backend");
    expect(calls[1]).toContain(" my db");

    await expect(cloned.cleanup()).resolves.toBeUndefined();

    expect(calls.slice(-2)).toEqual([
      `drop database if exists "${String(name)}" with (force)`,
      "end",
    ]);
  });

  it("ends the pool and rethrows when the copy fails twice", async () => {
    const { calls, open } = fakePool(2);

    await expect(cloneStackDatabase(STACK_URL, open)).rejects.toThrow(
      "source database is being accessed",
    );
    expect(calls.at(-1)).toBe("end");
  });

  it("names the session that kept the stack from being copied", async () => {
    const { open } = fakePool(2, [
      {
        role: "supabase_admin",
        application: "pg_cron scheduler",
        superuser: true,
      },
      { role: "postgres", application: "pg_net 0.20.4", superuser: false },
    ]);

    const refused = await cloneStackDatabase(STACK_URL, open).catch(
      (error: unknown) => error,
    );

    expect(refused).toBeInstanceOf(CloneRefusedError);
    expect((refused as CloneRefusedError).blockers).toHaveLength(2);
    expect((refused as Error).message).toBe(
      "the stack could not be cloned: `create database ... template` needs the stack's database to have no other session, and pg_cron scheduler as supabase_admin (a superuser) and pg_net 0.20.4 as postgres stayed connected. A stack that runs pg_cron cannot be cloned by the postgres role, which cannot end a superuser's session",
    );
  });
});

describe("migration segment, DML and warning checks", () => {
  it("flags DML statements in declarative schemas and _custom/ while allowing block data files", () => {
    const findings = findSchemaDml([
      {
        file: "supabase/schemas/app/seed.sql",
        stmt: "-- comment\nINSERT INTO public.roles (key) VALUES ('admin');",
      },
      {
        file: "supabase/schemas/_custom/backfill.sql",
        stmt: "UPDATE public.items SET active = true;",
      },
      {
        file: "supabase/schemas/blocks/roles_data.sql",
        stmt: "INSERT INTO public.roles (key) VALUES ('member');",
      },
      {
        file: "supabase/schemas/app/tables.sql",
        stmt: "CREATE TABLE public.a (id int);",
      },
    ]);

    expect(findings).toHaveLength(2);
    expect(findings.map((f) => f.file)).toEqual([
      "supabase/schemas/app/seed.sql",
      "supabase/schemas/_custom/backfill.sql",
    ]);
  });

  it("rejects non-transactional multi-statement segments and empty segments", () => {
    const problems = validateRunnerSegments([
      {
        suffix: "_1",
        contents:
          "set check_function_bodies = off;\nCREATE INDEX CONCURRENTLY idx_a ON public.a (id);\nreset all;\n",
        transactional: false,
        actionCount: 1,
      },
      {
        suffix: "_2",
        contents: "-- only comments\n",
        transactional: true,
        actionCount: 0,
      },
      {
        suffix: "_3",
        contents: "CREATE INDEX CONCURRENTLY idx_b ON public.b (id);\n",
        transactional: false,
        actionCount: 1,
      },
    ]);

    expect(problems).toHaveLength(2);
    expect(problems[0]).toContain("non-transactional");
    expect(problems[1]).toContain("empty");
  });

  it("distinguishes invalid from unvalidated routine bodies and preserves locations", () => {
    const warnings = extractDiffWarnings([
      {
        code: "routine_body_invalid",
        severity: "error",
        message: "syntax error in function body",
        context: { file: "supabase/schemas/app/fn.sql", line: 14 },
      },
      {
        code: "routine_body_unvalidated",
        severity: "warning",
        message: "function body skipped because check_function_bodies = off",
        context: { file: "supabase/schemas/app/fn.sql", line: 32 },
      },
    ] as Parameters<typeof extractDiffWarnings>[0]);

    expect(warnings).toEqual([
      {
        code: "routine_body_invalid",
        severity: "error",
        message: "syntax error in function body",
        file: "supabase/schemas/app/fn.sql",
        line: 14,
        routineState: "invalid",
      },
      {
        code: "routine_body_unvalidated",
        severity: "warning",
        message: "function body skipped because check_function_bodies = off",
        file: "supabase/schemas/app/fn.sql",
        line: 32,
        routineState: "unvalidated",
      },
    ]);
  });

  it("handles comments, quotes, dollar quotes, and trailing tokens when counting statements", () => {
    const problems = validateRunnerSegments([
      {
        suffix: null,
        contents:
          "-- line comment;\n/* block ; comment */\nCREATE INDEX CONCURRENTLY \"a\"\"b\" ON public.t (('x''y' || $q$a;b$q$))",
        transactional: false,
        actionCount: 1,
      },
      {
        suffix: "_empty",
        contents: "/* only comment */ -- trailing\n",
        transactional: true,
        actionCount: 0,
      },
    ]);

    expect(problems).toEqual([
      "segment _empty is empty and cannot be written.",
    ]);
  });

  it("sorts diff warnings deterministically by code, severity, file, line, and message and skips non-routine info/errors", () => {
    const warnings = extractDiffWarnings([
      {
        code: "b_code",
        severity: "warning",
        message: "z",
        context: { file: "b.sql", line: 10 },
      },
      {
        code: "a_code",
        severity: "warning",
        message: "second",
        context: { file: "a.sql", line: 2 },
      },
      {
        code: "a_code",
        severity: "warning",
        message: "first",
        context: { file: "a.sql", line: 2 },
      },
      {
        code: "a_code",
        severity: "warning",
        message: "earlier line",
        context: { file: "a.sql", line: 1 },
      },
      {
        code: "a_code",
        severity: "warning",
        message: "other file",
        context: { file: "b.sql", line: 1 },
      },
      { code: "routine_x", severity: "warning", message: "warn" },
      { code: "routine_x", severity: "error", message: "err" },
      { code: "other_error", severity: "error", message: "ignored" },
    ] as Parameters<typeof extractDiffWarnings>[0]);

    expect(
      warnings.map((w) => [w.code, w.severity, w.file, w.line, w.message]),
    ).toEqual([
      ["a_code", "warning", "a.sql", 1, "earlier line"],
      ["a_code", "warning", "a.sql", 2, "first"],
      ["a_code", "warning", "a.sql", 2, "second"],
      ["a_code", "warning", "b.sql", 1, "other file"],
      ["b_code", "warning", "b.sql", 10, "z"],
      ["routine_x", "error", undefined, undefined, "err"],
      ["routine_x", "warning", undefined, undefined, "warn"],
    ]);
  });
});

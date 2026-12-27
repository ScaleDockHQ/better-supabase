import {
  chmod,
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { DbDiffDeps } from "../../../src/cli/commands/db.ts";
import type { DatabasePolicy } from "../../../src/cli/database-policy.ts";
import type {
  InStackDiffOptions,
  InStackDiffResult,
} from "../../../src/cli/in-stack-diff.ts";
import type { PlanIdLike } from "../../../src/create/access-widening.ts";

import { setCacheEnabled } from "../../../src/cli/cache/store.ts";
import {
  dbDiffCommand,
  dbQueryCommand,
  reserveMigrationPaths,
  runDbDiff as runDbDiffUnchecked,
  runDbQuery as runDbQueryUnchecked,
} from "../../../src/cli/commands/db.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { run } from "../../../src/cli/core/run.ts";
import { UNRECORDED_POLICY } from "../../../src/cli/database-policy.ts";
import { MIGRATION_HEADER } from "../../../src/cli/in-stack-diff.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { gatePlan } from "../../../src/create/plan-gate.ts";
import { checkingData } from "../data-validator.ts";
import { fakeConnect } from "../fixtures/fake-connect.ts";
import { withPolicy } from "../fixtures/fake-policy.ts";

const runDbDiff = checkingData("db diff", runDbDiffUnchecked);

const runDbQuery = checkingData("db query", runDbQueryUnchecked);

describe("db query", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-db-"));
    await writeFile(join(root, "a.sql"), "select 1; select 2;");
    await writeFile(join(root, "b.sql"), "select 3;");
  });

  afterEach(async () => {
    vi.useRealTimers();
    await rm(root, { recursive: true, force: true });
  });

  function run(
    argv: string[],
    fail?: string,
    policy: Parameters<typeof withPolicy>[1] = {},
  ): { done: ReturnType<typeof runDbQuery>; sent: string[] } {
    const sent: string[] = [];

    const open = fakeConnect(
      withPolicy(
        {
          query: (text: string) => {
            sent.push(text);

            return text === fail
              ? Promise.reject(new Error("boom"))
              : Promise.resolve({ rows: [] });
          },
        },
        policy,
      ),
    );

    const done = runDbQuery(
      resolveConfig({}, root),
      parseCommandArgs(dbQueryCommand, argv),
      { DATABASE_URL: "postgresql://postgres@127.0.0.1:5432/postgres" },
      open.connect,
    );

    return { done, sent };
  }

  it("runs each file as one script, in order", async () => {
    const { done, sent } = run(["a.sql", "b.sql"]);
    const result = await done;

    expect(sent).toEqual(["select 1; select 2;", "select 3;"]);
    expect(result.code).toBe(0);
  });

  it("wraps the files in one transaction when asked", async () => {
    const { done, sent } = run(["--single-transaction", "a.sql", "b.sql"]);
    await done;

    expect(sent).toEqual([
      "begin",
      "select 1; select 2;",
      "select 3;",
      "commit",
    ]);
  });

  it("rolls back and names the failing file", async () => {
    const { done, sent } = run(
      ["--single-transaction", "a.sql", "b.sql"],
      "select 3;",
    );

    const result = await done;

    expect(sent.at(-1)).toBe("rollback");
    expect(result).toMatchObject({ code: 1, data: { failed: "b.sql" } });
  });

  it("reports an unreadable file", async () => {
    await expect(run(["missing.sql"]).done).rejects.toThrow("Could not read");
  });

  describe("on a database with a recorded policy", () => {
    const forbidden = {
      row: { data_loss: "forbidden", access_widening: "forbidden" },
    };

    it("refuses what the policy forbids before it runs anything", async () => {
      await writeFile(
        join(root, "a.sql"),
        "alter table t drop column a;\ngrant select on t to anon;",
      );

      const { done, sent } = run(["a.sql", "b.sql"], undefined, forbidden);

      await expect(done).rejects.toMatchObject({
        code: "policy_forbids",
        problem: {
          issues: [
            "a.sql: alter table t drop column a",
            "a.sql: grant select on t to anon",
          ],
        },
      });
      expect(sent).toEqual([]);
    });

    it("runs rows and reads without the reconcile strategy", async () => {
      const policy = { row: { change: ["migrate"] } };
      const reads = run(["a.sql"], undefined, policy);

      await expect(reads.done).resolves.toMatchObject({ code: 0 });

      await writeFile(join(root, "a.sql"), "create table t (id int);");

      await expect(
        run(["a.sql"], undefined, policy).done,
      ).rejects.toMatchObject({ code: "policy_forbids" });
    });

    it("asks once for everything that needs consent", async () => {
      await writeFile(
        join(root, "a.sql"),
        "delete from t;\ndrop policy p on t;",
      );

      const requests: string[] = [];

      await runDbQuery(
        resolveConfig({}, root),
        parseCommandArgs(dbQueryCommand, ["a.sql"]),
        { DATABASE_URL: "postgresql://postgres@127.0.0.1:5432/postgres" },
        fakeConnect(
          withPolicy(
            { query: () => Promise.resolve({ rows: [] }) },
            { row: {} },
          ),
        ).connect,
        undefined,
        ({ detail }) => {
          requests.push(detail);
        },
      );

      expect(requests).toEqual([
        "db query causes data loss (a.sql: delete from t). db query causes access widening (a.sql: drop policy p on t)",
      ]);
    });
  });

  it("asks for consent on a remote database", async () => {
    const requests: string[] = [];
    const open = fakeConnect({ query: () => Promise.resolve({ rows: [] }) });

    const result = await runDbQuery(
      resolveConfig({}, root),
      parseCommandArgs(dbQueryCommand, ["a.sql"]),
      {},
      open.connect,
      "postgresql://postgres@db.example.com:5432/postgres",
      (request) => {
        requests.push(request.effect);
      },
    );

    expect(result.code).toBe(0);
    expect(requests).toEqual(["database-write"]);
  });
});

describe("db diff", () => {
  let root: string;

  const env = {
    DATABASE_URL: "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
  };

  const remote = {
    DATABASE_URL:
      "postgresql://postgres:secret@db.example.supabase.co:5432/postgres",
  };

  const SHADOW =
    "failed to start shadow database: could not create shared memory segment: No space left on device";

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-10-21T08:00:00Z"));
    root = await mkdtemp(join(tmpdir(), "better-supabase-db-diff-"));
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/a.sql"), "create table a ();");
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  function deps(
    cli: { code: number; stdout?: string; stderr?: string },
    sql = "create table a ();",
    plan: Partial<InStackDiffResult> = {},
  ): {
    deps: DbDiffDeps;
    calls: string[][];
    inStack: InStackDiffOptions[];
    lines: string[];
  } {
    const calls: string[][] = [];
    const inStack: InStackDiffOptions[] = [];
    const lines: string[] = [];

    return {
      calls,
      inStack,
      lines,
      deps: {
        supabase: (args) => {
          calls.push([...args]);

          return Promise.resolve({ stdout: "", stderr: "", ...cli });
        },
        inStackDiff: (options) => {
          inStack.push(options);

          return Promise.resolve({
            sql,
            files: [],
            segmentProblems: [],
            schemaDml: [],
            warnings: [],
            gate: gatePlan({ actions: [], renameCandidates: [], deltas: [] }),
            policy: UNRECORDED_POLICY,
            issues: [],
            diagnostics: [],
            skipped: [],
            blocking: [],
            custom: [],
            platform: [],
            platformBlocked: false,
            cache: "off",
            ...plan,
          });
        },
        readPolicy: () => Promise.resolve(UNRECORDED_POLICY),
        log: (line) => lines.push(line),
      },
    };
  }

  const diff = (
    argv: string[],
    harness: ReturnType<typeof deps>,
    workflow: "pg-delta" | "migra" | "migrations" = "pg-delta",
    url = env,
  ): ReturnType<typeof runDbDiff> =>
    runDbDiff(
      resolveConfig({ database: { sql: { workflow } } }, root),
      parseCommandArgs(dbDiffCommand, argv),
      url,
      harness.deps,
    );

  it("runs the Supabase CLI from $SUPABASE_BIN through the command tree", async () => {
    const bin = join(root, "fake-supabase");

    await writeFile(
      bin,
      '#!/bin/sh\necho "$@" > "$(dirname "$0")/args"\necho "Created a migration"\n',
    );
    await chmod(bin, 0o755);

    const result = await run(["db", "diff", "-f", "add", "--cwd", root], {
      env: { SUPABASE_BIN: bin },
      io: { stdout: () => {}, stderr: () => {} },
    });

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("Created a migration");
    expect(await readFile(join(root, "args"), "utf-8")).toBe(
      "db schema declarative sync --no-apply --strict-coverage -f add\n",
    );
  });

  it("runs the Supabase CLI's sync when it can start a shadow database", async () => {
    const harness = deps({
      code: 0,
      stdout: "Created supabase/migrations/1_add.sql",
    });

    const result = await diff(["-f", "add"], harness, "pg-delta", remote);

    expect(harness.calls).toEqual([
      [
        "db",
        "schema",
        "declarative",
        "sync",
        "--no-apply",
        "--strict-coverage",
        "-f",
        "add",
      ],
    ]);
    expect(harness.inStack).toHaveLength(0);
    expect(result.output).toBe("Created supabase/migrations/1_add.sql");
  });

  it("writes nothing while pg-delta cannot manage an object, and says how to relax it", async () => {
    const harness = deps({ code: 1, stderr: SHADOW }, "", {
      blocking: [
        {
          code: "unmodeled_kind",
          severity: "warning",
          message: "a cast pg-delta does not model",
        },
      ],
    });

    const result = await diff(["-f", "add"], harness, "migra");

    expect(result.code).toBe(1);
    expect(result.error).toContain("[unmodeled_kind]");
    expect(result.error).toContain("--no-strict-coverage");
    expect(harness.inStack[0]?.strictCoverage).toBe(true);
  });

  it("falls back to the running stack when the shadow database can't start", async () => {
    const harness = deps({ code: 1, stderr: SHADOW });
    const result = await diff(["-f", "add"], harness, "migra");
    const path = "supabase/migrations/20261021080000_add.sql";

    expect(harness.inStack[0]?.files).toEqual(["supabase/schemas/a.sql"]);
    expect(harness.lines[0]).toMatch(/could not start its shadow database/);
    expect(result.data).toMatchObject({
      engine: "in-stack",
      fellBack: true,
      file: path,
    });
    expect(await readFile(join(root, path), "utf-8")).toBe(
      `${MIGRATION_HEADER}\ncreate table a ();\n`,
    );
  });

  it("reports other CLI failures instead of falling back", async () => {
    const harness = deps({
      code: 1,
      stderr: 'ERROR: syntax error at or near "tabel"',
    });

    const result = await diff(["-f", "add"], harness, "pg-delta", remote);

    expect(result.code).toBe(1);
    expect(result.errorCode).toBe("supabase_cli_failed");
    expect(harness.inStack).toHaveLength(0);
  });

  it("prints the sync of a remote pg-delta project with --exit-code", async () => {
    // The sync exits 2 when it printed a diff.
    const harness = deps({ code: 2, stdout: "create table a ();\n" });
    const result = await diff([], harness, "pg-delta", remote);

    expect(harness.calls).toEqual([
      [
        "db",
        "schema",
        "declarative",
        "sync",
        "--no-apply",
        "--strict-coverage",
        "--exit-code",
      ],
    ]);
    expect(result).toMatchObject({ code: 0, output: "create table a ();" });
    expect(await diff([], deps({ code: 0 }), "pg-delta", remote)).toMatchObject(
      { code: 0, output: "No schema changes." },
    );
  });

  it("names the version when the CLI is too old for --exit-code", async () => {
    const failing = (version: string): ReturnType<typeof deps> => {
      const harness = deps({ code: 1 });

      return {
        ...harness,
        deps: {
          ...harness.deps,
          supabase: (args) =>
            Promise.resolve(
              args[0] === "--version"
                ? { code: 0, stdout: version, stderr: "" }
                : { code: 1, stdout: "", stderr: "unknown flag: --exit-code" },
            ),
        },
      };
    };

    await expect(
      diff([], failing("3.5.0"), "pg-delta", remote),
    ).rejects.toMatchObject({
      code: "supabase_cli_too_old",
      message: expect.stringContaining("3.6.0"),
    });
    expect(await diff([], failing("3.6.0"), "pg-delta", remote)).toMatchObject({
      code: 1,
      errorCode: "supabase_cli_failed",
    });
  });

  it("plans a local pg-delta project with the library, not the Supabase CLI", async () => {
    const harness = deps({ code: 0 });
    const result = await diff([], harness);

    expect(harness.calls).toHaveLength(0);
    expect(harness.inStack[0]?.allowDataLoss).toBe(false);
    expect(result.output).toBe("create table a ();");
    expect(result.data).toMatchObject({ engine: "in-stack", fellBack: false });
  });

  it("plans with the plan cache, and without it under --no-cache", async () => {
    const cached = deps({ code: 0 }, "create table a ();", { cache: "hit" });
    const result = await diff([], cached);

    expect(cached.inStack[0]?.planCache?.tools).toMatch(/^pg-delta@/u);
    expect(result.data).toMatchObject({ cache: "hit" });
    expect(cached.lines).toContain(
      "The schema files and the stack are unchanged since the last plan, so db diff used it again (--no-cache plans anew).",
    );

    const fresh = deps({ code: 0 });

    // What run() does for --no-cache before the command starts.
    setCacheEnabled(false);

    try {
      await diff(["--no-cache"], fresh);
    } finally {
      setCacheEnabled(true);
    }

    expect(fresh.inStack[0]?.planCache).toBeUndefined();
  });

  it("passes sql.assumed to the plan, and nothing without it", async () => {
    const harness = deps({ code: 0 });
    const assumed = { schemas: ["stripe"], queues: ["stripe_*"] };

    await runDbDiff(
      resolveConfig(
        { database: { sql: { workflow: "pg-delta", assumed } } },
        root,
      ),
      parseCommandArgs(dbDiffCommand, []),
      env,
      harness.deps,
    );
    await diff([], harness);

    expect(harness.inStack[0]?.assumed).toStrictEqual(assumed);
    expect(harness.inStack[1]).not.toHaveProperty("assumed");
  });

  it("tells you which _custom/ files no migration delivers", async () => {
    const harness = deps({ code: 0 }, "create table a ();", {
      custom: [
        { path: "_custom/casts.sql", status: "undelivered" },
        {
          path: "_custom/ops.sql",
          status: "dangling",
          migration: "../../migrations/9_gone.sql",
        },
      ],
    });

    const result = await diff([], harness);

    expect(result.output).toBe("create table a ();");
    expect(harness.lines.join("\n")).toContain(
      "_custom/casts.sql has no `-- pgdelta-migration:` line",
    );
    expect(harness.lines.join("\n")).toContain(
      "_custom/ops.sql names ../../migrations/9_gone.sql, which does not exist",
    );
    expect(result.data).toMatchObject({
      custom: [{ path: "_custom/casts.sql" }, { path: "_custom/ops.sql" }],
    });
  });

  it("passes the renames recorded in the migrations to the plan", async () => {
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/migrations/20260101000000_init.sql"),
      "-- bsb: rename old -> fresh\nalter table old rename to fresh;\n",
    );

    const harness = deps({ code: 0 });

    await diff([], harness);

    expect(harness.inStack[0]?.hints).toEqual([{ from: "old", to: "fresh" }]);
  });

  it("stops on data loss and writes nothing, then writes with --allow-data-loss", async () => {
    const gate = gatePlan({
      actions: [
        { sql: "drop table b;", verb: "drop", dataLoss: "destructive" },
      ],
      renameCandidates: [],
      deltas: [],
    });

    const blocked = deps({ code: 0 }, "", { gate, issues: gate.issues });
    const result = await diff(["-f", "drop"], blocked);

    expect(result.code).toBe(1);
    expect(result.errorCode).toBe("check_failed");
    expect(result.error).toContain("drop table b;");
    expect(result.error).toContain("--allow-data-loss");

    const allowed = deps({ code: 0 }, "drop table b;");
    const written = await diff(["--allow-data-loss"], allowed);

    expect(allowed.inStack[0]?.allowDataLoss).toBe(true);
    expect(written.code).toBe(0);
  });

  const widening = gatePlan({
    actions: [],
    renameCandidates: [],
    deltas: [
      {
        verb: "set",
        id: { kind: "table", schema: "public", name: "b" } as PlanIdLike,
        attr: "rowSecurity",
        from: true,
        to: false,
      },
    ],
  });

  it("stops on access widening, which --allow-data-loss does not cover", async () => {
    const blocked = deps({ code: 0 }, "", {
      gate: widening,
      issues: widening.issues,
    });

    const result = await diff(["--allow-data-loss"], blocked);

    expect(blocked.inStack[0]?.allowAccessWidening).toBe(false);
    expect(result).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(result.error).toContain(
      "row level security is turned off on public.b",
    );
    expect(result.error).toContain("--allow-access-widening");
    expect(result.error).not.toContain("--allow-data-loss");

    const allowed = deps({ code: 0 }, "select 1;");
    await diff(["--allow-access-widening"], allowed);

    expect(allowed.inStack[0]).toMatchObject({
      allowAccessWidening: true,
      allowDataLoss: false,
    });
  });

  it("refuses what the policy forbids, whatever the flags say", async () => {
    const gate = gatePlan({
      actions: [
        { sql: "drop table b;", verb: "drop", dataLoss: "destructive" },
      ],
      renameCandidates: [],
      deltas: [
        {
          verb: "set",
          id: { kind: "table", schema: "public", name: "c" } as PlanIdLike,
          attr: "rowSecurity",
          from: true,
          to: false,
        },
      ],
    });

    const blocked = deps({ code: 0 }, "", {
      gate,
      issues: gate.issues,
      policy: {
        ...UNRECORDED_POLICY,
        recorded: true,
        dataLoss: "forbidden",
        accessWidening: "forbidden",
      },
    });

    const refused = diff(
      ["--allow-data-loss", "--allow-access-widening", "-f", "x"],
      blocked,
    );

    await expect(refused).rejects.toMatchObject({
      code: "policy_forbids",
      problem: {
        issues: [
          "drop table b;",
          "row level security is turned off on public.c",
        ],
      },
    });
    await expect(refused).rejects.toThrow("-- bsb: rename old -> new");
    expect(await readdir(join(root, "supabase"))).not.toContain("migrations");
  });

  it("obeys the policy of the database --policy-url-stdin names", async () => {
    const production = {
      ...UNRECORDED_POLICY,
      recorded: true,
      dataLoss: "forbidden" as const,
    };

    const harness = deps({ code: 0 }, "select 1;");
    const read: string[] = [];

    await runDbDiff(
      resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, root),
      parseCommandArgs(dbDiffCommand, []),
      env,
      {
        ...harness.deps,
        readPolicy: (url) => {
          read.push(url);

          return Promise.resolve(production);
        },
      },
      remote.DATABASE_URL,
    );

    expect(read).toEqual([remote.DATABASE_URL]);
    expect(harness.inStack[0]?.policy).toEqual(production);
  });

  it("refuses the Supabase CLI's diff when the policy forbids what it can't name", async () => {
    const withRow = (
      policy: Partial<DatabasePolicy>,
    ): ReturnType<typeof deps> => {
      const harness = deps({ code: 0, stdout: "" });

      return {
        ...harness,
        deps: {
          ...harness.deps,
          readPolicy: () =>
            Promise.resolve({
              ...UNRECORDED_POLICY,
              recorded: true,
              ...policy,
            }),
        },
      };
    };

    const loss = withRow({ dataLoss: "forbidden" });

    await expect(diff([], loss, "migra", remote)).rejects.toMatchObject({
      code: "policy_forbids",
    });

    const direct = withRow({ change: ["reconcile"] });

    await expect(diff([], direct, "migra", remote)).rejects.toThrow(
      "db diff was refused",
    );
    expect([...loss.calls, ...direct.calls]).toEqual([]);

    await expect(diff([], withRow({}), "migra", remote)).resolves.toMatchObject(
      { code: 0 },
    );
  });

  it("refuses the statements the in-stack shadow invents, then writes with --allow-platform-statements", async () => {
    const platform = [
      ...["anon", "authenticated", "service_role", "postgres"].map((role) => ({
        kind: "default grant" as const,
        sql: `REVOKE ALL ON TABLE "public"."a" FROM "${role}";`,
      })),
      {
        kind: "default privileges" as const,
        sql: 'ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" REVOKE ALL ON TABLES FROM "anon";',
      },
      { kind: "extension" as const, sql: 'DROP EXTENSION "uuid-ossp";' },
    ];

    const refused = deps({ code: 0 }, "", {
      platform,
      platformBlocked: true,
      diagnostics: [
        {
          code: "unmanaged_member_acl",
          severity: "warning",
          message:
            "left unmanaged: a co-located shadow does not replay the target's default privileges",
        } as never,
      ],
    });

    const result = await diff(["-f", "clean"], refused);

    expect(result.code).toBe(1);
    expect(result.errorCode).toBe("check_failed");
    expect(result.error).toContain("1 default privilege change(s):");
    expect(result.error).toContain(
      "4 grant(s) or revoke(s) on objects that get default grants:",
    );
    expect(result.error).toContain("    and 1 more");
    expect(result.error).toContain('DROP EXTENSION "uuid-ossp";');
    expect(result.error).toContain("does not start from the baseline");
    expect(result.error).toContain(
      "pg-delta: left unmanaged: a co-located shadow",
    );
    expect(result.error).toContain("supabase db schema declarative sync");
    expect(result.error).toContain("--allow-platform-statements");
    expect(refused.inStack[0]?.allowPlatformStatements).toBe(false);
    await expect(readdir(join(root, "supabase/migrations"))).rejects.toThrow(
      "ENOENT",
    );

    const allowed = deps({ code: 0 }, 'DROP EXTENSION "uuid-ossp";', {
      platform,
    });

    const written = await diff(
      ["--allow-platform-statements", "-f", "drop_uuid"],
      allowed,
    );

    expect(allowed.inStack[0]?.allowPlatformStatements).toBe(true);
    expect(written.code).toBe(0);
  });

  it("fails when --prove could not clone the stack, and writes with --allow-unproven", async () => {
    const reason =
      "the stack could not be cloned: `create database ... template` needs the stack's database to have no other session, and pg_cron scheduler as supabase_admin, a superuser stayed connected";

    const proof = { status: "skipped", reason } as const;
    const refused = deps({ code: 0 }, "create table a ();", { proof });
    const result = await diff(["--prove", "-f", "a"], refused);

    expect(result.code).toBe(1);
    expect(result.errorCode).toBe("check_failed");
    expect(result.error).toContain("pg_cron scheduler as supabase_admin");
    expect(result.error).toContain("--allow-unproven");

    const allowed = deps({ code: 0 }, "create table a ();", { proof });
    const written = await diff(["--prove", "--allow-unproven"], allowed);

    expect(written.code).toBe(0);
    expect(allowed.lines.join("\n")).toContain("The plan was not proved");
  });

  it("logs the plan's rename questions", async () => {
    const gate = gatePlan({
      actions: [],
      renameCandidates: [
        {
          kind: "table",
          from: "table:public.old",
          to: "table:public.fresh",
          status: "unambiguous",
        },
      ],
      deltas: [],
    });

    const harness = deps({ code: 0 }, "create table a ();", {
      gate,
      issues: gate.issues,
    });

    await diff([], harness);

    expect(harness.lines.join("\n")).toContain("Is table:public.old renamed");
  });

  it("prints the migra diff with the Supabase CLI", async () => {
    const harness = deps({ code: 0, stdout: "create table a ();\n" });
    const result = await diff([], harness, "migra");

    expect(harness.calls).toEqual([["db", "diff"]]);
    expect(result.output).toBe("create table a ();");
  });

  it("writes a named migra diff and says so when it prints nothing", async () => {
    const harness = deps({ code: 0 });
    const result = await diff(["-f", "add"], harness, "migra");

    expect(harness.calls).toEqual([["db", "diff", "-f", "add"]]);
    expect(result.output).toBe("No schema changes.");
  });

  it("names the pg-delta-only feature and the config lines under migra", async () => {
    await expect(
      diff(["--in-stack"], deps({ code: 0 }, ""), "migra"),
    ).rejects.toMatchObject({
      code: "usage",
      message: expect.stringContaining("experimental.pgdelta.enabled = true"),
    });
  });

  it("says so when nothing changed", async () => {
    const result = await diff(["--in-stack"], deps({ code: 0 }, ""));

    expect(result.output).toBe("No schema changes.");
  });

  it("falls back to the library with the default dependencies", async () => {
    const bin = join(root, "fake-supabase");

    await writeFile(bin, `#!/bin/sh\necho "${SHADOW}" >&2\nexit 1\n`);
    await chmod(bin, 0o755);

    const result = await run(["db", "diff", "--cwd", root], {
      env: { SUPABASE_BIN: bin },
      io: { stdout: () => {}, stderr: () => {} },
    });

    expect(result.code).not.toBe(0);
  });

  it("uses the Supabase CLI when no database URL resolves, and fails for --in-stack", async () => {
    const harness = deps({ code: 0, stdout: "synced" });
    const none = { SUPABASE_BIN: "x" };

    const config = resolveConfig(
      { database: { sql: { workflow: "pg-delta" } } },
      root,
    );

    const ok = await runDbDiff(
      config,
      parseCommandArgs(dbDiffCommand, ["-f", "add"]),
      none,
      harness.deps,
    );

    expect(ok.output).toBe("synced");
    await expect(
      runDbDiff(
        config,
        parseCommandArgs(dbDiffCommand, ["--in-stack"]),
        none,
        harness.deps,
      ),
    ).rejects.toThrow(/No database to connect to/);
  });

  it("rejects the migrations workflow, a bad name and a remote database", async () => {
    await expect(diff([], deps({ code: 0 }), "migrations")).rejects.toThrow(
      /writes migrations directly/,
    );
    await expect(diff(["-f", "../x"], deps({ code: 0 }))).rejects.toThrow(
      /must be letters/,
    );
    await expect(
      diff(["--in-stack"], deps({ code: 0 }), "pg-delta", remote),
    ).rejects.toThrow(/works on a local stack/);
  });

  it("rejects proof and safety guard flags before delegating to the CLI fallback", async () => {
    await expect(diff(["--prove"], deps({ code: 0 }), "migra")).rejects.toThrow(
      /cannot enforce --prove/,
    );

    await expect(
      diff(["--allow-data-loss"], deps({ code: 0 }), "migra"),
    ).rejects.toThrow(/cannot enforce --allow-data-loss/);
  });

  it("reserves strictly ordered collision-free migration versions and refuses overwrites", async () => {
    const fixed = new Date("2026-10-21T08:09:10Z");

    const planned = reserveMigrationPaths(
      root,
      "supabase",
      "add_enum",
      [
        {
          suffix: "_1",
          contents: "ALTER TYPE public.status ADD VALUE 'archived';\n",
          transactional: true,
          actionCount: 1,
        },
        {
          suffix: "_2",
          contents:
            "ALTER TABLE public.items ALTER COLUMN status SET DEFAULT 'archived';\n",
          transactional: true,
          actionCount: 1,
        },
      ],
      ["supabase/migrations/20261021080910_prev.sql"],
      fixed,
    );

    expect(planned.map((p) => p.path)).toEqual([
      join(root, "supabase/migrations/20261021080911_add_enum_1.sql"),
      join(root, "supabase/migrations/20261021080912_add_enum_2.sql"),
    ]);

    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/migrations/20261021080911_add_enum_1.sql"),
      "-- existing\n",
    );

    expect(() =>
      reserveMigrationPaths(
        root,
        "supabase",
        "add_enum",
        [
          {
            suffix: "_1",
            contents: "SELECT 1;\n",
            transactional: true,
            actionCount: 1,
          },
        ],
        ["supabase/migrations/20261021080910_prev.sql"],
        fixed,
      ),
    ).toThrow(/Refusing to overwrite/);
  });

  it("reports DML, runner segments, platform blocks, proof states, custom warnings, ambiguous hints, and multi-file writes", async () => {
    const dml = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        schemaDml: [
          { file: "supabase/schemas/a.sql", stmt: "insert into a values (1);" },
        ],
      }),
    );

    expect(dml).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(dml.error).toContain("DML statements");

    const seg = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        segmentProblems: ["empty statement between semicolons"],
      }),
    );

    expect(seg).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(seg.error).toContain("Supabase runner");

    const plat = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        platformBlocked: true,
        platform: [
          {
            kind: "extension",
            sql: "create extension if not exists pg_stat_statements;",
          },
        ],
        diagnostics: [
          {
            code: "unmanaged_member_acl",
            severity: "warning",
            message: "unmanaged grant on extension",
          },
        ],
      }),
    );

    expect(plat).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(plat.error).toContain("in-stack shadow invents");
    expect(plat.error).toContain("unmanaged grant on extension");

    const proofSkipped = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        proof: { status: "skipped", reason: "no clone" },
      }),
    );

    expect(proofSkipped).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(proofSkipped.error).toContain("--allow-unproven");

    const proofAllowed = deps({ code: 0 }, "create table a ();", {
      proof: { status: "skipped", reason: "no clone" },
      custom: [
        { path: "supabase/schemas/_custom/a.sql", status: "undelivered" },
        {
          path: "supabase/schemas/_custom/b.sql",
          status: "dangling",
          migration: "20260101000000_missing.sql",
        },
      ],
    });

    expect(await diff(["--allow-unproven"], proofAllowed)).toMatchObject({
      code: 0,
    });
    expect(
      proofAllowed.lines.some((l) => l.includes("pgdelta-migration")),
    ).toBe(true);
    expect(
      proofAllowed.lines.some((l) => l.includes("20260101000000_missing.sql")),
    ).toBe(true);
    expect(proofAllowed.lines.some((l) => l.includes("no clone"))).toBe(true);

    const proofFailed = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        proof: { status: "failed", problems: ["replay error"] },
      }),
    );

    expect(proofFailed).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(proofFailed.error).toContain("replay error");

    const ambig = await diff(
      [],
      deps({ code: 0 }, "create table a ();", {
        gate: {
          accepted: [],
          questions: [],
          unresolved: [],
          ambiguousHints: [{ from: "old", to: "new" }],
          ordinaryDrops: [],
          destructive: [],
          widening: [],
          blocked: true,
          issues: [],
        },
      }),
    );

    expect(ambig).toMatchObject({ code: 1, errorCode: "check_failed" });
    expect(ambig.error).toContain("Ambiguous rename hint");

    const empty = await diff([], deps({ code: 0 }, ""));

    expect(empty).toMatchObject({ code: 0, output: "No schema changes." });

    const multi = await diff(
      ["-f", "multi"],
      deps({ code: 0 }, "select 1;\n", {
        files: [
          {
            suffix: "_1",
            contents: "select 1;\n",
            transactional: true,
            actionCount: 1,
          },
          {
            suffix: "_2",
            contents: "select 2;\n",
            transactional: false,
            actionCount: 1,
          },
        ],
      }),
    );

    expect(multi.code).toBe(0);
    expect(multi.output).toContain("Wrote 2 migration files");

    const missingFile = await run([
      "db",
      "query",
      "missing.sql",
      "--cwd",
      root,
    ]);

    expect(missingFile.code).toBe(1);
    expect(missingFile.stderr).toContain("missing.sql");
  });

  it("emits matching text and JSON routine diagnostics on fresh and cached plans", async () => {
    const sharedWarnings = [
      {
        code: "invalid_routine_body",
        severity: "warning" as const,
        message: "column nope does not exist",
        file: "supabase/schemas/fn.sql",
        line: 9,
        routineState: "invalid" as const,
      },
      {
        code: "routine_body_not_validated",
        severity: "warning" as const,
        message: "could not validate dynamic sql",
        file: "supabase/schemas/fn2.sql",
        line: 3,
        routineState: "unvalidated" as const,
      },
    ];

    const sharedDiagnostics = sharedWarnings.map((warning) => ({
      code: warning.code,
      severity: warning.severity,
      message: warning.message,
      context: { file: warning.file, line: warning.line },
    }));

    const freshHarness = deps(
      { code: 0 },
      "create table public.ok (id int);\n",
      {
        cache: "miss",
        warnings: sharedWarnings,
        diagnostics: sharedDiagnostics,
      },
    );

    const fresh = await diff([], freshHarness);

    const cachedHarness = deps(
      { code: 0 },
      "create table public.ok (id int);\n",
      {
        cache: "hit",
        warnings: sharedWarnings,
        diagnostics: sharedDiagnostics,
      },
    );

    const cached = await diff([], cachedHarness);

    expect(fresh.code).toBe(0);
    expect(cached.code).toBe(0);
    expect(freshHarness.lines).toEqual([
      "[invalid_routine_body (invalid)] supabase/schemas/fn.sql:9: column nope does not exist",
      "[routine_body_not_validated (unvalidated)] supabase/schemas/fn2.sql:3: could not validate dynamic sql",
    ]);
    expect(cachedHarness.lines.filter((line) => line.startsWith("["))).toEqual(
      freshHarness.lines,
    );
    expect((cached.data as { warnings: unknown }).warnings).toEqual(
      (fresh.data as { warnings: unknown }).warnings,
    );
    expect((cached.data as { diagnostics: unknown }).diagnostics).toEqual(
      (fresh.data as { diagnostics: unknown }).diagnostics,
    );
  });

  it("rolls back the first migration segment when a second segment collides with a concurrent writer", async () => {
    const migrationsDir = join(root, "supabase/migrations");
    await mkdir(migrationsDir, { recursive: true });
    const priorPath = join(migrationsDir, "20261021075959_prior.sql");
    await writeFile(priorPath, "-- prior migration\nselect 0;\n");

    const segment1Path = join(migrationsDir, "20261021080000_race_1.sql");

    const segment2Path = join(migrationsDir, "20261021080001_race_2.sql");

    const concurrentContents = "-- written by concurrent process\nselect 99;\n";

    let segment1ExistedDuringWrite = false;

    const harness = deps({ code: 0 }, "select 1;\n\nselect 2;\n", {
      files: [
        {
          suffix: "_1",
          contents: "select 1;\n",
          transactional: true,
          actionCount: 1,
        },
        {
          suffix: "_2",
          contents: "select 2;\n",
          transactional: false,
          actionCount: 1,
        },
      ],
    });

    const racingDeps: DbDiffDeps = {
      ...harness.deps,
      beforeWriteMigration: async (path) => {
        if (path === segment2Path) {
          segment1ExistedDuringWrite =
            (await readFile(segment1Path, "utf-8").catch(() => undefined)) !==
            undefined;
          await writeFile(segment2Path, concurrentContents);
        }
      },
    };

    await expect(
      runDbDiff(
        resolveConfig({ database: { sql: { workflow: "pg-delta" } } }, root),
        parseCommandArgs(dbDiffCommand, ["-f", "race"]),
        env,
        racingDeps,
      ),
    ).rejects.toMatchObject({
      code: "check_failed",
      message: expect.stringContaining("20261021080001_race_2.sql"),
    });

    expect(segment1ExistedDuringWrite).toBe(true);
    // Segment 1 was rolled back cleanly.
    await expect(readFile(segment1Path, "utf-8")).rejects.toThrow(/ENOENT/);
    // Concurrent writer's segment 2 survives intact.
    expect(await readFile(segment2Path, "utf-8")).toBe(concurrentContents);
    // Prior migration survives intact.
    expect(await readFile(priorPath, "utf-8")).toBe(
      "-- prior migration\nselect 0;\n",
    );
  });
});

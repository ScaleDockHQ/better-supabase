import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

import { blockOperations } from "../../src/operations/blocks.ts";
import { runOperation } from "../../src/operations/operation.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

/**
 * Options that add functions the goldens leave out. Those functions are
 * rendered here, with `outbox` so that they record their events.
 */
const OPTIONS: Readonly<Record<string, Readonly<Record<string, unknown>>>> = {
  assets: { holds: true },
};

function sqlOf(block: string): string {
  const golden = readFileSync(
    new URL(`../sql/__golden__/${block}.sql`, import.meta.url),
    "utf-8",
  );

  const options = OPTIONS[block];

  if (options === undefined) {
    return golden;
  }

  const rendered = renderBlocks(["outbox", block], {
    modules: { [block]: { options } },
  });

  return [golden, ...rendered.map((file) => file.contents)].join("\n");
}

/**
 * Functions without a grant of their own. They run where the app exposes the
 * blocks' schema, but `blocks.<name>.api` renders no wrapper for them.
 */
const WITHOUT_GRANT: ReadonlySet<string> = new Set([
  "decide_coverage",
  "redecide_coverage",
  "change_subscription_quantity",
]);

/** Raised for every read-only session, so no operation declares it. */
const SHARED_HINT = "ACTOR_READ_ONLY";

interface SqlFunction {
  /** The argument names of each rendering. */
  readonly args: readonly (readonly string[])[];
  readonly granted: boolean;
  readonly permissions: ReadonlySet<string>;
  readonly events: ReadonlySet<string>;
  readonly hints: ReadonlySet<string>;
  readonly calls: ReadonlySet<string>;
}

const CREATE = 'create or replace function "better_supabase"."';

const matches = (text: string, pattern: RegExp): Set<string> =>
  new Set([...text.matchAll(pattern)].map((match) => match[1] ?? ""));

/** The names in an argument list, whose defaults may hold commas. */
function argumentNames(list: string): string[] {
  return list
    .replaceAll(/'[^']*'|\([^()]*\)/gu, "")
    .split(",")
    .map((arg) => arg.trim().split(/\s+/u)[0] ?? "")
    .filter((name) => name !== "");
}

/** The functions of a block, each with all of its renderings. */
function functionsOf(block: string): ReadonlyMap<string, SqlFunction> {
  const sql = sqlOf(block);

  const granted = matches(
    sql,
    /^grant execute on function "better_supabase"\."(\w+)"\(.*\) to authenticated\b/gmu,
  );

  const renderings = new Map<string, string[]>();

  for (const part of sql.split(CREATE).slice(1)) {
    const name = part.slice(0, part.indexOf('"'));
    renderings.set(name, [...(renderings.get(name) ?? []), part]);
  }

  return new Map(
    [...renderings].map(([name, parts]) => {
      const bodies = parts
        .map((part) => part.slice(0, part.search(/\n\$\w*\$;/u)))
        .join("\n");

      return [
        name,
        {
          args: parts.map((part) =>
            argumentNames(
              part.slice(part.indexOf("(") + 1, part.search(/\)\s*returns/u)),
            ),
          ),
          granted: granted.has(name),
          permissions: matches(
            bodies,
            /\bcan\('tenant', [^']+, '([a-z_.]+)'\)/gu,
          ),
          events: matches(bodies, /\bemit_event\('([^']+)'/gu),
          hints: matches(bodies, /\bhint = '([A-Z_]+)'/gu),
          calls: matches(bodies, /"better_supabase"\."(\w+)"\(/gu),
        },
      ];
    }),
  );
}

const CASES = Object.keys(SQL_MODULES).flatMap((block) =>
  blockOperations({ blocks: { [block]: {} } }).map(
    (operation) => [operation.name, block, operation] as const,
  ),
);

const cache = new Map<string, ReadonlyMap<string, SqlFunction>>();

function sqlFunction(
  block: string,
  name: string,
): {
  readonly own: SqlFunction;
  /** The function and the ones it calls, for wrappers. */
  readonly reach: readonly SqlFunction[];
} {
  const functions = cache.get(block) ?? functionsOf(block);
  cache.set(block, functions);

  const own = functions.get(name);

  if (own === undefined) {
    throw new Error(`the ${block} SQL has no function ${name}`);
  }

  return {
    own,
    reach: [
      own,
      ...[...own.calls].flatMap((called) => functions.get(called) ?? []),
    ],
  };
}

/** Runs the operation against a recording client and returns the RPC call. */
async function callOf(
  operation: (typeof CASES)[number][2],
): Promise<{ readonly fn: string; readonly args: readonly string[] }> {
  const rpc = vi.fn().mockResolvedValue({ data: null, error: null });

  const result = await runOperation(
    operation,
    {},
    { db: { rpc }, idempotencyKey: "k1", expectedVersion: "2026-01-01" },
  );

  expect(result.ok).toBe(true);

  // SAFETY: the recording client is called with the function name and arguments.
  const [fn, args] = rpc.mock.calls[0] as [string, Record<string, unknown>];

  return { fn, args: Object.keys(args).toSorted() };
}

const union = (
  functions: readonly SqlFunction[],
  key: "permissions" | "events" | "hints",
): string[] => functions.flatMap((each) => [...each[key]]);

describe("block operations and their SQL functions", () => {
  it("covers every block with operations", () => {
    expect(new Set(CASES.map(([, block]) => block)).size).toBeGreaterThan(6);
  });

  it.each(CASES)(
    "%s calls a function signed-in users may run",
    async (_name, block, operation) => {
      const { fn } = await callOf(operation);

      expect(sqlFunction(block, fn).own.granted).toBe(!WITHOUT_GRANT.has(fn));
    },
  );

  it.each(CASES)(
    "%s sends the key and version only to a function that takes them",
    async (_name, block, operation) => {
      const { fn, args } = await callOf(operation);

      for (const accepted of sqlFunction(block, fn).own.args) {
        expect(args).toEqual(
          ["expected_version", "idempotency_key"].filter((arg) =>
            accepted.includes(arg),
          ),
        );
        expect(operation.expectedVersion === true).toBe(
          accepted.includes("expected_version"),
        );
      }
    },
  );

  it.each(CASES)(
    "%s names a permission its function checks",
    async (_name, block, operation) => {
      const { reach } = sqlFunction(block, (await callOf(operation)).fn);

      expect(union(reach, "permissions")).toContain(operation.permission);
      expect(operation.permission).not.toMatch(/\.read$/u);
    },
  );

  it.each(CASES)(
    "%s declares the events its function records",
    async (_name, block, operation) => {
      const { own, reach } = sqlFunction(block, (await callOf(operation)).fn);

      expect(union(reach, "events")).toEqual(
        expect.arrayContaining([...(operation.emits ?? [])]),
      );
      expect(operation.emits).toEqual(expect.arrayContaining([...own.events]));
    },
  );

  it.each(CASES)(
    "%s declares the errors its function raises",
    async (_name, block, operation) => {
      const { own, reach } = sqlFunction(block, (await callOf(operation)).fn);

      expect(union(reach, "hints")).toEqual(
        expect.arrayContaining([...(operation.errors ?? [])]),
      );
      expect(operation.errors ?? []).toEqual(
        expect.arrayContaining(
          [...own.hints].filter((hint) => hint !== SHARED_HINT),
        ),
      );
    },
  );
});

import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

import type { IdempotencyClaims } from "../../src/core/idempotent-write.ts";

import { invoicesEvents } from "../../src/blocks/invoices/events.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { AsyncResult } from "../../src/core/result.ts";
import {
  blockOperations,
  invoicesOperations,
} from "../../src/operations/blocks.ts";
import { runOperation } from "../../src/operations/operation.ts";
import { listOperations } from "../../src/sql/listings.ts";

/** Each operation's function, the arguments it can't do without, and its key. */
const EXPECTED = {
  "invoices.issue": ["issue_invoice", ["invoice", "issued_on"], "write"],
  "invoices.record_payment": [
    "record_invoice_payment",
    ["invoice", "amount", "currency", "paid_at", "method", "reference"],
    "write",
  ],
  "invoices.reverse_payment": [
    "reverse_invoice_payment",
    ["payment"],
    "manage",
  ],
  "invoices.credit": ["credit_invoice", ["invoice", "lines", "note"], "write"],
  "invoices.void": ["void_invoice", ["invoice", "reason"], "manage"],
  "invoices.write_off": ["write_off_invoice", ["invoice"], "manage"],
} as const;

const HUMAN_ONLY = ["invoices.void", "invoices.write_off"];

const golden = readFileSync(
  new URL("../sql/__golden__/invoices.sql", import.meta.url),
  "utf-8",
);

/** Every rendering of a function: its arguments and its text up to the grant. */
function renderings(fn: string): { args: string; text: string }[] {
  return golden
    .split(`create or replace function "better_supabase"."${fn}"(`)
    .slice(1)
    .map((rest) => ({
      args: rest.slice(0, rest.indexOf(")\nreturns")),
      text: rest.slice(0, rest.indexOf("\ngrant execute")),
    }));
}

const operations = invoicesOperations();

const find = (name: string): (typeof operations)[number] => {
  const found = operations.find((operation) => operation.name === name);

  if (found === undefined) {
    throw new Error(`no operation ${name}`);
  }

  return found;
};

function memoryClaims(): IdempotencyClaims {
  const stored = new Map<string, unknown>();

  return {
    begin: ({ key }: { key: string }) =>
      AsyncResult.ok(
        stored.has(key)
          ? {
              state: "replay" as const,
              status: 200,
              body: stored.get(key),
              holder: undefined,
            }
          : {
              state: "started" as const,
              status: null,
              body: null,
              holder: "h1",
            },
      ),
    complete: ({ key, body }: { key: string; body: unknown }) => {
      stored.set(key, body);

      return AsyncResult.ok(true);
    },
    release: () => AsyncResult.ok(true),
  };
}

describe("invoicesOperations", () => {
  it.each([
    ["a list of names", { blocks: ["invoices"] }],
    ["a list of objects", { blocks: [{ block: "invoices" }] }],
  ])("are the operations of the block for %s", (_form, input) => {
    // SAFETY: each case is a form of `blocks` the config accepts.
    const config = resolveConfig(input as never, "/app");

    expect(blockOperations(config).map(({ name }) => name)).toEqual(
      Object.keys(EXPECTED),
    );
  });

  it.each(Object.entries(EXPECTED))(
    "%s matches its SQL function",
    async (name, [fn, required, key]) => {
      const operation = find(name);
      const rpc = vi.fn().mockResolvedValue({ data: {}, error: null });
      const input = Object.fromEntries(required.map((arg) => [arg, "x"]));

      expect(operation.permission).toBe(`invoices.${key}`);
      expect((await runOperation(operation, input, { db: { rpc } })).ok).toBe(
        true,
      );
      expect(rpc).toHaveBeenCalledWith(fn, input);

      const rendered = renderings(fn);

      expect(rendered.length).toBeGreaterThan(0);

      const [first] = rendered;
      const args = first?.args.split(", ") ?? [];

      expect(
        args
          .filter((arg) => !arg.includes(" default "))
          .map((arg) => arg.split(" ")[0]),
      ).toEqual(required);
      expect(first?.args).not.toContain("idempotency_key");
      expect(first?.text).toContain(`'invoices.${key}'`);

      for (const hint of operation.errors ?? []) {
        expect(first?.text).toContain(`hint = '${hint}'`);
      }

      const withEvents = rendered.map(({ text }) => text).join("\n");

      for (const event of operation.emits ?? []) {
        expect(invoicesEvents.types).toContain(event);
        expect(withEvents).toContain(`emit_event('${event}'`);
      }
    },
  );

  it("declare the refusal of agents where the function is for people only", () => {
    expect(
      operations
        .filter(({ errors }) => errors?.includes("ACTOR_APPROVAL_FORBIDDEN"))
        .map(({ name }) => name),
    ).toEqual(HUMAN_ONLY);

    for (const [name, [fn]] of Object.entries(EXPECTED)) {
      expect(
        golden.includes(
          `-- @bsb-human-only\ncreate or replace function "better_supabase"."${fn}"(`,
        ),
      ).toBe(HUMAN_ONLY.includes(name));
    }
  });

  it("run once per idempotency key and keep the key out of the SQL call", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValue({ data: { id: "cn-1" }, error: null });

    const input = { invoice: "i-1", lines: null, note: null };

    const context = {
      db: { rpc },
      idempotencyKey: "k1",
      callerId: "u1",
      claims: memoryClaims(),
    };

    const first = await runOperation(find("invoices.credit"), input, context);
    const second = await runOperation(find("invoices.credit"), input, context);

    expect(first).toMatchObject({ ok: true, data: { data: { id: "cn-1" } } });
    expect(second).toMatchObject({
      ok: true,
      data: { data: { id: "cn-1" }, replayed: true },
    });
    expect(rpc).toHaveBeenCalledExactlyOnceWith("credit_invoice", input);
  });

  it("are listed with the key each one checks", () => {
    const keysOf = (blocks: unknown): Record<string, string | undefined> =>
      Object.fromEntries(
        // SAFETY: each call passes a form of `blocks` the config accepts.
        listOperations(resolveConfig({ blocks } as never, "/app")).map(
          ({ name, permission }) => [name, permission],
        ),
      );

    expect(keysOf(["invoices"])).toEqual(
      Object.fromEntries(
        Object.entries(EXPECTED).map(([name, [, , key]]) => [
          name,
          `invoices.${key}`,
        ]),
      ),
    );

    const renamed = keysOf([
      { block: "invoices", permissions: { write: "billing.write" } },
    ]);

    expect(renamed["invoices.issue"]).toBe("billing.write");
    expect(renamed["invoices.void"]).toBe("invoices.manage");
  });

  it("take permission overrides by operation name", () => {
    const [issue] = invoicesOperations({
      permissions: { "invoices.issue": "billing.issue" },
    });

    expect(issue?.permission).toBe("billing.issue");
  });
});

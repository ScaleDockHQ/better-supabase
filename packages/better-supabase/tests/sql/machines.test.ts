import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { BlockMachine } from "../../src/sql/machines.ts";

import { checkMachine } from "../../src/sql/machines.ts";
import { resolveBlocks, SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const LETTER: BlockMachine = {
  entity: "letter",
  subject: "letters",
  table: "letters",
  states: ["draft", "sent"],
  initial: ["draft"],
  final: ["sent"],
  transitions: { send: { from: ["draft"], to: "sent" } },
};

/** The table of each status guard. */
const GUARDED = /create trigger \S+_guard"? after (?:update|insert) on (\S+)/g;

const problem = (machine: Partial<BlockMachine>) => (): void => {
  checkMachine("letters", { ...LETTER, ...machine });
};

describe("a declared machine", () => {
  it("accepts one that agrees with itself", () => {
    expect(problem({})).not.toThrow();
  });

  it.each<[string, Partial<BlockMachine>, RegExp]>([
    ["an unknown initial state", { initial: ["new"] }, /"new" is not a state/],
    ["an unknown final state", { final: ["gone"] }, /"gone" is not a state/],
    [
      "a move to an unknown state",
      { transitions: { send: { from: ["draft"], to: "gone" } } },
      /transitions\.send\.to: "gone" is not a state/,
    ],
    [
      "a move to the same state",
      { transitions: { send: { from: ["draft"], to: "draft" } } },
      /draft to draft is no move/,
    ],
    [
      "two names for one move",
      {
        transitions: {
          send: { from: ["draft"], to: "sent" },
          post: { from: ["draft"], to: "sent" },
        },
      },
      /draft to sent is both send and post/,
    ],
    [
      "a move out of a final state",
      { transitions: { recall: { from: ["sent"], to: "draft" } } },
      /"sent" is final, but recall leaves it/,
    ],
    [
      "an option on a state the move doesn't leave",
      {
        transitions: {
          send: { from: ["draft"], to: "sent", flagged: { sent: "resend" } },
        },
      },
      /transitions\.send\.flagged: "sent" is not in from/,
    ],
    [
      "a human-only move the state-machine block runs",
      {
        event: "state-machine",
        transitions: { send: { from: ["draft"], to: "sent", humanOnly: true } },
      },
      /state-machine has no human-only moves/,
    ],
  ])("refuses %s", (_name, machine, message) => {
    expect(problem(machine)).toThrow(message);
  });

  it("declares valid machines in every block", () => {
    for (const { name, machines = [] } of Object.values(SQL_MODULES)) {
      for (const machine of machines) {
        expect(() => {
          checkMachine(name, machine);
        }).not.toThrow();
      }
    }
  });

  it("guards no table that is not there", () => {
    const missing = Object.values(SQL_MODULES)
      .filter((module) => (module.machines ?? []).length > 0)
      .flatMap(({ name }) => {
        const sql = renderBlocks(
          resolveBlocks([name], {}).map((module) => module.name),
          {},
        )
          .map((file) => file.contents)
          .join("\n");

        return [...sql.matchAll(GUARDED)]
          .map((match) => match[1] ?? "")
          .filter(
            (table) =>
              !sql.includes(`create table ${table} `) &&
              !sql.includes(`create table if not exists ${table} `),
          )
          .map((table) => `${name}: ${table}`);
      });

    expect(missing).toEqual([]);
  });

  it("makes a flagged move only with its option", () => {
    const moves = (config: AnyBlocksConfig): string =>
      /v_move := [^;]*;/.exec(
        /function "better_supabase"\."guard_quote_status"[\s\S]*?\n\$\$;/.exec(
          renderBlocks(["quotes"], { modules: config })
            .map((file) => file.contents)
            .join("\n"),
        )?.[0] ?? "",
      )?.[0] ?? "";

    const on = moves({ quotes: { options: { workingCopy: true } } });

    expect(moves({})).toContain("'draft>sent'");
    expect(moves({})).not.toContain("'viewed>sent'");
    expect(on.replace(/^\s*when 'viewed>sent' then 'send'\n/m, "")).toBe(
      moves({}),
    );
    expect(on).not.toBe(moves({}));
  });

  it("keeps the order of an app's own machine, and the human-only moves", () => {
    const modules: AnyBlocksConfig = {
      "state-machine": {
        options: {
          machines: {
            invoice: {
              table: "better_supabase.invoices",
              column: "status",
              initial: "draft",
              transitions: { draft: ["issued"] },
            },
          },
        },
      },
    };

    const guard = (config: AnyBlocksConfig): string =>
      /function "better_supabase"\."guard_invoice_status"[\s\S]*?\n\$\$;/.exec(
        renderBlocks(["invoices", "state-machine"], { modules: config })
          .map((file) => file.contents)
          .join("\n"),
      )?.[0] ?? "";

    expect(guard({})).toContain("STATE_TRANSITION_INVALID");
    expect(guard({})).toContain("ACTOR_APPROVAL_FORBIDDEN");
    expect(guard(modules)).not.toContain("STATE_TRANSITION_INVALID");
    expect(guard(modules)).toContain("ACTOR_APPROVAL_FORBIDDEN");
  });
});

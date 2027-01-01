import { describe, expect, it } from "vitest";

import type { ConsentRequest } from "../../../src/cli/core/agent.ts";
import type { PgQueryable } from "../../../src/cli/db.ts";
import type { FakePolicyRow } from "../fixtures/fake-policy.ts";

import {
  dbPolicySetCommand,
  dbPolicyShowCommand,
  loosened,
  runPolicySet as runPolicySetUnchecked,
  runPolicyShow as runPolicyShowUnchecked,
} from "../../../src/cli/commands/policy.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { UNRECORDED_POLICY } from "../../../src/cli/database-policy.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";
import { fakeConnect } from "../fixtures/fake-connect.ts";
import { policyAnswer } from "../fixtures/fake-policy.ts";

const runPolicyShow = checkingData("db policy show", runPolicyShowUnchecked);

const runPolicySet = checkingData("db policy set", runPolicySetUnchecked);

const LOCAL = { DATABASE_URL: "postgresql://postgres@127.0.0.1:5432/postgres" };
const REMOTE = "postgresql://postgres:pw@db.example.com:5432/postgres";

const config = resolveConfig({}, "/tmp/policy");

/** A database that keeps the row `db policy set` writes. */
function fakeDb(
  options: {
    row?: FakePolicyRow;
    installed?: boolean;
    triggers?: number;
    refuse?: boolean;
  } = {},
): { client: PgQueryable; row: () => FakePolicyRow | undefined } {
  let { row } = options;
  const { installed = true, triggers = 0, refuse = false } = options;

  return {
    row: () => row,
    client: {
      query: <R>(text: string, values: unknown[] = []) => {
        const answer = (rows: readonly unknown[]): Promise<{ rows: R[] }> =>
          // SAFETY: each branch returns the row shape its query selects.
          Promise.resolve({ rows: rows as R[] });

        const policy = policyAnswer(
          text,
          installed ? { row: row ?? null } : {},
        );

        if (policy !== undefined) {
          return answer(policy);
        }

        if (text.startsWith("insert into better_supabase.database_policies")) {
          if (refuse) {
            return Promise.reject(new Error("permission denied"));
          }

          const [change, data_loss, access_widening] = values;
          row = { change, data_loss, access_widening };

          return answer([]);
        }

        return answer([{ installed, triggers }]);
      },
    },
  };
}

const show = (
  db: ReturnType<typeof fakeDb>,
): ReturnType<typeof runPolicyShow> =>
  runPolicyShow(config, parseCommandArgs(dbPolicyShowCommand, []), LOCAL, {
    open: fakeConnect(db.client).connect,
  });

function setPolicy(
  db: ReturnType<typeof fakeDb>,
  argv: string[],
  url?: string,
): { result: ReturnType<typeof runPolicySet>; asked: ConsentRequest[] } {
  const asked: ConsentRequest[] = [];

  return {
    asked,
    result: runPolicySet(
      config,
      parseCommandArgs(dbPolicySetCommand, argv),
      LOCAL,
      {
        open: fakeConnect(db.client).connect,
        requireConsent: (request) => {
          asked.push(request);
        },
      },
      url,
    ),
  };
}

describe("db policy show", () => {
  it("prints the defaults and how to record a policy without the table", async () => {
    const result = await show(fakeDb({ installed: false }));

    expect(result).toMatchObject({
      code: 0,
      data: { policy: UNRECORDED_POLICY, installed: false, enforced: false },
    });
    expect(result.output).toContain("nothing recorded, so the defaults hold");
    expect(result.output).toContain("better-supabase add database-policies");
  });

  it("prints the recorded policy and whether the database enforces it", async () => {
    const result = await show(
      fakeDb({
        row: { change: ["migrate"], data_loss: "forbidden" },
        triggers: 4,
      }),
    );

    expect(result.output).toMatchInlineSnapshot(`
      "Database policy of 127.0.0.1:5432 (set by postgres at 2026-10-21 08:00:00+00):
        change           migrate
        data loss        forbidden
        access widening  consent
        event triggers   on: forbidden changes from raw SQL are refused too"
    `);
    expect(result.data).toMatchObject({ installed: true, enforced: true });
  });
});

describe("db policy set", () => {
  it("records what the flags name and keeps the rest", async () => {
    const db = fakeDb({ row: { access_widening: "forbidden" } });

    const { result, asked } = setPolicy(db, [
      "--change",
      "migrate",
      "--data-loss",
      "forbidden",
    ]);

    expect(await result).toMatchObject({
      code: 0,
      data: { loosened: [], policy: { recorded: true } },
    });
    expect((await result).output).toContain("Raw SQL and other tools");
    expect(db.row()).toEqual({
      change: ["migrate"],
      data_loss: "forbidden",
      access_widening: "forbidden",
    });
    expect(asked).toEqual([]);
  });

  it("asks before it loosens a policy, also on a local database", async () => {
    const db = fakeDb({
      row: { change: ["migrate"], data_loss: "forbidden" },
      triggers: 4,
    });

    const { result, asked } = setPolicy(db, [
      "--change",
      "reconcile,migrate",
      "--data-loss",
      "consent",
      "--access-widening",
      "permitted",
    ]);

    expect((await result).output).not.toContain("Raw SQL and other tools");
    expect(asked).toEqual([
      {
        effect: "database-policy",
        detail:
          "db policy set loosens what may be done to 127.0.0.1:5432: allows reconcile, data loss goes from forbidden to consent, access widening goes from consent to permitted",
      },
    ]);
  });

  it("asks before it writes to a remote database", async () => {
    const { result, asked } = setPolicy(
      fakeDb(),
      ["--data-loss", "forbidden"],
      REMOTE,
    );

    await result;

    expect(asked).toEqual([
      {
        effect: "database-write",
        detail: "db policy set records the policy of db.example.com:5432",
      },
    ]);
  });

  it("says how to install the table when it is missing", async () => {
    await expect(
      setPolicy(fakeDb({ installed: false }), ["--data-loss", "forbidden"])
        .result,
    ).rejects.toMatchObject({
      code: "not_found",
      message: expect.stringContaining("better-supabase add database-policies"),
    });
  });

  it("reports a write the database refuses", async () => {
    await expect(
      setPolicy(fakeDb({ refuse: true }), ["--data-loss", "forbidden"]).result,
    ).resolves.toMatchObject({ code: 1, errorCode: "failed" });
  });

  it.each([
    [[], "usage"],
    [["--change", "push"], "invalid_value"],
    [["--change", ","], "invalid_value"],
    [["--data-loss", "never"], "invalid_value"],
    [["--access-widening", "yes"], "invalid_value"],
  ])("refuses %j", async (argv, code) => {
    await expect(setPolicy(fakeDb(), argv).result).rejects.toMatchObject({
      code,
    });
  });
});

describe("loosened", () => {
  it("names nothing for a stricter policy", () => {
    expect(
      loosened(UNRECORDED_POLICY, {
        change: ["migrate"],
        dataLoss: "forbidden",
        accessWidening: "consent",
      }),
    ).toEqual([]);
  });
});

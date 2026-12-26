import { describe, expect, it } from "vitest";

import {
  pendingAfter,
  signatureStatus,
  stampedFiles,
  stampOf,
  withStamp,
} from "../../../src/cli/contract/signature.ts";

const hash = (digit: string): string => `sha256:${digit.repeat(64)}`;
const [a, b, c] = [hash("a"), hash("b"), hash("c")];

describe("withStamp", () => {
  it("adds one stamp at the end and replaces an earlier one", () => {
    const first = withStamp("create table t ();\n", { to: a });

    expect(first).toBe(
      `create table t ();\n\n-- @bsb-contract to ${a}\nselect better_supabase.sign_database('${a}');\n`,
    );

    const again = withStamp(first, { from: a, to: b });

    expect(again).toBe(
      `create table t ();\n\n-- @bsb-contract from ${a} to ${b}\nselect better_supabase.sign_database('${b}', '${a}');\n`,
    );
    expect(withStamp(again, { from: a, to: b })).toBe(again);
    expect(stampOf(again)).toEqual({ from: a, to: b });
  });

  it("moves a stamp that SQL was written after", () => {
    const edited = `${withStamp("select 1;", { to: a })}select 2;\n`;

    expect(withStamp(edited, { to: b })).toBe(
      `select 1;\nselect 2;\n\n-- @bsb-contract to ${b}\nselect better_supabase.sign_database('${b}');\n`,
    );
  });
});

describe("pendingAfter", () => {
  const files = stampedFiles([
    { path: "1.sql", sql: "select 1;" },
    { path: "2.sql", sql: withStamp("select 2;", { to: a }) },
    { path: "3.sql", sql: "select 3;" },
    { path: "4.sql", sql: withStamp("select 4;", { from: a, to: b }) },
  ]);

  it("lists what runs after the signed migration", () => {
    expect(pendingAfter(files, a)?.map(({ path }) => path)).toEqual([
      "3.sql",
      "4.sql",
    ]);
    expect(pendingAfter(files, b)).toEqual([]);
  });

  it("does not guess for a hash no migration ends at", () => {
    expect(pendingAfter(files, c)).toBeUndefined();
  });

  it("counts from the last migration when a revert returns to a hash", () => {
    const reverted = [
      ...files,
      ...stampedFiles([
        { path: "5.sql", sql: withStamp("select 5;", { from: b, to: a }) },
      ]),
    ];

    expect(pendingAfter(reverted, a)).toEqual([]);
  });
});

describe("signatureStatus", () => {
  it.each([
    ["match", { contract: a, live: a, signed: a }],
    ["mismatch", { contract: b, live: a, signed: a }],
    ["drift", { contract: a, live: b, signed: a }],
    ["drift", { contract: b, live: b, signed: a }],
    ["unsigned", { contract: a, live: a, signed: undefined }],
  ] as const)("is %s", (status, hashes) => {
    expect(signatureStatus(hashes)).toBe(status);
  });
});

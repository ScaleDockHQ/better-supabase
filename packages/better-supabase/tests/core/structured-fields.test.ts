import { describe, expect, it } from "vitest";

import {
  parseDictionary,
  serializeMember,
} from "../../src/core/structured-fields.ts";

const roundTrip = (text: string): string | undefined => {
  const members = parseDictionary(text);

  return (
    members &&
    [...members]
      .map(([key, value]) => `${key}=${serializeMember(value)}`)
      .join(", ")
  );
};

describe("parseDictionary", () => {
  it("reads every item type, parameters and inner lists", () => {
    const text = String.raw`a="x \"y\" \\", b=tok/en;q=0.5, c=-12, d=:aGk=:;x, e=?0, f=("p";key="z" 1);n="q", g=1.0`;

    expect(roundTrip(text)).toBe(text);
  });

  it("reads a member without a value as true", () => {
    expect(parseDictionary("a;b=1")?.get("a")).toMatchObject({
      value: { kind: "boolean", value: true },
    });
    expect(parseDictionary("")?.size).toBe(0);
  });

  it.each([
    'a="x',
    "a=1,",
    "a=1 b=2",
    "A=1",
    'a=("x""y")',
    'a=("x"',
    "a=1234567890123456",
    "a=1.2345",
    "a=:a:b:",
    "a=?2",
    'a="é"',
    "a=1;b=1;b=2",
  ])("refuses %s", (text) => {
    expect(parseDictionary(text)).toBeUndefined();
  });

  it("refuses a key twice, because a signed field has one reading", () => {
    expect(parseDictionary("a=1, a=2")).toBeUndefined();
  });

  it("refuses a field that is too long", () => {
    expect(parseDictionary(`a="${"x".repeat(20_000)}"`)).toBeUndefined();
  });
});

describe("serializeMember", () => {
  it("refuses text a structured string can't hold", () => {
    expect(() =>
      serializeMember({
        kind: "item",
        value: { kind: "string", value: "é" },
        params: new Map(),
      }),
    ).toThrow("printable ASCII");
  });
});

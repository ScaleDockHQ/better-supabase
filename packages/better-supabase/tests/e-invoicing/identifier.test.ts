import { describe, expect, it } from "vitest";

import {
  endpointOfGln,
  endpointOfOin,
  isValidGln,
  isValidOin,
  participantIdProblem,
  routingEndpoint,
} from "../../src/e-invoicing/identifier.ts";

describe("isValidGln", () => {
  it.each(["8712345000004", "4006381333931", "9780201379624"])(
    "accepts %s",
    (gln) => {
      expect(isValidGln(gln)).toBe(true);
    },
  );

  it.each([
    "8712345000009",
    "871234500000",
    "87123450000041",
    "87123450000AB",
    "",
  ])("refuses %j", (gln) => {
    expect(isValidGln(gln)).toBe(false);
  });
});

describe("isValidOin", () => {
  it("accepts twenty digits", () => {
    expect(isValidOin("00000001003214345000")).toBe(true);
  });

  it.each([
    "0000000100321434500",
    "000000010032143450001",
    "0000000100321434500A",
    "",
  ])("refuses %j", (oin) => {
    expect(isValidOin(oin)).toBe(false);
  });
});

describe("endpoints", () => {
  it("routes an OIN on scheme 0190 and a GLN on 0088", () => {
    expect(endpointOfOin("00000001003214345000")).toEqual({
      scheme: "0190",
      id: "00000001003214345000",
    });
    expect(endpointOfGln("8712345000004")).toEqual({
      scheme: "0088",
      id: "8712345000004",
    });
  });

  it("throws a RangeError for an invalid number", () => {
    expect(() => endpointOfOin("123")).toThrow(RangeError);
    expect(() => endpointOfGln("8712345000009")).toThrow(RangeError);
  });

  it("strips spaces and dashes", () => {
    expect(endpointOfGln("8712 3450-00004").id).toBe("8712345000004");
  });
});

describe("participantIdProblem", () => {
  it("checks the schemes that have a check rule", () => {
    expect(
      participantIdProblem({ scheme: "0088", id: "8712345000009" }),
    ).toMatch(/check digit/);
    expect(participantIdProblem({ scheme: "0190", id: "123" })).toMatch(
      /20 digits/,
    );
    expect(
      participantIdProblem({ scheme: "0088", id: "8712345000004" }),
    ).toBeUndefined();
    expect(
      participantIdProblem({ scheme: "0106", id: "22222222" }),
    ).toBeUndefined();
  });
});

describe("routingEndpoint", () => {
  it("prefers the OIN, then the GLN, then the stored endpoint", () => {
    const stored = { scheme: "0106", id: "22222222" };

    expect(
      routingEndpoint({
        oin: "00000001003214345000",
        gln: "8712345000004",
        endpoint: stored,
      }),
    ).toEqual({ scheme: "0190", id: "00000001003214345000" });
    expect(routingEndpoint({ gln: "8712345000004", endpoint: stored })).toEqual(
      { scheme: "0088", id: "8712345000004" },
    );
    expect(routingEndpoint({ endpoint: stored })).toBe(stored);
    expect(routingEndpoint({})).toBeUndefined();
  });
});

import { describe, expect, it, vi } from "vitest";

import type { BlockTransport } from "../../src/core/block-transport.ts";

import {
  batchResultsOf,
  blockCall,
  budget,
  chunksOf,
  credentialRefOf,
  eachLimit,
  enumOrThrow,
  instantArg,
  intervalOf,
  leaseHeartbeat,
  localizedMappers,
  notFoundError,
  nullableInstant,
  nullableText,
  pageOf,
  optionalInstant,
  optionalText,
  randomToken,
  recordOf,
  recordOrEmpty,
  recordsOf,
  requiredInstant,
  sha256Hex,
  stringsOf,
  textOf,
  toBlockError,
} from "../../src/core/block-helpers.ts";
import { dbError, mapDbError } from "../../src/core/errors.ts";

const transport = (
  answer: () => unknown,
): BlockTransport & { calls: unknown[] } => {
  const calls: unknown[] = [];

  return {
    calls,
    call: (schema, fn, args) => {
      calls.push([schema, fn, args]);

      return Promise.resolve().then(answer);
    },
  };
};

describe("blockCall", () => {
  it("calls the function in the schema and maps the value", async () => {
    const t = transport(() => 41);
    const call = blockCall(t, "app");
    const result = await call("count", { a: 1 }, (value) => Number(value) + 1);

    expect(result.ok && result.data).toBe(42);
    expect(t.calls).toEqual([["app", "count", { a: 1 }]]);
  });

  it("maps database errors, then other errors", async () => {
    const db = blockCall(
      transport(() => {
        throw Object.assign(new Error("no"), {
          code: "42501",
          hint: "THING_FORBIDDEN",
        });
      }),
    );

    const denied = await db("x", {}, () => 1);

    expect(denied).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "THING_FORBIDDEN" },
    });

    const other = await blockCall(
      transport(() => {
        throw new Error("boom");
      }),
    )("x", {}, () => 1);

    expect(other.ok).toBe(false);
  });
});

describe("row helpers", () => {
  it("coerces values from jsonb and pg", () => {
    expect(textOf(3)).toBe("3");
    expect(optionalText(null)).toBeUndefined();
    expect(optionalText("a")).toBe("a");
    expect(stringsOf(["a", 1])).toEqual(["a", "1"]);
    expect(stringsOf(null)).toEqual([]);
    expect(recordOf({ a: 1 }, "f")).toEqual({ a: 1 });
    expect(() => recordOf([], "f")).toThrow(/f returned/);
    expect(recordsOf(null, "f")).toEqual([]);
    expect(recordsOf([{ a: 1 }], "f")).toEqual([{ a: 1 }]);
    expect(() => recordsOf([1], "f")).toThrow(/f returned/);

    const at = "2026-10-06T12:00:00Z";

    expect(optionalInstant(at)?.toString()).toBe(at);
    expect(optionalInstant(new Date(at))?.toString()).toBe(at);
    expect(optionalInstant(null)).toBeUndefined();
    expect(optionalInstant(5)).toBeUndefined();
    expect(instantArg(undefined)).toBeUndefined();
    expect(instantArg(null)).toBeNull();
    expect(instantArg(Temporal.Instant.from(at))).toBe(at);
  });

  it("hashes with SHA-256 and makes url-safe tokens", async () => {
    expect(await sha256Hex("abc")).toBe(
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );

    const token = randomToken(32);

    expect(token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(randomToken()).not.toBe(randomToken());
  });
});

describe("eachLimit", () => {
  it("keeps at most `limit` calls in flight and visits every item", async () => {
    let inFlight = 0;
    let peak = 0;
    const seen: number[] = [];
    await eachLimit([1, 2, 3, 4, 5], 2, async (item, index) => {
      inFlight += 1;
      peak = Math.max(peak, inFlight);
      await new Promise((resolve) => {
        setTimeout(resolve, 1);
      });
      seen[index] = item;
      inFlight -= 1;
    });

    expect(peak).toBe(2);
    expect(seen).toEqual([1, 2, 3, 4, 5]);
  });

  it("starts nothing new after a rejection and rethrows it", async () => {
    const started: number[] = [];

    await expect(
      eachLimit([1, 2, 3, 4], 1, async (item) => {
        started.push(item);

        if (item === 2) {
          throw new Error("boom");
        }
      }),
    ).rejects.toThrow("boom");
    expect(started).toEqual([1, 2]);

    await eachLimit([], 4, async () => {
      throw new Error("never");
    });
  });
});

describe("row decoders", () => {
  it("reads enums, objects, refs and required instants", () => {
    expect(enumOrThrow("a", ["a", "b"], "letter")).toBe("a");
    expect(() => enumOrThrow("c", ["a", "b"], "letter")).toThrow(
      'unknown letter "c"',
    );
    expect(recordOrEmpty({ a: 1 })).toEqual({ a: 1 });
    expect(recordOrEmpty([1])).toEqual({});
    expect(credentialRefOf({ provider: "vault", secret: "s" })).toEqual({
      provider: "vault",
      secret: "s",
    });
    expect(credentialRefOf({ secret: "s" })).toBeUndefined();
    expect(
      requiredInstant("2026-01-01T00:00:00Z", "createdAt").toString(),
    ).toBe("2026-01-01T00:00:00Z");
    expect(() => requiredInstant(null, "createdAt")).toThrow(
      "createdAt is missing",
    );
  });

  it("builds not_found errors", () => {
    expect(notFoundError("No such row", "ROW_NOT_FOUND")).toMatchObject({
      kind: "not_found",
      message: "No such row",
      hint: "ROW_NOT_FOUND",
    });
    expect(notFoundError("No such row").hint).toBeUndefined();
  });
});

describe("pageOf", () => {
  it("reads limit and cursor", () => {
    expect(pageOf({ limit: 5, cursor: "c" })).toEqual({
      limit: 5,
      cursor: "c",
    });
    expect(pageOf()).toEqual({ limit: undefined, cursor: undefined });
  });
});

describe("batchResultsOf", () => {
  it("maps each reply row to one result in order", () => {
    const results = batchResultsOf(
      [{ id: "1" }, { error: { code: "23505", message: "dup" } }],
      3,
      "id",
      Number,
    );

    expect(results[0]).toMatchObject({ ok: true, data: 1 });
    expect(results[1]?.ok).toBe(false);
    expect(results[2]).toMatchObject({
      ok: false,
      error: {
        kind: "unexpected",
        message: "The batch reply has no result for event 2",
      },
    });
  });

  it("treats a reply that is not an array as missing every row", () => {
    const results = batchResultsOf(null, 1, "id", String);

    expect(results[0]?.ok).toBe(false);
  });
});

describe("chunksOf", () => {
  it("splits items into chunks of at most the size", () => {
    expect(chunksOf([1, 2, 3, 4, 5], 2)).toEqual([[1, 2], [3, 4], [5]]);
    expect(chunksOf([], 2)).toEqual([]);
  });
});

describe("budget", () => {
  it("is spent after its milliseconds, on the injected clock", () => {
    let time = 1000;
    const spent = budget(500, () => time);

    expect(spent.deadline).toBe(1500);
    expect(spent.expired()).toBe(false);
    expect(spent.remaining()).toBe(500);

    time = 1500;

    expect(spent.expired()).toBe(true);
  });

  it("never ends without a budget", () => {
    const spent = budget(undefined, () => Number.MAX_SAFE_INTEGER);

    expect(spent.expired()).toBe(false);
    expect(spent.remaining()).toBe(Number.POSITIVE_INFINITY);
  });
});

describe("leaseHeartbeat", () => {
  it("extends at half the lease until stopped", () => {
    vi.useFakeTimers();

    try {
      const extend = vi.fn();
      const stop = leaseHeartbeat(10, extend);
      vi.advanceTimersByTime(5000);

      expect(extend).toHaveBeenCalledOnce();

      stop();
      vi.advanceTimersByTime(20_000);

      expect(extend).toHaveBeenCalledOnce();
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("toBlockError", () => {
  it("maps a database error through the mappers and wraps anything else", () => {
    const wrapped = toBlockError(new Error("boom"));

    expect(wrapped.kind).toBe("unexpected");

    const mapped = toBlockError(
      { code: "23505", message: "dup", details: "", hint: "" },
      [() => dbError("conflict", "mapped")],
    );

    expect(mapped.message).toBe("mapped");
  });
});

describe("nullable readers", () => {
  it("return null instead of undefined", () => {
    expect(nullableText("a")).toBe("a");
    expect(nullableText(undefined)).toBeNull();
    expect(nullableInstant(null)).toBeNull();
    expect(nullableInstant("2026-01-01T00:00:00Z")).toBeInstanceOf(
      Temporal.Instant,
    );
  });
});

describe("intervalOf", () => {
  it.each<[string, string]>([
    ["00:30:00", "PT30M"],
    ["1 day 02:30:00", "P1DT2H30M"],
    ["1 year 2 mons 3 days", "P1Y2M3D"],
    ["-00:30:00", "-PT30M"],
    ["-1 days -00:30:00", "-P1DT30M"],
    ["1 day -01:00:00", "PT23H"],
    ["00:00:01.5", "PT1.5S"],
    ["PT1H", "PT1H"],
    ["-PT1H", "-PT1H"],
    ["P-1DT-2H", "-P1DT2H"],
  ])("reads %s", (text, expected) => {
    expect(intervalOf(text).toString()).toBe(expected);
  });

  it.each(["soon", "1 fortnight", "1 mon -1 days"])("refuses %s", (text) => {
    expect(() => intervalOf(text)).toThrow(TypeError);
  });
});

describe("localizedMappers", () => {
  const raw = { code: "P0001", message: "english", hint: "TAG_NOT_FOUND" };

  it("returns the app's mappers when there are no messages", () => {
    expect(localizedMappers({})).toBeUndefined();
    expect(localizedMappers({ locale: "nl" })).toBeUndefined();
  });

  it("rewords an error through messages, with the locale", () => {
    const messages = vi.fn((hint: string, locale: string | undefined) =>
      locale === "nl" ? `nl ${hint}` : undefined,
    );

    expect(
      mapDbError(
        raw,
        localizedMappers({ locale: "nl", hintMessages: messages }),
      ),
    ).toMatchObject({
      kind: "raised",
      hint: "TAG_NOT_FOUND",
      message: "nl TAG_NOT_FOUND",
    });
    expect(messages).toHaveBeenCalledWith("TAG_NOT_FOUND", "nl", "english");
    expect(
      mapDbError(raw, localizedMappers({ hintMessages: messages })).message,
    ).toBe("english");
  });

  it("keeps the message of an error without a hint, and lets app mappers win", () => {
    const messages = () => "reworded";

    expect(
      mapDbError(
        { code: "P0001", message: "plain" },
        localizedMappers({ hintMessages: messages }),
      ).message,
    ).toBe("plain");
    expect(
      mapDbError(
        raw,
        localizedMappers({
          hintMessages: messages,
          mappers: [(_raw, fallback) => ({ ...fallback, message: "app" })],
        }),
      ).message,
    ).toBe("app");
  });
});

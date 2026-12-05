import { describe, expect, it } from "vitest";

import {
  IDEMPOTENCY_FIELD,
  newIdempotencyKey,
  withIdempotencyKey,
} from "../../src/core/idempotency-key.ts";
import { splitIdempotencyKey } from "../../src/next/action-idempotency.ts";

describe("newIdempotencyKey", () => {
  it("makes a new key of at most 255 characters on each call", () => {
    const first = newIdempotencyKey();

    expect(first).not.toBe(newIdempotencyKey());
    expect(first.length).toBeGreaterThan(0);
    expect(first.length).toBeLessThanOrEqual(255);
  });

  it("works without crypto.randomUUID, as on an insecure origin", () => {
    const key = newIdempotencyKey({
      getRandomValues: <T extends Uint8Array>(bytes: T): T => bytes.fill(171),
    });

    expect(key).toBe("ab".repeat(16));
  });
});

describe("withIdempotencyKey", () => {
  it("adds the key to a copy of a plain object", () => {
    const input = { name: "Acme" };
    const sent = withIdempotencyKey(input, "k1");

    expect(sent).toEqual({ name: "Acme", [IDEMPOTENCY_FIELD]: "k1" });
    expect(input).toEqual({ name: "Acme" });
  });

  it("adds the key to a copy of a FormData and keeps repeated fields", () => {
    const input = new FormData();
    input.append("tag", "a");
    input.append("tag", "b");

    const sent = withIdempotencyKey(input, "k1");

    expect(sent).not.toBe(input);
    expect(sent.getAll("tag")).toEqual(["a", "b"]);
    expect(sent.get(IDEMPOTENCY_FIELD)).toBe("k1");
    expect(input.has(IDEMPOTENCY_FIELD)).toBe(false);
  });

  it("keeps a key the caller set", () => {
    const form = new FormData();
    form.set(IDEMPOTENCY_FIELD, "mine");
    const object = { [IDEMPOTENCY_FIELD]: "mine" };

    expect(withIdempotencyKey(form, "k1")).toBe(form);
    expect(withIdempotencyKey(object, "k1")).toBe(object);
  });

  it("passes an input that can't carry a field through", () => {
    const list = [1, 2];
    const date = new Date(0);

    expect(withIdempotencyKey("id", "k1")).toBe("id");
    expect(withIdempotencyKey<unknown>(undefined, "k1")).toBeUndefined();
    expect(withIdempotencyKey(null, "k1")).toBeNull();
    expect(withIdempotencyKey(list, "k1")).toBe(list);
    expect(withIdempotencyKey(date, "k1")).toBe(date);
  });

  it("makes a key the action's split reads back", () => {
    const [rest, key] = splitIdempotencyKey(withIdempotencyKey({ a: 1 }));

    expect(rest).toEqual({ a: 1 });
    expect(key).toMatch(/^[\da-f-]{32,36}$/u);
  });
});

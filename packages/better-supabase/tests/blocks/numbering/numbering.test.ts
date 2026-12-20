import { describe, expect, it, vi } from "vitest";

import { createNumbering } from "../../../src/blocks/numbering/index.ts";

function recording(result: unknown) {
  const calls: { schema: string; fn: string; args: Record<string, unknown> }[] =
    [];

  return {
    calls,
    transport: {
      call(schema: string, fn: string, args: Record<string, unknown>) {
        calls.push({ schema, fn, args });

        return Promise.resolve(result);
      },
    },
  };
}

describe("numbering block client", () => {
  it("allocates the next number through next_number with a null date", async () => {
    const { calls, transport } = recording(42);
    const numbering = createNumbering({ transport });

    expect(
      await numbering
        .next({ organizationId: "org", entity: "invoice" })
        .orThrow(),
    ).toBe("42");
    expect(calls).toEqual([
      {
        schema: "better_supabase",
        fn: "next_number",
        args: { tenant: "org", p_entity: "invoice", at: null },
      },
    ]);
  });

  it("returns a bigint or text number as text", async () => {
    const big = createNumbering({ transport: recording(10n).transport });

    const text = createNumbering({
      transport: recording("INV-0007").transport,
    });

    expect(await big.next({ organizationId: "o", entity: "e" }).orThrow()).toBe(
      "10",
    );
    expect(
      await text.next({ organizationId: "o", entity: "e" }).orThrow(),
    ).toBe("INV-0007");
  });

  it("passes the period date through to next_number", async () => {
    const { calls, transport } = recording("1");

    await createNumbering({ transport })
      .next({ organizationId: "o", entity: "e", at: "2026-01-01T00:00:00Z" })
      .orThrow();

    expect(calls[0]?.args["at"]).toBe("2026-01-01T00:00:00Z");
  });

  it("turns a malformed next_number result into an error result", async () => {
    const numbering = createNumbering({ transport: recording(null).transport });
    const result = await numbering.next({ organizationId: "o", entity: "e" });

    expect(result.ok).toBe(false);
  });

  it("previews without a date argument unless one is given", async () => {
    const { calls, transport } = recording("INV-0008");
    const numbering = createNumbering({ transport });

    expect(
      await numbering
        .preview({ organizationId: "org", entity: "invoice" })
        .orThrow(),
    ).toBe("INV-0008");

    await numbering
      .preview({ organizationId: "org", entity: "invoice", at: "2026-02-01" })
      .orThrow();

    expect(calls.map((call) => call.fn)).toEqual([
      "preview_number",
      "preview_number",
    ]);
    expect(calls[0]?.args).toEqual({ p_tenant: "org", p_entity: "invoice" });
    expect(calls[1]?.args).toEqual({
      p_tenant: "org",
      p_entity: "invoice",
      p_at: "2026-02-01",
    });
  });

  it("rejects a preview that is not text", async () => {
    const numbering = createNumbering({ transport: recording(5).transport });

    expect(
      (await numbering.preview({ organizationId: "o", entity: "e" })).ok,
    ).toBe(false);
  });

  it("maps a transport failure to an error result and runs before hooks", async () => {
    const before = vi.fn();

    const numbering = createNumbering({
      transport: { call: () => Promise.reject(new Error("boom")) },
      hooks: { next: { before } },
    });

    const result = await numbering.next({ organizationId: "o", entity: "e" });

    expect(result.ok).toBe(false);
    expect(before).toHaveBeenCalledOnce();
  });

  it("uses a custom schema", async () => {
    const { calls, transport } = recording("1");

    await createNumbering({ transport, schema: "app" })
      .next({ organizationId: "o", entity: "e" })
      .orThrow();

    expect(calls[0]?.schema).toBe("app");
  });
});

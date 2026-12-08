import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../src/core/block-transport.ts";

import { FAN_OUT_LIMIT } from "../../src/core/map-limit.ts";
import { subjectReaders } from "../../src/core/subject-readers.ts";

const principal = (index: number): string =>
  `00000000-0000-4000-8000-${String(index).padStart(12, "0")}`;

describe("subjectReaders", () => {
  it("checks at most FAN_OUT_LIMIT subscribers at once and keeps their order", async () => {
    let inFlight = 0;
    let peak = 0;

    const transport: BlockTransport = {
      async call(_schema, fn, args) {
        if (fn === "subject_types") {
          return ["invoices"];
        }

        inFlight += 1;
        peak = Math.max(peak, inFlight);
        await new Promise((resolve) => {
          setTimeout(resolve, 2);
        });
        inFlight -= 1;

        return Number(String(args["member"]).slice(-2)) % 2 === 0;
      },
    };

    const subscribers = Array.from({ length: 30 }, (_, index) => ({
      principal: principal(index),
    }));

    const allowed = await subjectReaders(transport)(
      {
        type: "invoice.paid",
        tenant: "t1",
        actorId: null,
        payload: {},
        subject: "invoices/i1",
      },
      subscribers,
    );

    expect(peak).toBe(FAN_OUT_LIMIT);
    expect(allowed).toEqual(subscribers.filter((_, index) => index % 2 === 0));
  });

  it("rejects when one check fails, as before", async () => {
    const transport: BlockTransport = {
      async call(_schema, fn, args) {
        if (fn === "subject_types") {
          return ["invoices"];
        }

        if (args["member"] === principal(3)) {
          throw new Error("down");
        }

        return true;
      },
    };

    await expect(
      subjectReaders(transport)(
        {
          type: "invoice.paid",
          tenant: "t1",
          actorId: null,
          payload: {},
          subject: "invoices/i1",
        },
        Array.from({ length: 10 }, (_, index) => ({
          principal: principal(index),
        })),
      ),
    ).rejects.toThrow("down");
  });
});

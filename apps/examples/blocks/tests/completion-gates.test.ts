import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { gatedDispatch } from "../src/completion-gates.ts";
import { cannedTransport } from "./helpers.ts";

describe("gatedDispatch", () => {
  it("refuses done before the transport sees it", async () => {
    const transport = cannedTransport({});

    const dispatch = gatedDispatch(transport, {
      workTypeOf: () => Promise.resolve("boiler_service"),
      photosOf: () => Promise.resolve(1),
      formsOf: () => Promise.resolve(["gas-safety"]),
      signedOf: () => Promise.resolve(true),
    });

    const result = await dispatch.setStatus({ id: "w1", status: "done" });

    expect(result.error).toMatchObject({ kind: "invalid_input" });
    expect(transport.calls).toEqual([]);
  });
});

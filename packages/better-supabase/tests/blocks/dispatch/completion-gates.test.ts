import { describe, expect, it } from "vitest";

import type { BlockHooks } from "../../../src/core/block-hooks.ts";

import {
  completionGateHooks,
  missingCompletionEvidence,
} from "../../../src/blocks/dispatch/completion-gates.ts";
import { withBlockHooks } from "../../../src/core/block-hooks.ts";
import { AsyncResult, ok } from "../../../src/core/result.ts";

const gates = {
  boiler_service: [
    { kind: "photo", min: 2 },
    { kind: "form", formKey: "gas-safety" },
    { kind: "signature" },
  ],
  inspection: [{ kind: "photo" }],
} as const;

describe("missingCompletionEvidence", () => {
  it("lists what is missing", () => {
    expect(
      missingCompletionEvidence(gates.boiler_service, {
        photos: 1,
        forms: ["intake"],
        signed: false,
      }),
    ).toEqual([
      { kind: "photo", min: 2, message: "2 photos are required; 1 attached" },
      {
        kind: "form",
        formKey: "gas-safety",
        message: "The form gas-safety must be submitted",
      },
      { kind: "signature", message: "The customer's signature is required" },
    ]);
  });

  it("passes complete evidence", () => {
    expect(
      missingCompletionEvidence(gates.boiler_service, {
        photos: 3,
        forms: ["gas-safety"],
        signed: true,
      }),
    ).toEqual([]);
  });
});

describe("completionGateHooks", () => {
  const client = {
    setStatus: (input: { id: string; status: string }) =>
      AsyncResult.from(() =>
        Promise.resolve(ok({ id: input.id, status: input.status })),
      ),
  };

  const gated = (evidence: {
    photos: number;
    forms: string[];
    signed: boolean;
  }) =>
    withBlockHooks(
      client,
      // SAFETY: the stub has the `setStatus` the dispatch hooks wrap.
      completionGateHooks({
        gates,
        resolve: (id) =>
          Promise.resolve({
            workType: id === "w2" ? "unknown" : "inspection",
            evidence,
          }),
      }) as unknown as BlockHooks<typeof client>,
    );

  it("refuses done with the missing evidence as fields", async () => {
    const result = await gated({
      photos: 0,
      forms: [],
      signed: false,
    }).setStatus({ id: "w1", status: "done" });

    expect(result.ok).toBe(false);
    expect(result.error).toMatchObject({
      kind: "invalid_input",
      fields: [
        { path: ["evidence", "photo"], code: "WORK_ORDER_EVIDENCE_MISSING" },
      ],
    });
  });

  it("lets done through with the evidence, other statuses and ungated types", async () => {
    expect(
      (
        await gated({ photos: 1, forms: [], signed: false }).setStatus({
          id: "w1",
          status: "done",
        })
      ).ok,
    ).toBe(true);
    expect(
      (
        await gated({ photos: 0, forms: [], signed: false }).setStatus({
          id: "w1",
          status: "on_site",
        })
      ).ok,
    ).toBe(true);
    expect(
      (
        await gated({ photos: 0, forms: [], signed: false }).setStatus({
          id: "w2",
          status: "done",
        })
      ).ok,
    ).toBe(true);
  });
});

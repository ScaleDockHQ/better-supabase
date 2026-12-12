import type { Operation, OperationHooks } from "../../core/block-operations.ts";
import type { ConformanceReport } from "../conformance.ts";

import { startOperation } from "../../core/block-operations.ts";
import { dbError } from "../../core/errors.ts";
import { conform, deepFreeze, expect } from "../conformance.ts";

/**
 * Proves a set of operation hooks (ADR 1382) targets API 1, accepts a frozen
 * copy of the data without changing it, and rolls the operation back when a
 * handler of `name` refuses. `data` is the data of the hook `name`.
 */
export function testOperationHooks(
  hooks: { readonly apiVersion?: unknown } & Readonly<Record<string, unknown>>,
  name: string,
  data: unknown,
): Promise<ConformanceReport> {
  const start = (): Operation<Record<string, unknown>> =>
    // SAFETY: the checks below read each handler through the operation, which
    // reports a hook that is not a handler.
    startOperation<Record<string, unknown>>(
      hooks as OperationHooks<Record<string, unknown>>,
      { block: "conformance", operation: "run" },
    );

  return conform("OperationHooks", [
    [
      "has apiVersion 1 or none",
      () => {
        expect(
          hooks.apiVersion === undefined || hooks.apiVersion === 1,
          `apiVersion is ${String(hooks.apiVersion)}, not 1`,
        );
      },
    ],
    [
      `${name} accepts frozen data without a throw`,
      async () => {
        const result = await start().hook(
          name,
          deepFreeze(structuredClone(data)),
        );

        expect(
          result.ok || result.error.kind !== "unexpected",
          "the handler threw on a frozen copy",
        );
      },
    ],
    [
      "a refusal rolls back earlier steps",
      async () => {
        const operation = start();
        let undone = false;

        operation.compensate("step", () => {
          undone = true;
        });

        const result = await operation.hook(name, structuredClone(data));

        expect(
          result.ok === !undone,
          "a failed hook must roll back, and a passing one must not",
        );
      },
    ],
    [
      "fail rolls back and returns the error",
      async () => {
        const operation = start();
        let undone = false;

        operation.compensate("step", () => {
          undone = true;
        });

        const result = await operation.fail(dbError("conflict", "stop"));

        expect(!result.ok && undone, "fail did not run the compensation");
      },
    ],
  ]);
}

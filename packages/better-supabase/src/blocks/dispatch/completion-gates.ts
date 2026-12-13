import type { BlockHooks } from "../../core/block-hooks.ts";
import type { InputField } from "../../core/errors.ts";
import type { Dispatch } from "./dispatch.ts";

import { dbError } from "../../core/errors.ts";

/** One piece of evidence a work type needs before a work order is done. */
export type CompletionRequirement =
  | {
      /** At least `min` photos attached to the work order. Default 1. */
      readonly kind: "photo";
      readonly min?: number | undefined;
    }
  | {
      /** A submitted form with this key. */
      readonly kind: "form";
      readonly formKey: string;
    }
  | {
      /** The customer's signature. */
      readonly kind: "signature";
    };

/** The requirements per work type; a type left out has no gate. */
export type CompletionGates = Readonly<
  Record<string, readonly CompletionRequirement[]>
>;

/** What a work order has collected, as the app counts it. */
export interface CompletionEvidence {
  /** Photo attachments on the work order. */
  readonly photos: number;
  /** The keys of the forms submitted for it. */
  readonly forms: readonly string[];
  /** Whether the customer signed. */
  readonly signed: boolean;
}

/** A requirement that is not met, with a sentence for the technician. */
export type MissingEvidence = CompletionRequirement & {
  readonly message: string;
};

/** The requirements `evidence` does not meet, in the order they were listed. */
export function missingCompletionEvidence(
  requirements: readonly CompletionRequirement[],
  evidence: CompletionEvidence,
): readonly MissingEvidence[] {
  return requirements.flatMap((requirement): MissingEvidence[] => {
    switch (requirement.kind) {
      case "photo": {
        const min = requirement.min ?? 1;

        return evidence.photos >= min
          ? []
          : [
              {
                ...requirement,
                message:
                  min === 1
                    ? "A photo is required"
                    : `${min} photos are required; ${evidence.photos} attached`,
              },
            ];
      }

      case "form": {
        return evidence.forms.includes(requirement.formKey)
          ? []
          : [
              {
                ...requirement,
                message: `The form ${requirement.formKey} must be submitted`,
              },
            ];
      }

      case "signature": {
        return evidence.signed
          ? []
          : [
              {
                ...requirement,
                message: "The customer's signature is required",
              },
            ];
      }

      default: {
        const never: never = requirement;

        throw new TypeError(`Unknown requirement ${JSON.stringify(never)}`);
      }
    }
  });
}

/** What `completionGateHooks` needs. */
export interface CompletionGateOptions {
  readonly gates: CompletionGates;
  /**
   * The work order's type and the evidence it has, read from the app's column,
   * the attachments block and the forms block.
   */
  readonly resolve: (
    workOrderId: string,
  ) => Promise<{
    readonly workType: string | undefined;
    readonly evidence: CompletionEvidence;
  }>;
}

/**
 * `before` hooks for the dispatch client's `setStatus` that refuse the move to
 * `done` while the work order's type lacks evidence. The refusal is an
 * `invalid_input` error whose `fields` name each missing piece with the code
 * `WORK_ORDER_EVIDENCE_MISSING`, at the path `["evidence", kind]`.
 */
export function completionGateHooks<F extends object = Record<never, never>>(
  options: CompletionGateOptions,
): BlockHooks<Dispatch<F>> {
  return {
    setStatus: {
      before: async ([input]) => {
        if (input.status !== "done") {
          return;
        }

        const { workType, evidence } = await options.resolve(input.id);

        const requirements =
          workType === undefined ? undefined : options.gates[workType];

        if (!requirements) {
          return;
        }

        const missing = missingCompletionEvidence(requirements, evidence);

        if (missing.length === 0) {
          return;
        }

        const fields: InputField[] = missing.map((item) => ({
          path: ["evidence", item.kind],
          code: "WORK_ORDER_EVIDENCE_MISSING",
          message: item.message,
        }));

        return dbError(
          "invalid_input",
          `The work order can't be done yet: ${missing.map((item) => item.message).join("; ")}`,
          { fields },
        );
      },
    },
  };
}

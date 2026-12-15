import type { Result } from "../../core/result.ts";

import { portOf } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { err, ok } from "../../core/result.ts";

/**
 * Digital source types of IPTC and C2PA that mark generated or composited
 * content.
 */
export const C2PA_AI_SOURCE_TYPES: readonly string[] = [
  "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia",
  "http://cv.iptc.org/newscodes/digitalsourcetype/compositeWithTrainedAlgorithmicMedia",
  "http://cv.iptc.org/newscodes/digitalsourcetype/algorithmicMedia",
  "http://c2pa.org/digitalsourcetype/trainedAlgorithmicData",
];

/** One action of a manifest's `c2pa.actions` assertion. */
export interface C2paAction {
  /** `c2pa.created`, `c2pa.edited`, `c2pa.published` and so on. */
  readonly action: string;
  readonly digitalSourceType?: string;
  readonly softwareAgent?: string;
  readonly when?: string;
}

export interface C2paIngredient {
  readonly title?: string;
  readonly format?: string;
  /** `parentOf`, `componentOf` or `inputTo`. */
  readonly relationship?: string;
  /**
   * How an ingredient without a manifest of its own was made, as the signer
   * states it (C2PA 2.4).
   */
  readonly digitalSourceType?: string;
}

/** A `c2pa.ai-disclosure` assertion about the file (C2PA 2.4). */
export interface C2paAiDisclosure {
  readonly modelType: string;
  readonly modelName?: string;
  readonly modelIdentifier?: string;
  readonly humanOversightLevel?:
    | "fully_autonomous"
    | "prompt_guided"
    | "human_validated";
}

/** What a reader reports about the active manifest. */
export interface C2paManifest {
  readonly claimGenerator?: string;
  readonly title?: string;
  /** The signer's common name from the signing certificate. */
  readonly signer?: string;
  readonly signedAt?: string;
  readonly actions: readonly C2paAction[];
  readonly ingredients: readonly C2paIngredient[];
  /**
   * The model type of each `c2pa.ai-disclosure` assertion (C2PA 2.4), in
   * manifest order. A signer adds one only when a trained model was involved.
   */
  readonly aiDisclosures?: readonly C2paAiDisclosure[];
  /**
   * Whether the reader validated the signature and the content hashes: the
   * manifest is well formed and the file is what was signed.
   */
  readonly valid: boolean;
  /**
   * Whether the signing certificate chains to a trust list the reader checked
   * (the C2PA trust list or the app's own). A reader without a trust list
   * leaves it out, and a valid manifest then reads `valid`, not `trusted`.
   */
  readonly trusted?: boolean;
  /**
   * The reader's validation status codes, such as
   * `assertion.dataHash.mismatch`.
   */
  readonly validationErrors: readonly string[];
}

/**
 * Reads the C2PA manifest store of a file. Versioned: a breaking change ships a
 * new `apiVersion`. Implement it over c2pa-rs, c2pa-node or a hosted verifier;
 * better-supabase bundles none. Return `undefined` for a file with no
 * manifest.
 */
export interface C2paReader {
  readonly apiVersion: 1;
  /** Identifies the reader in logs, such as `"c2pa-node"`. */
  readonly name: string;
  read(input: {
    readonly bytes: Uint8Array;
    readonly mimeType: string;
  }): Promise<C2paManifest | undefined>;
}

/** Checks a reader's `apiVersion` before the app uses it. */
export function c2paReaderOf(reader: C2paReader): C2paReader {
  portOf(`C2PA reader "${reader.name}"`, "C2PA reader", reader);

  return reader;
}

/**
 * `absent`: no manifest. `invalid`: there is one and it failed validation, so
 * none of its claims holds. `valid`: the signature and hashes check out but the
 * signer is not on a trust list the reader checked. `trusted`: valid and signed
 * by a trusted signer.
 */
export type C2paStatus = "absent" | "invalid" | "valid" | "trusted";

/** What the DAM keeps about a file's provenance. */
export interface C2paReading {
  readonly status: C2paStatus;
  /**
   * The manifest, only when it validated. An invalid manifest's signer, title
   * and actions are claims nobody vouches for, so they are left out.
   */
  readonly manifest?: C2paManifest;
  /** The validation status codes of an invalid manifest. */
  readonly validationErrors: readonly string[];
  /**
   * The manifest says the media was generated or composited by a model. An
   * invalid manifest keeps the flag: a tampered file can still say so.
   */
  readonly aiGenerated: boolean;
  /** The actions, but only from a valid manifest. */
  readonly actions: readonly C2paAction[];
}

/**
 * Whether any action carries an AI digital source type, or the manifest has an
 * AI disclosure.
 */
export function c2paIsAiGenerated(manifest: C2paManifest): boolean {
  return (
    (manifest.aiDisclosures?.length ?? 0) > 0 ||
    manifest.actions.some(
      (action) =>
        action.digitalSourceType !== undefined &&
        C2PA_AI_SOURCE_TYPES.includes(action.digitalSourceType),
    )
  );
}

/**
 * Runs a reader over a file and summarizes it for the DAM. A reader that throws
 * gives an `unexpected` error and never a guess: the caller decides whether an
 * unreadable file blocks an upload. An invalid manifest keeps its `aiGenerated`
 * flag, since a tampered file can still say it was generated, but reports no
 * manifest and no actions, only its validation errors.
 */
export async function getC2paManifest(
  reader: C2paReader,
  input: { readonly bytes: Uint8Array; readonly mimeType: string },
): Promise<Result<C2paReading>> {
  const checked = c2paReaderOf(reader);
  let manifest: C2paManifest | undefined;

  try {
    manifest = await checked.read(input);
  } catch {
    return err(
      dbError("unexpected", `The C2PA reader "${checked.name}" failed`, {
        hint: "C2PA_READER_FAILED",
      }),
    );
  }

  if (manifest === undefined) {
    return ok({
      status: "absent",
      validationErrors: [],
      aiGenerated: false,
      actions: [],
    });
  }

  if (!manifest.valid) {
    return ok({
      status: "invalid",
      validationErrors: manifest.validationErrors,
      aiGenerated: c2paIsAiGenerated(manifest),
      actions: [],
    });
  }

  return ok({
    status: manifest.trusted === true ? "trusted" : "valid",
    manifest,
    validationErrors: [],
    aiGenerated: c2paIsAiGenerated(manifest),
    actions: manifest.actions,
  });
}

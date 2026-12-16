import { isRecord, optionalInstant, optionalText } from "./shared.ts";

/**
 * Says that a model wrote a row's text. `reviewedBy` and `reviewedAt` name the
 * person who reviewed it since its last change; the database fills them in.
 */
export interface AiOrigin {
  /** The model that wrote the text, as the app names it. */
  readonly model: string;
  readonly generatedAt: Temporal.Instant;
  /** Left out when nobody reviewed it, or when that account is deleted. */
  readonly reviewedBy?: string;
  readonly reviewedAt?: Temporal.Instant;
}

/** What a writer says about generated text. */
export interface AiOriginInput {
  /** 1 to 200 characters. */
  readonly model: string;
  readonly generatedAt: Temporal.Instant;
  /**
   * `true` records the signed-in user as the reviewer of the text as it is
   * saved by this call; the service role can't. `false` drops a review.
   */
  readonly reviewed?: boolean;
}

/**
 * A change to the marker; keys left out keep their value. A change to the text
 * or the model drops an earlier review unless `reviewed` is `true`.
 */
export type AiOriginUpdate = Partial<AiOriginInput>;

/** What anonymous readers see of it: neither the model nor the reviewer. */
export interface PublicAiOrigin {
  readonly generatedAt: Temporal.Instant;
  readonly reviewedAt?: Temporal.Instant;
}

/**
 * The schema.org code for media a trained model made, the value of
 * `digitalSourceType` on a `CreativeWork`.
 */
export const SCHEMA_ORG_TRAINED_ALGORITHMIC_MEDIA =
  "https://schema.org/TrainedAlgorithmicMediaDigitalSource";

/** The `aiOrigin` property of a row's JSON, or nothing to spread. */
export function aiOriginOf(value: unknown): { readonly aiOrigin?: AiOrigin } {
  const row = isRecord(value) ? value : {};
  const model = optionalText(row["model"]);
  const shown = publicAiOriginOf(value).aiOrigin;
  const reviewedBy = optionalText(row["reviewedBy"]);

  if (model === undefined || shown === undefined) {
    return {};
  }

  return {
    aiOrigin: {
      model,
      ...shown,
      ...(reviewedBy === undefined ? {} : { reviewedBy }),
    },
  };
}

/** The same for a public read. */
export function publicAiOriginOf(value: unknown): {
  readonly aiOrigin?: PublicAiOrigin;
} {
  const row = isRecord(value) ? value : {};
  const generatedAt = optionalInstant(row["generatedAt"]);
  const reviewedAt = optionalInstant(row["reviewedAt"]);

  if (generatedAt === undefined) {
    return {};
  }

  return {
    aiOrigin: {
      generatedAt,
      ...(reviewedAt === undefined ? {} : { reviewedAt }),
    },
  };
}

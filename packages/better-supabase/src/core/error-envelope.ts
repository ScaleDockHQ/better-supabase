/**
 * How much attention an error needs. `error`: a developer or an operator has to
 * change something. `warning`: the environment is at fault for now, or a person
 * has to act. `info`: an answer the app expects, such as a taken email address
 * or a cancelled prompt.
 */
export type ErrorSeverity = "error" | "warning" | "info";

/** A value in an envelope's `meta`: plain JSON. */
export type ErrorMetaValue =
  | string
  | number
  | boolean
  | null
  | readonly ErrorMetaValue[]
  | { readonly [key: string]: ErrorMetaValue };

/** A command that helps with the error, and when it applies. */
export interface ErrorNextStep {
  readonly command: string;
  /** `command` as arguments, so a caller needs no shell parsing. */
  readonly argv: readonly string[];
  readonly when: string;
}

/**
 * One error as plain data, in the same shape for the library and the CLI: what
 * happened, why, and what to do about it. `toErrorEnvelope()` from
 * `better-supabase/error-envelope` builds it for a `DbError`, and the CLI
 * prints it as `error` under `--json`.
 */
export interface ErrorEnvelope<Code extends string = string> {
  /**
   * The stable code to branch on: `DB.` and the `DbError` kind (`DB.CONFLICT`),
   * or `CLI.` and the CLI's error code (`CLI.CONFIG_NOT_FOUND`).
   */
  readonly code: Code;
  readonly severity: ErrorSeverity;
  /** What happened. */
  readonly message: string;
  /** The usual cause. Left out of an envelope that is safe for a client. */
  readonly why?: string;
  /** How to resolve it. Left out of an envelope that is safe for a client. */
  readonly fix?: string;
  /** Commands that help, the most likely one first. */
  readonly next: readonly ErrorNextStep[];
  /** The page that explains the code. */
  readonly docsUrl: string;
  /**
   * Whether the same call can succeed later without a change. It says nothing
   * about a write that lost its answer: after a network error or a client
   * timeout the first write may have been applied.
   */
  readonly retryable: boolean;
  /**
   * Whether a person has to do something before a retry helps: sign in,
   * confirm, approve, or give an input.
   */
  readonly userActionRequired: boolean;
  /**
   * Identifiers and limits that locate the error. Never a row value or a
   * secret.
   */
  readonly meta: Readonly<Record<string, ErrorMetaValue>>;
}

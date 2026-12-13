// Types of the approvals block options, in their own file so the options
// registry reaches no SQL builder.

/**
 * Where the confirm step asks for a recent sign-in or MFA: one entry per
 * `<subject type>.<action>` kind. `blocks.approvals.options.emailLinks`.
 */
export interface ApprovalLinkStepUp {
  /** The `payload` key that holds the amount, such as `amount`. */
  readonly amountKey: string;
  /** Amounts at or above this need the step-up. A missing amount needs it too. */
  readonly threshold: number;
  /**
   * How recent the sign-in has to be, as a Postgres interval. Default `10
   * minutes`.
   */
  readonly within?: string;
  /**
   * Also needs a second factor (`aal2`, or `mfa_satisfied()` with the mfa
   * block).
   */
  readonly mfa?: boolean;
}

/** `blocks.approvals.options.emailLinks`. */
export interface ApprovalLinkOptions {
  /** How long a link works, as a Postgres interval. Default `3 days`. */
  readonly expiresIn?: string;
  /** Step-up rules by `<subject type>.<action>`. */
  readonly stepUp?: Readonly<Record<string, ApprovalLinkStepUp>>;
}

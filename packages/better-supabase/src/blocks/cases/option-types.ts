// Types of the cases block options, in their own file so the options
// registry reaches no SQL builder.

/** A kind each organization starts with (`options.kinds`). */
export interface CaseKindDefinition {
  /** Lowercase letters, digits and underscores, such as `near_miss`. */
  readonly key: string;
  readonly name: string;
  /** 1 to 6 capital letters that start the case numbers, such as `NC`. */
  readonly prefix: string;
  /** Days after the required actions are done that effectiveness is due. */
  readonly effectivenessAfterDays?: number;
  /** Default true. */
  readonly requiresRootCause?: boolean;
  /** Default true. */
  readonly requiresActions?: boolean;
  /** Default false. */
  readonly requiresEffectiveness?: boolean;
  /** The documents the case affects need a new effective version. Default false. */
  readonly requiresRevisions?: boolean;
}

/** One or more case kinds. */
export type CaseKindList = readonly [
  CaseKindDefinition,
  ...CaseKindDefinition[],
];

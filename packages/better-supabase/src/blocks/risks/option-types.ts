// Types of the risks block options, in their own file so the options
// registry reaches no SQL builder.

/** How a matrix turns a likelihood and an impact into a score. */
export const RISK_SCORINGS = ["product", "sum"] as const;

/** A level of a matrix axis. */
export interface RiskMatrixLevel {
  readonly value: number;
  readonly label: string;
}

/** A band of scores, such as `high` for 10 to 16. */
export interface RiskMatrixBand {
  readonly key: string;
  readonly label: string;
  readonly min: number;
  readonly max: number;
}

/** `options.defaultMatrix`: the matrix each organization starts with. */
export interface RiskMatrixDefinition {
  readonly key: string;
  readonly name: string;
  readonly likelihoodLevels: readonly RiskMatrixLevel[];
  readonly impactLevels: readonly RiskMatrixLevel[];
  readonly bands: readonly RiskMatrixBand[];
  readonly scoring: (typeof RISK_SCORINGS)[number];
}

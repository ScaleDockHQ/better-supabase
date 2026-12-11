import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.qualifications.options`. */
export type QualificationsSqlOptions = {
  /**
   * The kinds of holder a qualification type may name: `member`, `company`
   * (contacts), `asset` (assets) and `employee` (a row of the employees block's
   * table, for people without an account). Default `member`, `company` and
   * `asset`.
   */
  readonly holderTypes?: readonly string[];
  /** Days before expiry a holding counts as expiring. Default 30. */
  readonly renewalWindowDays?: number;
  /**
   * Holdings carry a `level` from 1 to 5 and requirements a `min_level`, which
   * `check_qualification_requirements` compares. Default `false`.
   */
  readonly levels?: boolean;
  /**
   * A requirement can name one record (target type `record`, the value
   * `<subject type>:<id>`), such as a task, and
   * `check_qualification_requirements` says what each holder lacks for it.
   * Default `false`.
   */
  readonly records?: boolean;
};

export const qualificationsSqlOptions: BlockOptionsSchema<QualificationsSqlOptions> =
  blockOptions<QualificationsSqlOptions>({
    holderTypes: option.strings({ default: ["member", "company", "asset"] }),
    renewalWindowDays: option.number({ default: 30 }),
    levels: option.boolean({ default: false }),
    records: option.boolean({ default: false }),
  });

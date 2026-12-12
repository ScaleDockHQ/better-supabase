import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/**
 * Where the phone numbers of a subject type live: the columns of the subject's
 * table a call's other number is matched against.
 */
export interface TelephonyPartyColumns {
  /** One phone column, or several tried in order. */
  readonly phone: string | readonly string[];
}

/** `blocks.telephony.options`. */
export type TelephonySqlOptions = {
  /**
   * The subject types a call can be linked to, by the columns holding their
   * phone numbers, such as `{ contact: { phone: ["mobile", "phone"] } }`. The
   * numbers are compared as digits with an optional leading `+`, so store them
   * in E.164. A call whose number matches no record stays unlinked.
   */
  readonly parties?: Readonly<Record<string, TelephonyPartyColumns>>;
};

export const telephonySqlOptions: BlockOptionsSchema<TelephonySqlOptions> =
  blockOptions<TelephonySqlOptions>({ parties: option.unknown() });

import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/**
 * Where the recipients' addresses and merge values live, per subject type of
 * `config.recordTypes`: the columns of the subject's table.
 */
export interface CampaignAddressColumns {
  /** The column holding the email address. */
  readonly email?: string;
  /** The column holding the phone number for SMS. */
  readonly sms?: string;
  /** The column holding the phone number for WhatsApp. */
  readonly whatsapp?: string;
  /** Merge field name to column, for the campaign's `{{name}}` placeholders. */
  readonly variables?: Readonly<Record<string, string>>;
}

/** `blocks.campaigns.options`. */
export type CampaignsSqlOptions = {
  /**
   * The subject types campaigns can go to and the columns that hold their
   * addresses, such as `{ customer: { email: "email", sms: "phone", variables:
   * { name: "full_name" } } }`. A subject without an entry is not an audience.
   */
  readonly addresses?: Readonly<Record<string, CampaignAddressColumns>>;
  /**
   * A launch needs an approved request from the approvals block
   * (`requestLaunchApproval`), filed under the organization's policy for
   * `campaign` `launch` or one a holder of `campaigns.manage` decides. Without
   * the approvals block it does nothing. Default `false`.
   */
  readonly launchApproval?: boolean;
};

export const campaignsSqlOptions: BlockOptionsSchema<CampaignsSqlOptions> =
  blockOptions<CampaignsSqlOptions>({
    addresses: option.unknown(),
    launchApproval: option.boolean({ default: false }),
  });

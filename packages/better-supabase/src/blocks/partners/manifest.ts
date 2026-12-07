import type { BlockOf } from "../define-block.ts";
import type { PartnersEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { partnersEvents } from "./events.ts";
import { partnersSqlOptions } from "./options.ts";
import { createPartners } from "./partners.ts";

/** The `partners` block's manifest. */
export const partnersBlock: BlockOf<
  "partners",
  typeof createPartners,
  PartnersEvents
> = defineBlock({
  name: "partners",
  sql: ["partners"],
  options: { partners: partnersSqlOptions },
  events: partnersEvents,
  create: createPartners,
  category: "tenancy",
  entities: { partner: { mutability: "state-machine" } },
  description:
    "Partner companies that manage tenants. A tenant's partner changes through assign_tenant_partner, partner_can checks a partner permission, and disabling a partner ends its support sessions.",
});

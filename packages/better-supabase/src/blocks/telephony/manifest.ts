import type { BlockOf } from "../define-block.ts";
import type { TelephonyEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { telephonyEvents } from "./events.ts";
import { callListSurface } from "./lists.ts";
import { telephonySqlOptions } from "./options.ts";
import { callInputSchema, phoneNumberInputSchema } from "./schemas.ts";
import { createTelephony } from "./telephony.ts";

/** The `telephony` block's manifest (ADR 0029). */
export const telephonyBlock: BlockOf<
  "telephony",
  typeof createTelephony,
  TelephonyEvents
> = defineBlock({
  name: "telephony",
  sql: ["telephony"],
  options: { telephony: telephonySqlOptions },
  events: telephonyEvents,
  schemas: {
    call: { input: callInputSchema },
    phone_number: { input: phoneNumberInputSchema },
  },
  create: createTelephony,
  category: "crm",
  entities: {
    call: {
      ...callListSurface,
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true },
    },
    phone_number: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true, delete: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Phone numbers and a call log behind a provider port: calls from a provider's webhooks or logged by hand, linked to the contact or record whose phone matches, with recording kept only as the number's mode and the caller's consent allow.",
});

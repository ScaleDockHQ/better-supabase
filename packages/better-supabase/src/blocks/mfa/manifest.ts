import type { BlockOf } from "../define-block.ts";
import type { MfaEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { mfaEvents } from "./events.ts";
import { createMfa } from "./mfa.ts";
import { mfaSqlOptions } from "./options.ts";

/** The `mfa` block's manifest (ADR 0029). */
export const mfaBlock: BlockOf<"mfa", typeof createMfa, MfaEvents> =
  defineBlock({
    name: "mfa",
    sql: ["mfa"],
    options: { mfa: mfaSqlOptions },
    events: mfaEvents,
    create: createMfa,
    category: "identity",
    entities: {
      mfa: { mutability: "read-only" },
      sign_in_policy: {
        mutability: "editable",
        emits: { update: true },
        expectedVersion: true,
      },
    },
    description:
      "mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). options.policies writes the policy on every table, and options.signInPolicies lets each organization require MFA, a passkey or single sign-on.",
    recipes: ["mfa-setup"],
  });

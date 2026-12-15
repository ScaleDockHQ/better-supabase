import type { Aal } from "../../auth/mfa.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalInstant,
  recordOf,
  textOf,
} from "../shared.ts";

/** What an organization asks of every member's session. */
export interface SignInPolicy {
  readonly organizationId: string;
  /** `aal2`: every member needs a second factor, also one without a factor. */
  readonly requiredAal: Aal;
  /** Only a passkey or security key counts. */
  readonly phishingResistant: boolean;
  /**
   * Every member signs in through one of the organization's SSO providers,
   * whatever the domain of their email address.
   */
  readonly requireSso: boolean;
  /** Whether the caller's session meets the policy. */
  readonly satisfied: boolean;
  /**
   * When the policy last changed, for `expectedVersion`. Unset while the
   * organization never set one.
   */
  readonly updatedAt: Temporal.Instant | undefined;
}

export interface SignInPolicyInput {
  readonly organizationId: string;
  /** An option left out keeps what the policy has. */
  readonly requiredAal?: Aal;
  readonly phishingResistant?: boolean;
  /** Needs the `sso` block. */
  readonly requireSso?: boolean;
  /**
   * The policy's `updatedAt` as you read it. The update is refused with a
   * `STALE_WRITE` conflict when the policy changed since (ADR 0809).
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
}

export interface Mfa {
  /** The organization's policy; `undefined` for a non-member. */
  signInPolicy(organizationId: string): AsyncResult<SignInPolicy | undefined>;
  /**
   * Changes the policy. The caller needs `sso.manage`, is a person rather than
   * an agent, and has a session that meets the new policy
   * (`SIGN_IN_POLICY_UNMET` otherwise). A stale `expectedVersion` is a
   * `STALE_WRITE` conflict.
   */
  updateSignInPolicy(input: SignInPolicyInput): AsyncResult<SignInPolicy>;
}

export interface MfaOptions extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /** The modules' schema. Default `better_supabase`. */
  readonly schema?: string;
  readonly hooks?: BlockHooks<Mfa>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

function policyOf(value: unknown): SignInPolicy {
  const row = recordOf(value, "sign_in_policy");

  return {
    organizationId: textOf(row["tenant_id"]),
    requiredAal: row["required_aal"] === "aal2" ? "aal2" : "aal1",
    phishingResistant: row["phishing_resistant"] === true,
    requireSso: row["require_sso"] === true,
    satisfied: row["satisfied"] === true,
    updatedAt: optionalInstant(row["updated_at"]),
  };
}

/**
 * The mfa block's client: the sign-in policy of an organization, for
 * `blocks.mfa.options.signInPolicies`.
 */
export function createMfa(options: MfaOptions): Mfa {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const client: Mfa = {
    signInPolicy: (organizationId) =>
      call("sign_in_policy", { tenant: organizationId }, (value) =>
        isRecord(value) ? policyOf(value) : undefined,
      ),
    updateSignInPolicy: ({
      organizationId,
      requiredAal,
      phishingResistant,
      requireSso,
      expectedVersion,
    }) =>
      call(
        "update_sign_in_policy",
        {
          tenant: organizationId,
          required_aal: requiredAal ?? null,
          phishing_resistant: phishingResistant ?? null,
          require_sso: requireSso ?? null,
          expected_version: expectedVersion?.toString() ?? null,
        },
        policyOf,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "mfa",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

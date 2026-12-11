import type { BlockTransport } from "../../core/block-transport.ts";
import type { SsfEventContext, SsfEventHandler } from "./receiver.ts";
import type { VerifiedSet } from "./set.ts";

import { blockCall } from "../shared.ts";
import { CAEP_EVENTS, RISC_EVENTS } from "./set.ts";

/** One account action a security event asks for. */
export type CaepAction = (input: {
  /** The `auth.users` id the receiver's `resolveSubject` found. */
  readonly user: string;
  /** The receiver's `tenant` option. */
  readonly tenant: string | undefined;
  readonly set: VerifiedSet;
}) => void | Promise<void>;

export interface CaepHandlersOptions {
  /**
   * Ends the user's sessions, for CAEP session-revoked and credential-change.
   * Default: `better_supabase.end_sessions` (the sessions block) through
   * `transport`.
   */
  readonly endSessions?: CaepAction;
  /**
   * Ends the user's access to the receiver's tenant, for RISC account-disabled.
   * Default: `deprovision_member` (the sso block) through `transport`, which
   * also ends their sessions when the sessions block is installed.
   */
  readonly deprovision?: CaepAction;
  /** A service-role transport for the defaults. */
  readonly transport?: BlockTransport;
  /**
   * The sso module's schema, for `deprovision_member`. Default
   * `better_supabase`.
   */
  readonly schema?: string;
}

/**
 * Handlers for the CAEP and RISC events that end access: session-revoked and
 * credential-change end the user's sessions, account-disabled deprovisions them
 * from the receiver's tenant. Pass them as `createSsfReceiver({ handlers })`
 * with `resolveSubject`. A SET whose subject resolves to no user is
 * acknowledged: it names nobody here. A failing action throws, so the SET is
 * not acknowledged and the transmitter sends it again.
 */
export function caepHandlers(
  options: CaepHandlersOptions,
): Readonly<Record<string, SsfEventHandler>> {
  const transport = options.transport;

  const needs = (what: string): never => {
    throw new TypeError(
      `caepHandlers: pass ${what} or a service-role transport for the default`,
    );
  };

  const endSessions: CaepAction =
    options.endSessions ??
    (transport === undefined
      ? needs("endSessions")
      : async ({ user }) => {
          const ended = await blockCall(transport)(
            "end_sessions",
            { p_user: user },
            () => undefined,
          );

          if (!ended.ok) {
            throw new Error(ended.error.message, { cause: ended.error });
          }
        });

  const deprovision: CaepAction =
    options.deprovision ??
    (transport === undefined
      ? needs("deprovision")
      : async ({ user, tenant }) => {
          if (tenant === undefined) {
            throw new TypeError(
              "caepHandlers: deprovisioning needs the receiver's tenant option",
            );
          }

          const removed = await blockCall(transport, options.schema)(
            "deprovision_member",
            { tenant, member: user, end_sessions: true },
            () => undefined,
          );

          if (!removed.ok) {
            throw new Error(removed.error.message, { cause: removed.error });
          }
        });

  const acting =
    (action: CaepAction): SsfEventHandler =>
    async (set: VerifiedSet, context: SsfEventContext) => {
      if (context.user === undefined) {
        return;
      }

      await action({ user: context.user, tenant: context.tenant, set });
    };

  return {
    [CAEP_EVENTS.sessionRevoked]: acting(endSessions),
    [CAEP_EVENTS.credentialChange]: acting(endSessions),
    [RISC_EVENTS.accountDisabled]: acting(deprovision),
  };
}

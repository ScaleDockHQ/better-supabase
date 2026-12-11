import type { SecurityEvent, SubjectIdentifier } from "./set.ts";
import type { EmitResult, SsfTransmitter } from "./transmitter.ts";

import { AsyncResult } from "../../core/result.ts";
import { CAEP_EVENTS, RISC_EVENTS } from "./set.ts";

/** CAEP credential types (CAEP 1.0 §3.3), plus `api-key` for an API key. */
export type CaepCredentialType =
  | "password"
  | "pin"
  | "x509"
  | "fido2-platform"
  | "fido2-roaming"
  | "fido-u2f"
  | "verifiable-credential"
  | "phone-voice"
  | "phone-sms"
  | "app"
  | "api-key";

export interface SecurityEventsBridgeOptions {
  /** The transmitter whose streams get the SETs. */
  readonly transmitter: Pick<SsfTransmitter, "emit">;
  /**
   * The SSF subject for a user id, such as `{ format: "email", email }`.
   * Default `{ format: "opaque", id }`.
   */
  readonly subject?: (
    userId: string,
  ) => SubjectIdentifier | Promise<SubjectIdentifier>;
}

/** A block event as `onBlockEvent` or an outbox consumer hands it over. */
export interface BridgedEvent {
  readonly type: string;
  readonly data: Readonly<Record<string, unknown>>;
}

/**
 * Turns account changes into CAEP and RISC SETs on the transmitter's streams of
 * the user's tenant. `handle` takes block events (`api_key.*`,
 * `support_session.*`); the other methods are for changes that record no block
 * event, such as `end_sessions`, a ban or an MFA factor change.
 */
export interface SecurityEventsBridge {
  /**
   * Emits the SET for a block event, or nothing (`undefined`) for a type it
   * does not map: `api_key.*` as credential-change, `support_session.started`
   * as session-established and `support_session.ended` as session-revoked.
   */
  handle(event: BridgedEvent): AsyncResult<EmitResult | undefined>;
  /** CAEP session-revoked: the user's sessions ended. */
  sessionsEnded(input: {
    readonly userId: string;
    readonly tenant?: string | null;
    readonly reason?: string;
  }): AsyncResult<EmitResult>;
  /** RISC account-disabled: the user was banned or deprovisioned. */
  accountDisabled(input: {
    readonly userId: string;
    readonly tenant?: string | null;
    readonly reason?: "hijacking" | "bulk-account";
  }): AsyncResult<EmitResult>;
  /** CAEP credential-change: an MFA factor or another credential changed. */
  credentialChanged(input: {
    readonly userId: string;
    readonly tenant?: string | null;
    readonly change: "create" | "revoke" | "update" | "delete";
    readonly credentialType: CaepCredentialType;
    readonly friendlyName?: string;
  }): AsyncResult<EmitResult>;
}

const seconds = (): number => Math.floor(Date.now() / 1000);

/** A bridge from account changes to `createSsfTransmitter().emit`. */
export function createSecurityEventsBridge(
  options: SecurityEventsBridgeOptions,
): SecurityEventsBridge {
  const subjectOf =
    options.subject ??
    ((id: string): SubjectIdentifier => ({ format: "opaque", id }));

  const send = (
    userId: string,
    tenant: string | null | undefined,
    event: SecurityEvent,
  ): AsyncResult<EmitResult> =>
    AsyncResult.from(async () =>
      options.transmitter.emit({
        subject: await subjectOf(userId),
        tenant: tenant ?? null,
        event,
      }),
    );

  const text = (value: unknown): string | undefined =>
    typeof value === "string" && value !== "" ? value : undefined;

  const sessionsEnded: SecurityEventsBridge["sessionsEnded"] = (input) =>
    send(input.userId, input.tenant, {
      type: CAEP_EVENTS.sessionRevoked,
      claims: {
        event_timestamp: seconds(),
        ...(input.reason === undefined
          ? {}
          : { reason_admin: { en: input.reason } }),
      },
    });

  const accountDisabled: SecurityEventsBridge["accountDisabled"] = (input) =>
    send(input.userId, input.tenant, {
      type: RISC_EVENTS.accountDisabled,
      claims: input.reason === undefined ? {} : { reason: input.reason },
    });

  const credentialChanged: SecurityEventsBridge["credentialChanged"] = (
    input,
  ) =>
    send(input.userId, input.tenant, {
      type: CAEP_EVENTS.credentialChange,
      claims: {
        event_timestamp: seconds(),
        credential_type: input.credentialType,
        change_type: input.change,
        ...(input.friendlyName === undefined
          ? {}
          : { friendly_name: input.friendlyName }),
      },
    });

  // The fields of ApiKeyEventData and SupportEventData the SETs need, read
  // one by one so an event from another version maps to nothing.
  const apiKey = (
    data: Readonly<Record<string, unknown>>,
    change: "create" | "revoke" | "update",
  ): AsyncResult<EmitResult | undefined> => {
    const userId = text(data["userId"]);
    const name = text(data["name"]);

    if (userId === undefined) {
      return AsyncResult.ok(undefined);
    }

    return credentialChanged({
      userId,
      tenant: text(data["organizationId"]) ?? null,
      change,
      credentialType: "api-key",
      ...(name === undefined ? {} : { friendlyName: name }),
    });
  };

  const support = (
    data: Readonly<Record<string, unknown>>,
    type: string,
  ): AsyncResult<EmitResult | undefined> => {
    const userId = text(data["targetUserId"]);

    if (userId === undefined) {
      return AsyncResult.ok(undefined);
    }

    return send(userId, text(data["organizationId"]) ?? null, {
      type,
      claims: { event_timestamp: seconds(), initiating_entity: "admin" },
    });
  };

  return {
    handle: (event) => {
      switch (event.type) {
        case "api_key.created": {
          return apiKey(event.data, "create");
        }

        case "api_key.rotated": {
          return apiKey(event.data, "update");
        }

        case "api_key.revoked": {
          return apiKey(event.data, "revoke");
        }

        case "support_session.started": {
          return support(event.data, CAEP_EVENTS.sessionEstablished);
        }

        case "support_session.ended": {
          return support(event.data, CAEP_EVENTS.sessionRevoked);
        }

        default: {
          return AsyncResult.ok(undefined);
        }
      }
    },
    sessionsEnded,
    accountDisabled,
    credentialChanged,
  };
}

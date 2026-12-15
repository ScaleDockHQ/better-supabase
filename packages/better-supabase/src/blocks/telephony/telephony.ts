import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { CallDirection, CallStatus } from "./events.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { problemResponse, statusProblem } from "../../core/problem.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { callListSurface } from "./lists.ts";

export type { CallDirection, CallStatus } from "./events.ts";

export type RecordingMode = "off" | "consent" | "always";

/** A phone number of an organization, in E.164 form. */
export interface PhoneNumber {
  readonly id: string;
  readonly organizationId: string;
  readonly e164: string;
  readonly label: string | undefined;
  readonly provider: string;
  readonly providerRef: string | undefined;
  /** Where the provider forwards incoming calls. */
  readonly forwardTo: string | undefined;
  /**
   * `off` keeps no recording, `consent` keeps one only for a call whose caller
   * consented, `always` keeps every recording.
   */
  readonly recordingMode: RecordingMode;
  readonly status: "active" | "disabled";
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** What `upsertNumber` takes. Leave `id` out to register a number. */
export interface PhoneNumberInput {
  readonly id?: string;
  readonly e164?: string;
  readonly label?: string | null;
  readonly provider?: string;
  readonly providerRef?: string | null;
  readonly forwardTo?: string | null;
  readonly recordingMode?: RecordingMode;
  readonly status?: "active" | "disabled";
  /**
   * The number's `updatedAt` as you read it, with `id`. The change is refused
   * with a `STALE_WRITE` conflict when the number changed since.
   */
  readonly expectedVersion?: Temporal.Instant;
}

/** One call in the log. */
export interface Call {
  readonly id: string;
  readonly organizationId: string;
  readonly direction: CallDirection;
  readonly status: CallStatus;
  readonly fromNumber: string;
  readonly toNumber: string;
  /** The organization's number the call went through. */
  readonly numberId: string | undefined;
  /** The record the call is linked to, such as a contact. */
  readonly subjectType: string | undefined;
  readonly subjectId: string | undefined;
  /** The user who took or placed the call, when known. */
  readonly userId: string | undefined;
  readonly startedAt: Temporal.Instant;
  readonly answeredAt: Temporal.Instant | undefined;
  readonly endedAt: Temporal.Instant | undefined;
  readonly durationSeconds: number | undefined;
  /** A storage path, never a URL, and only when recording was allowed. */
  readonly recordingPath: string | undefined;
  readonly recordingConsent: boolean;
  readonly transcript: string | undefined;
  readonly summary: string | undefined;
  readonly provider: string;
  readonly providerCallId: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/**
 * What `logCall` and `record` take. A call with the same `provider` and
 * `providerCallId` updates the earlier one.
 */
export interface CallInput {
  /** Default `manual`. */
  readonly provider?: string;
  /** Default a generated id. */
  readonly providerCallId?: string;
  readonly direction: CallDirection;
  /** Default `completed`, or the call's current status when it is an update. */
  readonly status?: CallStatus;
  /** The caller's number, in E.164 form. */
  readonly from: string;
  /** The called number, in E.164 form. */
  readonly to: string;
  readonly startedAt?: Temporal.Instant;
  readonly answeredAt?: Temporal.Instant;
  readonly endedAt?: Temporal.Instant;
  readonly durationSeconds?: number;
  readonly recordingPath?: string;
  readonly recordingConsent?: boolean;
  readonly transcript?: string;
  readonly summary?: string;
  /** Links the call to a record; left out, the number is matched to one. */
  readonly subjectType?: string;
  readonly subjectId?: string;
}

/** A call a provider reported, with the user the provider knows it for. */
export interface ProviderCall extends CallInput {
  readonly userId?: string;
}

/** A call placed through the provider. */
export interface DialedCall {
  readonly providerCallId: string;
}

/**
 * Your telephony provider: Twilio, Telnyx, Vonage or your own PBX. The block
 * never imports a provider SDK.
 */
export interface TelephonyProvider {
  /** Stored as the call's `provider`. */
  readonly name: string;
  /**
   * Verifies the webhook's signature and returns the calls it reports. Throw
   * for a request that is not the provider's.
   */
  parseWebhook(request: Request): Promise<readonly ProviderCall[]>;
  /** Places a call from one of the organization's numbers. */
  dial?(input: {
    readonly from: string;
    readonly to: string;
  }): Promise<DialedCall>;
}

export interface Telephony {
  /** Registers or changes a phone number. Needs `telephony.manage`. */
  upsertNumber(input: {
    organizationId: string;
    number: PhoneNumberInput;
    /**
     * Makes a retry of a registration return the first result (`idempotency`
     * option).
     */
    idempotencyKey?: string | undefined;
  }): AsyncResult<PhoneNumber>;
  /** Removes a number; its calls stay. False when there was none. */
  removeNumber(numberId: string): AsyncResult<boolean>;
  /** The organization's numbers, by number. Needs `telephony.read`. */
  numbers(input: { organizationId: string }): AsyncResult<PhoneNumber[]>;
  /** Logs a call by hand as the signed-in user. Needs `telephony.write`. */
  logCall(input: {
    organizationId: string;
    call: CallInput;
    /** Makes a retry return the first result (`idempotency` option). */
    idempotencyKey?: string | undefined;
  }): AsyncResult<Call>;
  /** Adds a summary or transcript to a call, or links or unlinks its record. */
  updateCall(input: {
    readonly callId: string;
    /**
     * The call's `updatedAt` as you read it. The change is refused with a
     * `STALE_WRITE` conflict when the call changed since.
     */
    readonly expectedVersion?: Temporal.Instant | undefined;
    readonly summary?: string | null;
    readonly transcript?: string | null;
    readonly subject?: { readonly type: string; readonly id: string } | null;
  }): AsyncResult<Call>;
  /** One call by id, or a `not_found` error. */
  get(callId: string): AsyncResult<Call>;
  /**
   * One keyset page of the organization's calls, newest first. `filters` take
   * `callDirection`, `status`, `subjectType` and `subjectId`.
   */
  page(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Call>>;
  /**
   * The values of each facet (`status`, `direction`) and how many calls hold
   * each.
   */
  facets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many calls match the page's filters. */
  count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /** The calls linked to a record, newest first. */
  callsOf(input: {
    readonly subject: { readonly type: string; readonly id: string };
    readonly limit?: number;
  }): AsyncResult<Call[]>;
  /**
   * Writes a call from a provider, idempotent on provider and call id. Without
   * `organizationId` the organization that owns the call's own number is used.
   * Service role.
   */
  record(input: {
    readonly organizationId?: string;
    readonly call: ProviderCall;
  }): AsyncResult<Call>;
  /**
   * The route handler for the provider's webhook: it asks the provider to
   * verify and parse the request, records each call and answers 200, or 400 for
   * a request the provider refuses. Service role.
   */
  webhook(request: Request): Promise<Response>;
  /**
   * Places a call through the provider and logs it as ringing, for the
   * signed-in user. Needs `telephony.write` and a provider that can `dial`.
   */
  dial(input: {
    readonly organizationId: string;
    readonly from: string;
    readonly to: string;
    readonly subject?: { readonly type: string; readonly id: string };
  }): AsyncResult<Call>;
}

export interface TelephonyOptions extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** Your provider, for `webhook` and `dial`. */
  readonly provider?: TelephonyProvider;
  /** Claims `logCall({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly hooks?: NoInfer<BlockHooks<Telephony>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

const DIRECTIONS: ReadonlySet<string> = new Set(["in", "out"]);

function directionOf(value: unknown): CallDirection {
  const text = textOf(value);

  if (!DIRECTIONS.has(text)) {
    throw new TypeError(`unknown call direction "${text}"`);
  }

  // SAFETY: checked against DIRECTIONS above.
  return text as CallDirection;
}

function numberOf(value: unknown): number | undefined {
  return value === null || value === undefined ? undefined : Number(value);
}

function phoneNumberOf(value: unknown): PhoneNumber {
  const row = recordOf(value, "phone number");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    e164: textOf(row["e164"]),
    label: optionalText(row["label"]),
    provider: textOf(row["provider"]),
    providerRef: optionalText(row["providerRef"]),
    forwardTo: optionalText(row["forwardTo"]),
    // SAFETY: the SQL check constraint keeps recording_mode to RecordingMode.
    recordingMode: textOf(row["recordingMode"]) as RecordingMode,
    status: textOf(row["status"]) === "disabled" ? "disabled" : "active",
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function callOf(value: unknown): Call {
  const row = recordOf(value, "call");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    direction: directionOf(row["direction"]),
    // SAFETY: the SQL check constraint keeps status to CallStatus.
    status: textOf(row["status"]) as CallStatus,
    fromNumber: textOf(row["fromNumber"]),
    toNumber: textOf(row["toNumber"]),
    numberId: optionalText(row["numberId"]),
    subjectType: optionalText(row["subjectType"]),
    subjectId: optionalText(row["subjectId"]),
    userId: optionalText(row["userId"]),
    startedAt: requiredInstant(row["startedAt"], "startedAt"),
    answeredAt: optionalInstant(row["answeredAt"]),
    endedAt: optionalInstant(row["endedAt"]),
    durationSeconds: numberOf(row["durationSeconds"]),
    recordingPath: optionalText(row["recordingPath"]),
    recordingConsent: row["recordingConsent"] === true,
    transcript: optionalText(row["transcript"]),
    summary: optionalText(row["summary"]),
    provider: textOf(row["provider"]),
    providerCallId: textOf(row["providerCallId"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

/** The call as the SQL takes it: instants as text, `undefined` keys left out. */
function callArgs(call: CallInput): Record<string, unknown> {
  const { startedAt, answeredAt, endedAt, ...rest } = call;

  return {
    ...rest,
    ...(startedAt === undefined ? {} : { startedAt: instantArg(startedAt) }),
    ...(answeredAt === undefined ? {} : { answeredAt: instantArg(answeredAt) }),
    ...(endedAt === undefined ? {} : { endedAt: instantArg(endedAt) }),
  };
}

const json = (
  status: number,
  body: Readonly<Record<string, unknown>>,
): Response => Response.json(body, { status });

export function createTelephony(options: TelephonyOptions): Telephony {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const calls = entityList<Call, RequiredTenantOption>({
    entity: "call",
    surface: callListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_calls",
    rowOf: (row) => callOf(row),
  });

  const client: Telephony = {
    upsertNumber: ({ organizationId, number, idempotencyKey }) => {
      const { expectedVersion, ...rest } = number;

      const sent = {
        tenant: organizationId,
        number: {
          ...rest,
          ...(expectedVersion === undefined
            ? {}
            : { expectedVersion: instantArg(expectedVersion) }),
        },
      };

      return idempotentCall({
        claims: options.idempotency,
        key: idempotencyKey,
        scope: organizationId,
        name: "upsert_phone_number",
        args: sent,
        run: () => call("upsert_phone_number", sent, (value) => value),
        decode: phoneNumberOf,
      });
    },
    removeNumber: (numberId) =>
      call(
        "delete_phone_number",
        { number: numberId },
        (value) => value === true,
      ),
    numbers: ({ organizationId }) =>
      call("list_phone_numbers", { tenant: organizationId }, (value) =>
        recordsOf(value, "list_phone_numbers").map(phoneNumberOf),
      ),
    logCall: ({ organizationId, call: input, idempotencyKey }) => {
      const sent = { tenant: organizationId, call: callArgs(input) };

      return idempotentCall({
        claims: options.idempotency,
        key: idempotencyKey,
        scope: organizationId,
        name: "log_call",
        args: sent,
        run: () => call("log_call", sent, (value) => value),
        decode: callOf,
      });
    },
    updateCall: ({ callId, expectedVersion, summary, transcript, subject }) =>
      call(
        "update_call",
        {
          call: callId,
          patch: {
            ...(expectedVersion === undefined
              ? {}
              : { expectedVersion: instantArg(expectedVersion) }),
            ...(summary === undefined ? {} : { summary }),
            ...(transcript === undefined ? {} : { transcript }),
            ...(subject === undefined
              ? {}
              : {
                  subjectType: subject?.type ?? null,
                  subjectId: subject?.id ?? null,
                }),
          },
        },
        callOf,
      ),
    get: (callId) =>
      call("get_call", { call: callId }, (value) =>
        value === null || value === undefined ? undefined : callOf(value),
      ).andThen((row) => foundOrNotFound("call", row, callId)),
    page: calls.page,
    facets: calls.facets,
    count: calls.count,
    callsOf: ({ subject, limit }) =>
      call(
        "calls_of",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          max_count: limit ?? null,
        },
        (value) => recordsOf(value, "calls_of").map(callOf),
      ),
    record: ({ organizationId, call: input }) =>
      call(
        "record_call",
        {
          tenant: organizationId ?? null,
          call: {
            ...callArgs(input),
            ...(input.userId === undefined ? {} : { userId: input.userId }),
          },
        },
        callOf,
      ),
    webhook: async (request) => {
      const { provider } = options;

      if (provider === undefined) {
        return problemResponse(
          dbError("unsupported", "createTelephony has no provider", {
            hint: "CALL_NO_PROVIDER",
          }),
        );
      }

      let events: readonly ProviderCall[];

      try {
        events = await provider.parseWebhook(request);
      } catch {
        return problemResponse(
          dbError("invalid_request", "The provider refused the request", {
            hint: "CALL_WEBHOOK_REFUSED",
          }),
        );
      }

      for (const event of events) {
        const recorded = await client.record({
          call: { ...event, provider: event.provider ?? provider.name },
        });

        if (!recorded.ok) {
          // A number no organization owns is accepted, so the provider stops.
          return recorded.error.kind === "not_found"
            ? json(202, { received: 0 })
            : statusProblem(500, { detail: "The call was not recorded." });
        }
      }

      return json(200, { received: events.length });
    },
    dial: (input) =>
      AsyncResult.from(async () => {
        const { provider } = options;

        if (provider?.dial === undefined) {
          return err(
            dbError(
              "unsupported",
              "dial needs createTelephony({ provider }) with a provider that can dial",
              { hint: "CALL_NO_DIAL" },
            ),
          );
        }

        let dialed: DialedCall;

        try {
          dialed = await provider.dial({ from: input.from, to: input.to });
        } catch (error) {
          return err(
            dbError(
              "invalid_request",
              error instanceof Error ? error.message : String(error),
              { hint: "CALL_DIAL_FAILED" },
            ),
          );
        }

        const logged = await client.logCall({
          organizationId: input.organizationId,
          call: {
            provider: provider.name,
            providerCallId: dialed.providerCallId,
            direction: "out",
            status: "ringing",
            from: input.from,
            to: input.to,
            ...(input.subject === undefined
              ? {}
              : {
                  subjectType: input.subject.type,
                  subjectId: input.subject.id,
                }),
          },
        });

        return logged.ok ? ok(logged.data) : logged;
      }),
  };

  return withBlockHooks(client, options.hooks, {
    block: "telephony",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

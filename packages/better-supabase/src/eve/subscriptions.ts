import type {
  StandardJSONSchemaV1,
  StandardSchemaV1,
} from "@standard-schema/spec";

import type {
  Outbox,
  OutboxEvent,
  RelayResult,
} from "../blocks/outbox/outbox.ts";
import type { EveSessionAuth } from "./types.ts";

import { isRecord } from "../core/guards.ts";
import { statusProblem } from "../core/problem.ts";
import { verifySharedSecret } from "../core/signatures.ts";

const CONSUMER = "eve-subscriptions";

/** The scope a session subscribes with: its tenant, and one subject when set. */
export interface SubscriptionScope {
  readonly tenant: string;
  readonly subject?: string;
}

/**
 * One app-table event the channel emits. `type` is the outbox type the table's
 * `events` trigger writes, such as `deal.updated`.
 */
export interface SupabaseSubscriptionEvent {
  readonly type: string;
  readonly description: string;
  /**
   * The table `authorization.canRead` checks. Defaults to the type's name
   * before the first dot (`deal.updated` checks `deal`).
   */
  readonly table?: string;
}

/**
 * Re-checks that the subscriber may read the row. Captured session auth is not
 * revalidated, so this runs on subscribe and again on each delivery.
 */
export interface SubscriptionAuthorization {
  canRead(input: {
    readonly principalId: string;
    readonly tenant: string;
    readonly table: string;
    readonly subject?: string;
  }): Promise<boolean> | boolean;
}

/** What `onEvent` turns one occurrence into. `null` drops it. */
export type SubscriptionFormat = (input: {
  readonly type: string;
  readonly id: string;
  readonly data: Readonly<Record<string, unknown>>;
  readonly subject?: string;
}) => string | null;

export interface SupabaseSubscriptionsOptions {
  /** `createOutbox(...)` with the service role. */
  readonly outbox: Pick<Outbox, "register" | "consume">;
  readonly events: readonly SupabaseSubscriptionEvent[];
  readonly authorization?: SubscriptionAuthorization;
  /** Replaces the default one-line message. `null` drops the occurrence. */
  readonly format?: SubscriptionFormat;
  /** Outbox consumer name. Default: `eve-subscriptions`. */
  readonly consumer?: string;
  /**
   * Bearer secret for `relayRoute`. Without it the route relays any caller, so
   * keep that route off a public URL.
   */
  readonly secret?: string;
}

type JsonValue =
  | string
  | number
  | boolean
  | null
  | JsonValue[]
  | { readonly [key: string]: JsonValue };

/** Hands one occurrence to every subscription whose scope equals `input`. */
export type EmitSubscription = (
  event: string,
  input: { readonly [key: string]: JsonValue },
  occurrence: {
    readonly id: string;
    readonly data: { readonly [key: string]: JsonValue };
  },
) => Promise<boolean>;

/**
 * The second argument of an eve channel route, as far as the relay reads it. A
 * route reaches `emit` at `experimental.subscriptions`.
 */
export interface RelayRouteInput {
  readonly experimental: {
    readonly subscriptions: { readonly emit: EmitSubscription };
  };
}

export interface SupabaseSubscriptions {
  /** `defineChannel({ experimental: { subscriptions: definition } })`. */
  readonly definition: {
    readonly catalog: readonly {
      readonly name: string;
      readonly description: string;
      readonly inputSchema: StandardSchemaV1<unknown, SubscriptionScope> &
        StandardJSONSchemaV1<unknown, SubscriptionScope>;
    }[];
    readonly onSubscribe: (input: {
      readonly auth: EveSessionAuth | null;
      readonly subscription: {
        readonly event: string;
        readonly input: Readonly<Record<string, unknown>>;
      };
    }) => Promise<{ readonly input: Readonly<Record<string, string>> }>;
    readonly onEvent: (input: {
      readonly auth: EveSessionAuth | null;
      readonly event: {
        readonly name: string;
        readonly id: string;
        readonly data: Readonly<Record<string, unknown>>;
      };
      readonly subscription: {
        readonly event: string;
        readonly input: Readonly<Record<string, unknown>>;
      };
    }) => Promise<string | null>;
  };
  /**
   * A `POST /subscriptions` channel route a cron or the outbox kick calls. List
   * it in `defineChannel({ routes })`.
   */
  readonly relayRoute: {
    readonly method: "POST";
    readonly path: "/subscriptions";
    readonly handler: (
      request: Request,
      args: RelayRouteInput,
    ) => Promise<Response>;
  };
  /** The same relay, for an eve schedule that already holds `emit`. */
  readonly relaySubscriptions: (emit: EmitSubscription) => Promise<RelayResult>;
}

const SCOPE_SCHEMA: Record<string, unknown> = {
  type: "object",
  properties: { tenant: { type: "string" }, subject: { type: "string" } },
  required: ["tenant"],
  additionalProperties: false,
};

const scopeSchema = (): StandardSchemaV1<unknown, SubscriptionScope> &
  StandardJSONSchemaV1<unknown, SubscriptionScope> => ({
  "~standard": {
    version: 1,
    vendor: "better-supabase",
    validate(value: unknown) {
      if (!isRecord(value) || typeof value["tenant"] !== "string") {
        return {
          issues: [
            { message: "Expected { tenant: string }", path: ["tenant"] },
          ],
        };
      }

      const subject = value["subject"];

      if (subject !== undefined && typeof subject !== "string") {
        return {
          issues: [{ message: "Expected a string", path: ["subject"] }],
        };
      }

      return {
        value: {
          tenant: value["tenant"],
          ...(typeof subject === "string" ? { subject } : {}),
        },
      };
    },
    jsonSchema: { input: () => SCOPE_SCHEMA, output: () => SCOPE_SCHEMA },
  },
});

const tenantOf = (auth: EveSessionAuth | null): string | undefined => {
  const tenant = auth?.attributes["tenantId"];

  return typeof tenant === "string" && tenant.length > 0 ? tenant : undefined;
};

const tableOf = (event: SupabaseSubscriptionEvent): string =>
  event.table ?? event.type.split(".")[0] ?? event.type;

const jsonValue = (value: unknown): JsonValue => {
  if (
    value === null ||
    typeof value === "string" ||
    typeof value === "boolean"
  ) {
    return value;
  }

  if (typeof value === "number") {
    return Number.isFinite(value) ? value : null;
  }

  if (Array.isArray(value)) {
    return value.map((entry: unknown) => jsonValue(entry));
  }

  if (isRecord(value)) {
    const out: { [key: string]: JsonValue } = {};

    for (const [key, entry] of Object.entries(value)) {
      out[key] = jsonValue(entry);
    }

    return out;
  }

  return null;
};

const payloadOf = (value: unknown): { readonly [key: string]: JsonValue } => {
  const parsed = jsonValue(value);

  return isRecord(parsed) ? parsed : { value: parsed };
};

/**
 * Channel subscriptions fed by the outbox. App tables that set `events` already
 * write `<base>.created`, `.updated` and `.deleted`. A session subscribes to
 * its own tenant, and the relay emits each row twice when it has a subject: eve
 * matches a scope by equality, so `{ tenant }` does not reach `{ tenant,
 * subject }`.
 */
export function supabaseSubscriptions(
  options: SupabaseSubscriptionsOptions,
): SupabaseSubscriptions {
  const consumer = options.consumer ?? CONSUMER;
  const events = new Map(options.events.map((event) => [event.type, event]));
  let registered: Promise<void> | undefined;

  const ensure = (): Promise<void> => {
    registered ??= options.outbox
      .register({ consumer, types: [...events.keys()] })
      .then((result) => {
        if (!result.ok) {
          registered = undefined;
          throw new Error(result.error.message);
        }
      })
      .catch((error: unknown) => {
        registered = undefined;
        throw error;
      });

    return registered;
  };

  const deliver = async (emit: EmitSubscription): Promise<RelayResult> => {
    await ensure();

    return options.outbox.consume({
      consumer,
      handler: async (batch) => {
        for (const event of batch) {
          await emitEvent(emit, event, events);
        }
      },
    });
  };

  const definition: SupabaseSubscriptions["definition"] = {
    catalog: options.events.map((event) => ({
      name: event.type,
      description: event.description,
      inputSchema: scopeSchema(),
    })),
    async onSubscribe({ auth, subscription }) {
      const tenant = tenantOf(auth);

      if (tenant === undefined) {
        throw new Error("A subscription needs a tenant.");
      }

      const asked = subscription.input["tenant"];

      if (typeof asked === "string" && asked !== tenant) {
        throw new Error("You can only subscribe to your own tenant.");
      }

      const subject = subscription.input["subject"];
      const scope: Record<string, string> = { tenant };

      if (typeof subject === "string") {
        scope["subject"] = subject;
      }

      const event = events.get(subscription.event);

      if (
        options.authorization !== undefined &&
        event !== undefined &&
        !(await options.authorization.canRead({
          principalId: auth?.principalId ?? "",
          tenant,
          table: tableOf(event),
          ...(scope["subject"] === undefined
            ? {}
            : { subject: scope["subject"] }),
        }))
      ) {
        throw new Error("You cannot read this subject.");
      }

      return { input: scope };
    },
    async onEvent({ auth, event, subscription }) {
      const tenant = tenantOf(auth);
      const scopeTenant = subscription.input["tenant"];

      if (tenant === undefined || scopeTenant !== tenant) {
        return null;
      }

      const configured = events.get(subscription.event);
      const subject = subscription.input["subject"];

      if (
        options.authorization !== undefined &&
        configured !== undefined &&
        !(await options.authorization.canRead({
          principalId: auth?.principalId ?? "",
          tenant,
          table: tableOf(configured),
          ...(typeof subject === "string" ? { subject } : {}),
        }))
      ) {
        return null;
      }

      const data = isRecord(event.data) ? event.data : {};

      const message =
        options.format === undefined
          ? defaultMessage(event.name, event.id, subject)
          : options.format({
              type: event.name,
              id: event.id,
              data,
              ...(typeof subject === "string" ? { subject } : {}),
            });

      return message !== null && message.length > 0 ? message : null;
    },
  };

  return {
    definition,
    relaySubscriptions: deliver,
    relayRoute: {
      method: "POST",
      path: "/subscriptions",
      async handler(request, args) {
        if (
          options.secret !== undefined &&
          !verifySharedSecret(request, options.secret)
        ) {
          return statusProblem(401, {
            detail: "The shared secret is not accepted.",
          });
        }

        await deliver(args.experimental.subscriptions.emit);

        return new Response(null, { status: 204 });
      },
    },
  };
}

const defaultMessage = (name: string, id: string, subject: unknown): string =>
  `${name} ${typeof subject === "string" && subject.length > 0 ? subject : id}`;

async function emitEvent(
  emit: EmitSubscription,
  event: OutboxEvent,
  events: ReadonlyMap<string, SupabaseSubscriptionEvent>,
): Promise<void> {
  if (event.tenant === null || !events.has(event.type)) {
    return;
  }

  const data = payloadOf(event.payload);
  const occurrence = { id: event.id, data };
  const tenant = { tenant: event.tenant };

  await emit(event.type, tenant, occurrence);

  if (event.subject !== null && event.subject.length > 0) {
    await emit(
      event.type,
      { tenant: event.tenant, subject: event.subject },
      occurrence,
    );
  }
}

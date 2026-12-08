import type { BlockTransport } from "../core/block-transport.ts";
import type {
  AuthorizationHooks,
  Subscriber,
  SubscriberEvent,
  SubscriberPolicy,
} from "../core/contracts/authorization-hooks.ts";
import type { DbError } from "../core/errors.ts";
import type { Result } from "../core/result.ts";
import type { TemplateValues } from "../core/template.ts";
import type { EventSchemas, TopicEvent, TopicPayload } from "./topic.ts";

import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { allowedSubscribers } from "./subscribers.ts";

export interface TopicFanOutOptions<
  P extends string,
  E extends EventSchemas,
  K extends TopicEvent<E>,
  S extends Subscriber,
> {
  readonly subscribers: readonly S[];
  /**
   * The topic values of one subscriber, e.g. `(s) => ({ userId: s.principal
   * })`.
   */
  readonly values: (subscriber: S) => TemplateValues<P>;
  readonly event: K;
  readonly payload: TopicPayload<E, K>;
  /** What the subscriber policy reads about the event. */
  readonly source: SubscriberEvent;
  /**
   * Defaults to the topic's `subscribers`, then
   * `server.authorization.delivery.subscribers`. With `server.authorization`
   * and none of them, an event with a `subject` goes to no one
   * (`REALTIME_SUBSCRIBER_POLICY_REQUIRED`); pass `subjectReaders(transport)`.
   */
  readonly policy?: SubscriberPolicy;
  readonly server?: { readonly authorization?: AuthorizationHooks | undefined };
  /**
   * Sends through `broadcast_many` from the realtime-tables module, one
   * statement per batch, instead of one HTTP request per subscriber:
   * `sqlTransport(postgres.asService())`, or `rpcTransport(admin, { schema })`
   * when the function's schema is exposed. Only the service role may call it.
   * Without it each subscriber gets its own `send`, because realtime-js has no
   * method for the batch broadcast route (supabase/supabase-js#3045).
   */
  readonly transport?: BlockTransport;
  /** The schema of `broadcast_many`. Defaults to `better_supabase`. */
  readonly schema?: string;
  /** How a transport paces its batches. */
  readonly batch?: FanOutBatch;
}

/**
 * Batches for a fan-out through a transport. Realtime counts each message once
 * when it arrives and once per subscriber it reaches against the project's
 * messages per second (100 on the Free plan and the local stack), averaged over
 * a minute; past it Realtime drops every broadcast of the project until the
 * average falls. The default, 40 messages a second, stays under 100 with one
 * subscriber per topic. Raise `size` on a plan with a higher limit.
 */
export interface FanOutBatch {
  /** Messages per statement. Defaults to 40. */
  readonly size?: number;
  /** The wait between statements, in ms. Defaults to 1000. */
  readonly pauseMs?: number;
}

/** See `FanOutBatch`; measured on a local stack (`realtime.mdx`, Fan-out). */
/** The realtime-tables function a fan-out with a transport calls. */
export const BROADCAST_MANY = "broadcast_many";

const FAN_OUT_BATCH = { size: 40, pauseMs: 1000 } as const;

/**
 * One statement's send for a batch of subscribers. It answers with the ones it
 * left out and why; the rest were sent.
 */
export interface BulkSend<S> {
  readonly batch: FanOutBatch | undefined;
  readonly send: (
    subscribers: readonly S[],
  ) => PromiseLike<Result<FanOutResult<S>["failed"]>>;
}

export interface FanOutResult<S> {
  readonly sent: readonly S[];
  /** Left out by the subscriber policy. */
  readonly skipped: readonly S[];
  /** Sends that failed, with their error. */
  readonly failed: readonly {
    readonly subscriber: S;
    readonly error: DbError;
  }[];
}

/**
 * Runs the policy, then `send` for each subscriber it keeps, one at a time, or
 * `bulk.send` for each batch of them.
 */
export function fanOutTopic<S extends Subscriber>(
  fallback: SubscriberPolicy | undefined,
  options: {
    readonly subscribers: readonly S[];
    readonly source: SubscriberEvent;
    readonly policy?: SubscriberPolicy;
    readonly server?: {
      readonly authorization?: AuthorizationHooks | undefined;
    };
  },
  send: (subscriber: S) => PromiseLike<Result<void>>,
  bulk?: BulkSend<S>,
): AsyncResult<FanOutResult<S>> {
  return AsyncResult.from(async () => {
    const size = bulk?.batch?.size ?? FAN_OUT_BATCH.size;
    const pauseMs = bulk?.batch?.pauseMs ?? FAN_OUT_BATCH.pauseMs;

    if (!Number.isInteger(size) || size < 1 || !(pauseMs >= 0)) {
      return err(
        dbError(
          "invalid_request",
          "fanOut batch.size must be a positive integer and batch.pauseMs at least 0",
        ),
      );
    }

    const policy =
      options.policy ??
      fallback ??
      options.server?.authorization?.delivery?.subscribers;

    if (
      policy === undefined &&
      options.server?.authorization !== undefined &&
      typeof options.source.subject === "string"
    ) {
      return err(
        dbError(
          "forbidden",
          "An event with a subject needs a subscriber policy under an authorization provider, such as subjectReaders(transport)",
          { hint: "REALTIME_SUBSCRIBER_POLICY_REQUIRED" },
        ),
      );
    }

    const checked = await allowedSubscribers(
      policy,
      options.source,
      options.subscribers,
    );

    if (!checked.ok) {
      return err(
        dbError(
          "forbidden",
          "The subscriber policy failed, so the event went to no one",
          { hint: "REALTIME_SUBSCRIBER_POLICY_FAILED" },
        ),
      );
    }

    const allowed = new Set(checked.allowed);
    const sent: S[] = [];
    const failed: { subscriber: S; error: DbError }[] = [];

    if (bulk === undefined) {
      for (const subscriber of checked.allowed) {
        const result = await send(subscriber);

        if (result.ok) {
          sent.push(subscriber);
        } else {
          failed.push({ subscriber, error: result.error });
        }
      }
    } else {
      for (let start = 0; start < checked.allowed.length; start += size) {
        if (start > 0 && pauseMs > 0) {
          await sleep(pauseMs);
        }

        const batch = checked.allowed.slice(start, start + size);
        const result = await bulk.send(batch);

        if (result.ok) {
          const left = new Set(result.data.map((each) => each.subscriber));
          sent.push(...batch.filter((subscriber) => !left.has(subscriber)));
          failed.push(...result.data);
        } else {
          failed.push(
            ...batch.map((subscriber) => ({ subscriber, error: result.error })),
          );
        }
      }
    }

    return ok({
      sent,
      skipped: options.subscribers.filter(
        (subscriber) => !allowed.has(subscriber),
      ),
      failed,
    });
  });
}

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

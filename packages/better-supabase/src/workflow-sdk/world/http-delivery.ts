import type { QueuePrefix } from "@workflow/world";

import type { Logger } from "../../core/logger.ts";
import type { WorkflowDeliveryMode } from "../../sql/modules/workflow-sdk.ts";
import type {
  ClaimedJob,
  DeadLetter,
  StoredMessage,
  SupabaseWorldOptions,
} from "./types.ts";

import { signDelivery, verifyDelivery } from "./crypto.ts";
import { routeUrl } from "./env.ts";
import {
  backoffSeconds,
  byPrefix,
  deliveryProblem,
  isStoredMessage,
  runIdOf,
} from "./messages.ts";
import { JOB_HEADER, SIGNATURE_HEADER } from "./types.ts";
import { timeoutOf } from "./vercel-delivery.ts";

export type RouteHandler = (req: Request) => Promise<Response>;

export interface HttpDeliveryOptions {
  readonly delivery: WorkflowDeliveryMode;
  readonly queueName: string;
  /** Seconds a claimed job is leased for. */
  readonly lease: number;
  /** Seconds the flow route has to answer. */
  readonly deliveryTimeout: number;
  readonly allowUnsigned: boolean;
  readonly logger: Logger;
  readonly onDeadLetter: SupabaseWorldOptions["onDeadLetter"];
  /** The handlers and routes registered in this process, by queue prefix. */
  readonly handlers: ReadonlyMap<QueuePrefix, RouteHandler>;
  readonly routes: ReadonlyMap<QueuePrefix, string>;
  readonly call: <T>(fn: string, args: readonly unknown[]) => Promise<T[]>;
  readonly store: (
    message: StoredMessage,
    delaySeconds: number | undefined,
  ) => Promise<void>;
  readonly clearWake: (message: StoredMessage) => Promise<void>;
  readonly flowUrl: () => string;
  readonly deliverySecret: () => Promise<string | undefined>;
  readonly extraHeaders: () => Promise<Readonly<Record<string, string>>>;
}

export interface HttpDelivery {
  deadLetter(info: DeadLetter): Promise<void>;
  headers(
    message: StoredMessage,
    attempt: number,
    deliveryCount: number,
  ): Headers;
  /** Posts a claimed job to its handler or route and settles it. */
  deliver(job: ClaimedJob): Promise<void>;
  /** Checks a delivery's signature, runs `inner` and settles the job. */
  handler(inner: RouteHandler): RouteHandler;
}

/**
 * Poll and pg_net delivery: posts a claimed job to the flow route, and settles
 * it in the queue from the route's answer.
 */
export function createHttpDelivery(options: HttpDeliveryOptions): HttpDelivery {
  const {
    delivery,
    queueName,
    lease,
    deliveryTimeout,
    allowUnsigned,
    logger,
    handlers,
    routes,
    call,
    store,
    clearWake,
    flowUrl,
    deliverySecret,
    extraHeaders,
  } = options;

  const complete = (id: string, attempts: number): Promise<unknown> =>
    call("complete_job", [queueName, id, attempts]);

  const fail = async (
    id: string,
    attempts: number,
    error: string,
    attempt: number,
    message?: StoredMessage,
  ): Promise<void> => {
    const [row] = await call<{ fail_job: string | null }>("fail_job", [
      queueName,
      id,
      attempts,
      error.slice(0, 2000),
      backoffSeconds(attempt),
    ]);

    if (row?.fail_job === "dead") {
      await deadLetter({
        jobId: id,
        attempts,
        error,
        queueName: message?.queueName ?? queueName,
        ...(message === undefined
          ? {}
          : { messageId: message.messageId, runId: runIdOf(message) }),
      });
    }
  };

  /**
   * Tells `onDeadLetter` that a message gave up; the hook can't fail a
   * delivery.
   */
  const deadLetter = async (info: DeadLetter): Promise<void> => {
    logger.error("A workflow message was dead-lettered", { ...info });

    try {
      await options.onDeadLetter?.(info);
    } catch (cause) {
      logger.error("onDeadLetter threw", { error: cause });
    }
  };

  const heartbeat = (id: string, attempts: number): (() => void) => {
    const timer = setInterval(
      () => {
        void call("extend_job_lease", [queueName, id, attempts, lease]).catch(
          () => undefined,
        );
      },
      Math.max(1000, (lease * 1000) / 2),
    );

    return () => {
      clearInterval(timer);
    };
  };

  /** Settles a delivered job from the flow route's response. */
  const settle = async (
    job: { readonly id: string; readonly attempts: number },
    message: StoredMessage,
    attempt: number,
    status: number,
    text: string,
  ): Promise<void> => {
    if (status < 200 || status >= 300) {
      await fail(
        job.id,
        job.attempts,
        `Flow route answered ${String(status)}: ${text}`,
        attempt,
        message,
      );

      return;
    }

    const timeoutSeconds = timeoutOf(text);

    if (timeoutSeconds !== undefined) {
      // A continuation starts `attempt` over, as world-postgres does for
      // everything but a spec 9 orchestrator message: core fails a run past
      // 48 deliveries of one message, and a long run hops far more often.
      await store({ ...message, attempt: 1 }, timeoutSeconds);
    }

    await complete(job.id, job.attempts);

    if (timeoutSeconds === undefined) {
      await clearWake(message);
    }
  };

  const deliveryHeaders = (
    message: StoredMessage,
    attempt: number,
    deliveryCount: number,
  ): Headers => {
    const headers = new Headers(message.headers);
    headers.set("content-type", "application/json");
    headers.set("x-vqs-queue-name", message.queueName);
    headers.set("x-vqs-message-id", message.messageId);
    headers.set("x-vqs-message-attempt", String(attempt));
    headers.set("x-vqs-message-delivery-count", String(deliveryCount));

    if (message.createdAt === undefined) {
      headers.delete("x-vqs-message-created-at");
    } else {
      headers.set("x-vqs-message-created-at", message.createdAt);
    }

    headers.delete(JOB_HEADER);
    headers.delete(SIGNATURE_HEADER);

    return headers;
  };

  /**
   * Sends a message to the handler registered for its prefix in this process,
   * else to its registered route, else to the flow route.
   */
  const post = (
    queueName: string,
    init: RequestInit & { readonly signal: AbortSignal },
  ): Promise<Response> => {
    const handler = byPrefix(handlers, queueName);

    if (handler !== undefined) {
      return handler(new Request(flowUrl(), init));
    }

    const route = byPrefix(routes, queueName);

    return fetch(
      route === undefined ? flowUrl() : routeUrl(route, flowUrl()),
      init,
    );
  };

  const deliver = async (job: ClaimedJob): Promise<void> => {
    const payload = job.message.payload;

    if (!isStoredMessage(payload)) {
      await fail(job.id, job.attempts, "Not a workflow message", 99);

      return;
    }

    const attempt = payload.attempt + job.attempts - 1;
    const body = Buffer.from(payload.body, "base64");
    const headers = deliveryHeaders(payload, attempt, job.attempts);

    for (const [name, value] of Object.entries(await extraHeaders())) {
      if (!headers.has(name)) {
        headers.set(name, value);
      }
    }

    const beat = heartbeat(job.id, job.attempts);
    const controller = new AbortController();

    const timer = setTimeout(() => {
      controller.abort(
        new Error(
          `The flow route did not answer within ${String(deliveryTimeout)} seconds`,
        ),
      );
    }, deliveryTimeout * 1000);

    const stop = (): void => {
      clearTimeout(timer);
      beat();
    };

    controller.signal.addEventListener("abort", stop, { once: true });

    try {
      const secret = await deliverySecret();

      if (secret !== undefined) {
        headers.set(
          SIGNATURE_HEADER,
          await signDelivery(secret, "", body.toString("utf-8")),
        );
      }

      const response = await post(payload.queueName, {
        method: "POST",
        headers,
        body,
        signal: controller.signal,
      });

      const text = await response.text();
      stop();
      await settle(job, payload, attempt, response.status, text);
    } catch (cause) {
      stop();
      await fail(
        job.id,
        job.attempts,
        cause instanceof Error ? cause.message : String(cause),
        attempt,
        payload,
      );
    }
  };

  const handler =
    (inner: RouteHandler): RouteHandler =>
    async (req) => {
      const job = req.headers.get(JOB_HEADER);
      let secret: string | undefined;

      try {
        secret = await deliverySecret();
      } catch {
        return deliveryProblem(
          "network",
          "The workflow delivery secret could not be read from Vault",
        );
      }

      if (job === null) {
        if (secret === undefined && delivery === "poll") {
          if (allowUnsigned) {
            return inner(req);
          }

          return deliveryProblem(
            "unauthorized",
            "Unsigned workflow delivery: set WORKFLOW_DELIVERY_SECRET or the Vault secret workflow_delivery_secret",
          );
        }

        const text = await req.text();

        if (
          secret === undefined ||
          !(await verifyDelivery(
            secret,
            req.headers.get(SIGNATURE_HEADER),
            "",
            text,
          ))
        ) {
          return deliveryProblem("unauthorized", "Unsigned workflow delivery");
        }

        return inner(
          new Request(req.url, {
            method: "POST",
            headers: req.headers,
            body: text,
          }),
        );
      }

      const text = await req.text();

      if (
        secret === undefined ||
        !(await verifyDelivery(
          secret,
          req.headers.get(SIGNATURE_HEADER),
          job,
          text,
        ))
      ) {
        return deliveryProblem(
          "unauthorized",
          "Bad workflow delivery signature",
        );
      }

      const [jobQueue, id, readCount] = job.split(":");
      const attempts = Number(readCount);
      let payload: unknown;

      try {
        payload = JSON.parse(text);
      } catch {
        payload = undefined;
      }

      if (
        jobQueue !== queueName ||
        id === undefined ||
        !/^\d+$/.test(id) ||
        !Number.isInteger(attempts) ||
        !isStoredMessage(payload)
      ) {
        return deliveryProblem(
          "invalid_request",
          "Malformed workflow delivery",
        );
      }

      const claimed = { id, attempts };
      const attempt = payload.attempt + attempts - 1;
      const stop = heartbeat(id, attempts);

      try {
        const response = await inner(
          new Request(req.url, {
            method: "POST",
            headers: deliveryHeaders(payload, attempt, attempts),
            body: Buffer.from(payload.body, "base64"),
          }),
        );

        const answer = await response.text();
        await settle(claimed, payload, attempt, response.status, answer);

        return new Response(answer, {
          status: response.status,
          headers: response.headers,
        });
      } catch (cause) {
        await fail(
          id,
          attempts,
          cause instanceof Error ? cause.message : String(cause),
          attempt,
          payload,
        ).catch(() => undefined);
        throw cause;
      } finally {
        stop();
      }
    };

  return { deadLetter, headers: deliveryHeaders, deliver, handler };
}

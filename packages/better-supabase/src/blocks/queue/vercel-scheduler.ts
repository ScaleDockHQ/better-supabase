import type { DbError } from "../../core/errors.ts";
import type {
  QueueMessageBody,
  ScheduleProvider,
  StoredSchedule,
} from "./backends.ts";

import { nextCronRun } from "../../core/cron.ts";
import { DbException, dbError, dbErrorOfStatus } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { temporal } from "../../core/temporal-required.ts";
import { nowInstant } from "../../core/temporal.ts";
import { errorText } from "../shared.ts";
import { vercelTopicOf } from "./vercel-queue.ts";
import {
  vercelCronOf,
  vercelNamespaceOf,
  vercelScheduleNameFrom,
  vercelScheduleNameOf,
} from "./vercel-schedules.ts";

/** A schedule's expression in Vercel Schedules. */
export type VercelScheduleExpression =
  | { readonly type: "cron"; readonly cron: string }
  | { readonly type: "single"; readonly at: string };

/** What the scheduler reads of a `Schedule` from `@vercel/schedules`. */
export interface VercelSchedule {
  readonly name: string;
  readonly namespace: string;
  readonly expression: VercelScheduleExpression;
  readonly timezone: string;
  readonly target: { readonly type: string; readonly topic?: string };
  readonly source: string;
  readonly createdAt: number;
  /** Absent in clients that predate `enable` and `disable`. */
  readonly state?: "active" | "inactive";
}

/** The arguments of `create` and `update`, as `@vercel/schedules` takes them. */
export interface VercelScheduleWrite {
  readonly name: string;
  readonly namespace?: string;
  readonly expression: VercelScheduleExpression;
  readonly timezone?: string;
  readonly jitter?: number;
  readonly target: { readonly topic: string };
  readonly payload?: unknown;
}

/**
 * The part of `Schedules` (or a `SchedulesClient`) from `@vercel/schedules` the
 * scheduler calls, typed structurally so the package stays an optional peer.
 */
export interface VercelSchedulesClient {
  create(params: VercelScheduleWrite): PromiseLike<VercelSchedule>;
  update(params: VercelScheduleWrite): PromiseLike<VercelSchedule>;
  delete(params: {
    readonly name: string;
    readonly namespace?: string;
  }): PromiseLike<unknown>;
  /** The next five are optional so a client without them still fits. */
  get?(params: {
    readonly name: string;
    readonly namespace?: string;
  }): PromiseLike<VercelSchedule>;
  getPayload?(params: {
    readonly name: string;
    readonly namespace?: string;
  }): PromiseLike<unknown>;
  enable?(params: {
    readonly name: string;
    readonly namespace?: string;
    readonly until?: number;
  }): PromiseLike<unknown>;
  disable?(params: {
    readonly name: string;
    readonly namespace?: string;
  }): PromiseLike<unknown>;
  invoke?(params: {
    readonly name: string;
    readonly namespace?: string;
  }): PromiseLike<unknown>;
  list(params?: {
    readonly namespace?: string;
    readonly cursor?: string;
    readonly limit?: number;
  }): PromiseLike<{
    readonly data: readonly VercelSchedule[];
    readonly cursor: string | null;
  }>;
}

/**
 * The payload of a dynamic schedule `vercelScheduler` writes: the job body
 * `vercelQueueRoute` reads, plus what the bridge route needs.
 */
export interface VercelScheduleBody extends QueueMessageBody {
  /** The schedule name as `jobs.schedule` took it. */
  readonly name: string;
  /** The queue the run goes to. */
  readonly queue: string;
  readonly probe?: string;
}

export interface VercelSchedulerOptions {
  /**
   * The Vercel Queues topic every run publishes to, read by
   * `vercelScheduleBridgeRoute`, which checks the probe and enqueues the run on
   * a Supabase queue. Without it a run publishes to its job's topic
   * (`vercelTopicOf(queue)`), which only a Vercel Queues backend reads.
   */
  readonly bridge?: string;
  /** Minutes Vercel spreads each run over, 1 to 15. Default: the plan's. */
  readonly jitter?: number;
  /**
   * The namespace of schedules without a tenant. Default `better-supabase`,
   * apart from the `default` namespace that static schedules use.
   */
  readonly namespace?: string;
  /** Fills each listed schedule's next run. */
  readonly now?: () => Temporal.Instant;
}

const MAX_PAYLOAD = 16 * 1024;
const PAGE = 100;

const INVALID = new Set([
  "bad_request",
  "invalid_cron_expression",
  "invalid_jitter",
  "jitter_exceeds_cadence",
  "payload_too_large",
  "schedule_type_change_not_allowed",
  "static_schedule",
]);

/** A `SchedulesApiError` as the scheduler reads it. */
interface ApiError {
  readonly status: number;
  readonly code?: string;
  readonly message: string;
  readonly retryAfter?: number;
}

function apiErrorOf(cause: unknown): ApiError | undefined {
  return !(cause instanceof DbException) &&
    isRecord(cause) &&
    typeof cause["status"] === "number" &&
    typeof cause["message"] === "string"
    ? {
        status: cause["status"],
        message: cause["message"],
        ...(typeof cause["code"] === "string" ? { code: cause["code"] } : {}),
        ...(typeof cause["retryAfter"] === "number"
          ? { retryAfter: cause["retryAfter"] }
          : {}),
      }
    : undefined;
}

const codeOf = (cause: unknown): string | undefined => apiErrorOf(cause)?.code;

/**
 * The `DbError` for a `SchedulesApiError`: `rate_limited` keeps `retryAfter`, a
 * static schedule, an invalid cron or a payload past 16 KB is
 * `invalid_request`, and the rest follow the HTTP status.
 */
export function vercelSchedulesErrorOf(cause: unknown): DbError | undefined {
  const api = apiErrorOf(cause);

  if (api === undefined) {
    return undefined;
  }

  const message = `Vercel Schedules: ${api.message}`;
  const code = api.code;

  if (code === "rate_limited") {
    return dbError("rate_limited", message, {
      code,
      ...(api.retryAfter === undefined ? {} : { retryAfter: api.retryAfter }),
    });
  }

  if (code === "service_unavailable") {
    return dbError("network", message, {
      code,
      ...(api.retryAfter === undefined ? {} : { retryAfter: api.retryAfter }),
    });
  }

  if (code !== undefined && INVALID.has(code)) {
    return dbError("invalid_request", message, { code });
  }

  if (code === "feature_blocked" || code === "schedule_limit_exceeded") {
    return dbError("quota_exceeded", message, { code });
  }

  if (code === "schedule_already_exists") {
    return dbError("conflict", message, { code });
  }

  return dbErrorOfStatus(
    api.status,
    message,
    code === undefined ? {} : { code },
  );
}

/** The wall-clock minute of `at` in `timeZone`, rounded up: `YYYY-MM-DDTHH:mm`. */
function localMinute(at: Temporal.Instant, timeZone: string): string {
  const exact = at.toZonedDateTimeISO(timeZone);

  const whole =
    exact.second === 0 &&
    exact.millisecond === 0 &&
    exact.microsecond === 0 &&
    exact.nanosecond === 0;

  return (whole ? exact : exact.add({ minutes: 1 }))
    .toPlainDateTime()
    .toString({ smallestUnit: "minute" });
}

function instantOfLocal(at: string, timeZone: string): Temporal.Instant {
  return temporal()
    .PlainDateTime.from(at)
    .toZonedDateTime(timeZone)
    .toInstant();
}

/** A client method the scheduler needs, or an `invalid_request`. */
function need<F>(feature: string, method: F | undefined): F {
  if (method === undefined) {
    throw invalid(
      `${feature} needs a @vercel/schedules client with get, enable, disable and invoke`,
    );
  }

  return method;
}

/** Rethrows a `SchedulesApiError` as a `DbException`, anything else as it is. */
function rethrow(cause: unknown): never {
  const error = vercelSchedulesErrorOf(cause);

  throw error === undefined ? cause : new DbException(error);
}

const invalid = (message: string): DbException =>
  new DbException(dbError("invalid_request", message));

function isSchedulePayload(value: unknown): value is { json(): unknown } {
  return isRecord(value) && typeof value["json"] === "function";
}

async function decodeScheduleBody(
  raw: unknown,
): Promise<Record<string, unknown> | undefined> {
  let decoded: unknown = raw;

  if (isSchedulePayload(raw)) {
    try {
      decoded = await raw.json();
    } catch {
      return undefined;
    }
  }

  return isRecord(decoded) ? decoded : undefined;
}

/**
 * Vercel Schedules as the scheduler of `createQueue`: each queue schedule is a
 * dynamic schedule whose payload is the job body. Pass `Schedules` from
 * `@vercel/schedules`. A tenant's schedules live in its own namespace
 * (`vercelNamespaceOf`), the rest in `options.namespace`. Without `bridge` runs
 * publish to the job's topic, so the queue must be Vercel Queues and a schedule
 * can't name a probe; with `bridge` they publish to that topic, for
 * `vercelScheduleBridgeRoute`. When the client provides `getPayload`,
 * `listSchedules` and `getSchedule` fetch and decode the stored body
 * (`SchedulePayload.json()` or a raw object) for each matched dynamic schedule
 * so `queue`, `probe` and `payload` are populated and `ensureSchedules` makes
 * zero writes when nothing changed.
 */
export function vercelScheduler(
  client: VercelSchedulesClient,
  options: VercelSchedulerOptions = {},
): ScheduleProvider {
  const home = options.namespace ?? "better-supabase";
  const now = options.now ?? nowInstant;

  if (options.bridge !== undefined) {
    vercelTopicOf(options.bridge);
  }

  const namespaceOf = async (tenant: string | undefined): Promise<string> => {
    if (tenant === undefined) {
      return home;
    }

    const namespace = await vercelNamespaceOf(tenant);

    if (namespace === home) {
      throw invalid(
        `The tenant "${tenant}" maps to the namespace of schedules without a tenant; pass vercelScheduler another namespace`,
      );
    }

    return namespace;
  };

  const write = async (params: VercelScheduleWrite): Promise<void> => {
    try {
      await client.update(params);

      return;
    } catch (cause) {
      if (codeOf(cause) !== "not_found") {
        rethrow(cause);
      }
    }

    try {
      await client.create(params);
    } catch (cause) {
      if (codeOf(cause) !== "schedule_already_exists") {
        rethrow(cause);
      }

      // Another writer created it between the update and the create.
      await client.update(params).then(undefined, rethrow);
    }
  };

  const page = async (namespace: string, cursor: string | undefined) => {
    try {
      return await client.list({
        namespace,
        limit: PAGE,
        ...(cursor === undefined ? {} : { cursor }),
      });
    } catch (cause) {
      return rethrow(cause);
    }
  };

  async function* each(namespace: string): AsyncGenerator<VercelSchedule> {
    let cursor: string | undefined;

    do {
      const listed = await page(namespace, cursor);

      yield* listed.data;
      cursor = listed.cursor ?? undefined;
    } while (cursor !== undefined);
  }

  const payloadOf = async (
    encodedName: string,
    namespace: string,
  ): Promise<
    | {
        readonly payload?: unknown;
        readonly queue?: string;
        readonly probe?: string;
      }
    | undefined
  > => {
    if (client.getPayload === undefined) {
      return undefined;
    }

    try {
      const raw = await client.getPayload({ name: encodedName, namespace });
      const body = await decodeScheduleBody(raw);

      if (body === undefined) {
        return undefined;
      }

      return {
        ...("payload" in body ? { payload: body["payload"] } : {}),
        ...(typeof body["queue"] === "string" ? { queue: body["queue"] } : {}),
        ...(typeof body["probe"] === "string" ? { probe: body["probe"] } : {}),
      };
    } catch (cause) {
      const code = codeOf(cause);

      if (code === "not_found" || code === "payload_not_found") {
        return undefined;
      }

      return rethrow(cause);
    }
  };

  const storedOf = (
    schedule: VercelSchedule,
    name: string,
    tenant: string | undefined,
    storedBody?: {
      readonly payload?: unknown;
      readonly queue?: string;
      readonly probe?: string;
    },
  ): StoredSchedule => {
    const once = schedule.expression.type === "single";

    const cron =
      schedule.expression.type === "cron" ? schedule.expression.cron : "";

    let nextRun: Temporal.Instant | null = null;

    try {
      nextRun =
        schedule.expression.type === "single"
          ? instantOfLocal(schedule.expression.at, schedule.timezone)
          : nextCronRun(cron, schedule.timezone, now());
    } catch {
      nextRun = null;
    }

    const topic = schedule.target.topic;

    return {
      name,
      cron,
      timeZone: schedule.timezone,
      queue:
        storedBody?.queue ??
        (options.bridge === undefined && topic !== undefined ? topic : null),
      tenant: tenant ?? null,
      nextRun,
      lastRun: null,
      leasedUntil: null,
      createdAt: temporal().Instant.fromEpochMilliseconds(schedule.createdAt),
      probe: storedBody?.probe ?? null,
      once,
      ...(storedBody === undefined || !("payload" in storedBody)
        ? {}
        : { payload: storedBody.payload }),
      ...(schedule.state === undefined
        ? {}
        : { enabled: schedule.state === "active" }),
    };
  };

  const identity = async (name: string, tenant: string | undefined) => ({
    name: await vercelScheduleNameOf(name),
    namespace: await namespaceOf(tenant),
  });

  /** `false` for a missing schedule, `true` once `call` returned. */
  const found = async (call: () => Promise<void>): Promise<boolean> => {
    try {
      await call();

      return true;
    } catch (cause) {
      if (codeOf(cause) === "not_found") {
        return false;
      }

      return rethrow(cause);
    }
  };

  const writeSchedule = async (
    name: string,
    expression: VercelScheduleExpression,
    queue: string,
    payload: unknown,
    timeZone: string,
    tenant: string | undefined,
    probe: string | undefined,
  ): Promise<void> => {
    if (probe !== undefined && options.bridge === undefined) {
      throw invalid(
        `The schedule "${name}" names the probe ${probe}, but a Vercel schedule that publishes to the job's topic runs without asking the database. Pass vercelScheduler(client, { bridge }) with vercelScheduleBridgeRoute, or use the drain scheduler`,
      );
    }

    const body: VercelScheduleBody = {
      payload: payload ?? {},
      max_attempts: 5,
      name,
      queue,
      ...(probe === undefined ? {} : { probe }),
    };

    if (new TextEncoder().encode(JSON.stringify(body)).length > MAX_PAYLOAD) {
      throw invalid(
        `The payload of the schedule "${name}" is larger than the 16 KB Vercel Schedules keeps`,
      );
    }

    await write({
      name: await vercelScheduleNameOf(name),
      namespace: await namespaceOf(tenant),
      expression,
      timezone: timeZone,
      ...(options.jitter === undefined ? {} : { jitter: options.jitter }),
      target: { topic: options.bridge ?? vercelTopicOf(queue) },
      payload: body,
    });
  };

  return {
    apiVersion: 1,
    name:
      options.bridge === undefined
        ? "vercel-schedules"
        : "vercel-schedules-bridge",
    ...(options.bridge === undefined
      ? { delivers: "vercel-queues" as const }
      : {}),
    async schedule(
      name,
      cron,
      queue,
      payload,
      timeZone,
      _nextRun,
      tenant,
      probe,
    ) {
      let expression: string;

      try {
        expression = vercelCronOf(cron);
      } catch (cause) {
        throw invalid(errorText(cause));
      }

      await writeSchedule(
        name,
        { type: "cron", cron: expression },
        queue,
        payload,
        timeZone,
        tenant,
        probe,
      );
    },
    async scheduleOnce(name, at, queue, payload, timeZone, tenant, probe) {
      await writeSchedule(
        name,
        { type: "single", at: localMinute(at, timeZone) },
        queue,
        payload,
        timeZone,
        tenant,
        probe,
      );
    },
    async getSchedule(name, tenant) {
      const get = need("getSchedule", client.get?.bind(client));

      try {
        const id = await identity(name, tenant);
        const schedule = await get(id);

        const body =
          schedule.source === "static"
            ? undefined
            : await payloadOf(schedule.name, id.namespace);

        return storedOf(schedule, name, tenant, body);
      } catch (cause) {
        if (codeOf(cause) === "not_found") {
          return null;
        }

        return rethrow(cause);
      }
    },
    async enableSchedule(name, tenant, until) {
      const enable = need("enableSchedule", client.enable?.bind(client));

      return found(async () => {
        await enable({
          ...(await identity(name, tenant)),
          ...(until === undefined ? {} : { until: until.epochMilliseconds }),
        });
      });
    },
    async disableSchedule(name, tenant) {
      const disable = need("disableSchedule", client.disable?.bind(client));

      return found(async () => {
        await disable(await identity(name, tenant));
      });
    },
    async runScheduleNow(name, tenant) {
      const invoke = need("runScheduleNow", client.invoke?.bind(client));

      return found(async () => {
        await invoke(await identity(name, tenant));
      });
    },
    async unschedule(name, tenant) {
      try {
        await client.delete({
          name: await vercelScheduleNameOf(name),
          namespace: await namespaceOf(tenant),
        });

        return true;
      } catch (cause) {
        if (codeOf(cause) === "not_found") {
          return false;
        }

        return rethrow(cause);
      }
    },
    async listSchedules(filter) {
      const namespace = await namespaceOf(filter.tenant);
      const listed: StoredSchedule[] = [];

      for await (const schedule of each(namespace)) {
        const name = vercelScheduleNameFrom(schedule.name);

        if (
          name !== null &&
          schedule.source !== "static" &&
          (filter.prefix === undefined || name.startsWith(filter.prefix))
        ) {
          const body = await payloadOf(schedule.name, namespace);

          listed.push(storedOf(schedule, name, filter.tenant, body));
        }
      }

      return listed.toSorted((a, b) => (a.name < b.name ? -1 : 1));
    },
    async unscheduleTenant(tenant) {
      const namespace = await namespaceOf(tenant);
      const names: string[] = [];

      for await (const schedule of each(namespace)) {
        if (schedule.source !== "static") {
          names.push(schedule.name);
        }
      }

      let removed = 0;

      for (const name of names) {
        try {
          await client.delete({ name, namespace });
          removed += 1;
        } catch (cause) {
          const code = codeOf(cause);

          if (code !== "not_found" && code !== "schedule_single_at_passed") {
            rethrow(cause);
          }
        }
      }

      return removed;
    },
  };
}

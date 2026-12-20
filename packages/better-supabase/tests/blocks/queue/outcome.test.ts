import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import type {
  Job,
  JobOutcome,
  QueueMessageRow,
  QueueProvider,
} from "../../../src/blocks/queue/index.ts";
import type { DbError } from "../../../src/core/errors.ts";

import {
  createQueue,
  PermanentJobError,
  pgmqPublicBackend,
  skipJob,
  sqlQueueProvider,
  transportQueueProvider,
  withDeadLetters,
} from "../../../src/blocks/queue/index.ts";
import {
  isPermanent,
  permanentResultError,
  skippedOf,
} from "../../../src/blocks/queue/outcome.ts";
import { err } from "../../../src/core/result.ts";
import { fakeSql } from "../../fixtures/fake-sql.ts";

interface Settled {
  readonly completed: { id: number; outcome: JobOutcome | undefined }[];
  readonly failed: {
    id: number;
    error: string;
    permanent: boolean | undefined;
  }[];
}

function oneShotQueue(payloads: readonly unknown[]): QueueProvider & Settled {
  const completed: Settled["completed"] = [];
  const failed: Settled["failed"] = [];
  let next = 0;

  const row = (index: number): QueueMessageRow => ({
    id: index + 1,
    attempts: 1,
    enqueued_at: "2026-12-07T10:00:00Z",
    visible_until: "2026-12-07T10:05:00Z",
    message: { payload: payloads[index], max_attempts: 5 },
  });

  return {
    apiVersion: 1,
    name: "one-shot",
    leases: false,
    completed,
    failed,
    send: () => Promise.resolve(1),
    read: (_queue, _lease, batch) => {
      const rows = payloads
        .slice(next, next + batch)
        .map((_, offset) => row(next + offset));

      next += rows.length;

      return Promise.resolve(rows);
    },
    complete: (job, outcome) => {
      completed.push({ id: job.id, outcome });

      return Promise.resolve(true);
    },
    fail: (job, error, _retryIn, permanent) => {
      failed.push({ id: job.id, error, permanent });

      return Promise.resolve(permanent === true ? "dead" : "queued");
    },
    extend: () => Promise.resolve(false),
    schedule: () => Promise.resolve(),
    unschedule: () => Promise.resolve(false),
  };
}

const queues = { emails: v.object({ to: v.string() }) };

const firstAttempt: Job = {
  id: 3,
  queue: "emails",
  payload: {},
  attempts: 1,
  maxAttempts: 5,
  enqueuedAt: Temporal.Instant.fromEpochMilliseconds(0),
  visibleUntil: Temporal.Instant.fromEpochMilliseconds(0),
  lastError: null,
  context: {},
};

describe("job outcomes", () => {
  it("recognizes only a branded skip and an error that says retry false", () => {
    expect(skippedOf(skipJob("no recipients"))).toEqual({
      outcome: "skipped",
      reason: "no recipients",
    });
    expect(skippedOf({ outcome: "skipped", reason: "plain" })).toBeUndefined();
    expect(skippedOf(undefined)).toBeUndefined();
    expect(isPermanent(new PermanentJobError("bad"))).toBe(true);
    expect(isPermanent({ kind: "validation", retry: false })).toBe(false);
    expect(permanentResultError({ kind: "validation", retry: false })).toBe(
      true,
    );
    expect(permanentResultError(new Error("flaky"))).toBe(false);
    expect(isPermanent(new Error("flaky"))).toBe(false);
    expect(new PermanentJobError("bad").name).toBe("PermanentJobError");
  });

  it("completes a skipped job with its reason and counts it as a success", async () => {
    const backend = oneShotQueue([{ to: "a" }, { to: "b" }]);
    const onError = vi.fn();
    const jobs = createQueue({ backend, queues });

    expect(
      await jobs.drain({
        queue: "emails",
        handler: (payload) =>
          payload.to === "a" ? skipJob("unsubscribed") : undefined,
        onError,
      }),
    ).toEqual({ succeeded: 2, failed: 0, skipped: 1 });
    expect(backend.completed).toEqual([
      { id: 1, outcome: { outcome: "skipped", reason: "unsubscribed" } },
      { id: 2, outcome: undefined },
    ]);
    expect(onError).not.toHaveBeenCalled();
  });

  it("fails a job permanently for a PermanentJobError or an error result with retry false", async () => {
    const backend = oneShotQueue([
      { to: "a" },
      { to: "b" },
      { to: "c" },
      { to: "d" },
    ]);

    const errors: (DbError | undefined)[] = [];
    const jobs = createQueue({ backend, queues });

    expect(
      await jobs.drain({
        queue: "emails",
        handler: (payload) => {
          if (payload.to === "a") {
            throw new PermanentJobError("unknown customer");
          }

          if (payload.to === "d") {
            throw Object.assign(new Error("thrown with retry"), {
              retry: false,
            });
          }

          return payload.to === "b"
            ? err({ kind: "validation", message: "bad address", retry: false })
            : err(new Error("smtp down"));
        },
        onError: (error) => {
          errors.push(error);
        },
      }),
    ).toEqual({ succeeded: 0, failed: 4 });
    expect(backend.failed).toEqual([
      { id: 1, error: "unknown customer", permanent: true },
      { id: 2, error: "bad address", permanent: true },
      { id: 3, error: "smtp down", permanent: undefined },
      { id: 4, error: "thrown with retry", permanent: undefined },
    ]);
    expect(errors).toHaveLength(4);
  });

  it("keeps retrying a payload its schema refuses", async () => {
    const backend = oneShotQueue([{ to: 1 }]);
    const jobs = createQueue({ backend, queues });

    await jobs.drain({ queue: "emails", handler: () => undefined });

    expect(backend.failed.map((entry) => entry.permanent)).toEqual([undefined]);
  });

  it("passes retry false from fail to the backend and fires the dead letter sink", async () => {
    const backend = oneShotQueue([]);
    const onDead = vi.fn();

    const jobs = createQueue({
      backend: withDeadLetters(backend, { onDead }),
      queues,
    });

    const job: Job = {
      id: 9,
      queue: "emails",
      payload: { to: "a" },
      attempts: 1,
      maxAttempts: 5,
      enqueuedAt: Temporal.Instant.fromEpochMilliseconds(0),
      visibleUntil: Temporal.Instant.fromEpochMilliseconds(0),
      lastError: null,
      context: {},
    };

    expect(
      await jobs.fail({ job, error: "gone", retry: false }).orThrow(),
    ).toBe("dead");
    expect(onDead).toHaveBeenCalledWith(job, "gone", "permanent");
    expect(await jobs.fail({ job, error: "flaky" }).orThrow()).toBe("queued");
    expect(backend.failed.map((entry) => entry.permanent)).toEqual([
      true,
      undefined,
    ]);
  });

  it("answers a permanent failure from runJob with JOB_PERMANENT", async () => {
    const jobs = createQueue({ backend: oneShotQueue([]), queues });

    const delivery = {
      id: 1,
      attempts: 1,
      enqueuedAt: "2026-12-07T10:00:00Z",
      message: { payload: { to: "a" }, max_attempts: 5 },
    };

    expect(
      await jobs.runJob({
        queue: "emails",
        delivery,
        handler: () => {
          throw new PermanentJobError("gone");
        },
      }),
    ).toMatchObject({ ok: false, error: { code: "JOB_PERMANENT" } });
    expect(
      await jobs.runJob({
        queue: "emails",
        delivery,
        handler: () => skipJob("nothing"),
      }),
    ).toMatchObject({ ok: true });
  });

  it("sends the outcome and the permanent flag over a transport only when set", async () => {
    const calls: [string, Record<string, unknown>][] = [];

    const provider = transportQueueProvider({
      call: (_schema, fn, args) => {
        calls.push([fn, { ...args }]);

        return Promise.resolve(fn === "fail_job" ? "dead" : true);
      },
    });

    const job: Job = {
      id: 3,
      queue: "emails",
      payload: {},
      attempts: 1,
      maxAttempts: 5,
      enqueuedAt: Temporal.Instant.fromEpochMilliseconds(0),
      visibleUntil: Temporal.Instant.fromEpochMilliseconds(0),
      lastError: null,
      context: {},
    };

    await provider.complete(job);
    await provider.complete(job, { outcome: "skipped", reason: "empty" });
    await provider.fail(job, "boom", undefined);
    await provider.fail(job, "boom", undefined, true);

    expect(calls).toEqual([
      ["complete_job", { queue: "emails", job_id: 3, attempt: 1 }],
      [
        "complete_job",
        {
          queue: "emails",
          job_id: 3,
          attempt: 1,
          outcome: "skipped",
          note: "empty",
        },
      ],
      [
        "fail_job",
        {
          queue: "emails",
          job_id: 3,
          attempt: 1,
          error: "boom",
          retry_in: null,
        },
      ],
      [
        "fail_job",
        {
          queue: "emails",
          job_id: 3,
          attempt: 1,
          error: "boom",
          retry_in: null,
          permanent: true,
        },
      ],
    ]);
  });

  it("passes the outcome and the permanent flag to the SQL functions only when set", async () => {
    const fake = fakeSql([
      ["complete_job", [{ done: true }]],
      ["fail_job", [{ status: "dead" }]],
    ]);

    const provider = sqlQueueProvider(fake.sql);

    await provider.complete(firstAttempt, {
      outcome: "skipped",
      reason: "empty",
    });
    await provider.fail(firstAttempt, "gone", undefined, true);

    expect(fake.calls).toEqual([
      {
        text: "select better_supabase.complete_job($1, $2, $3, $4, $5) as done",
        values: ["emails", 3, 1, "skipped", "empty"],
      },
      {
        text: "select better_supabase.fail_job($1, $2, $3, $4, $5, true) as status",
        values: ["emails", 3, 1, "gone", null],
      },
    ]);
  });

  it("archives a permanent failure over pgmq_public on its first attempt", async () => {
    const archived: unknown[] = [];

    const backend = pgmqPublicBackend({
      schema: () => ({
        rpc: (_fn: never, args: never) => {
          archived.push(args);

          return Promise.resolve({ data: true, error: null });
        },
      }),
    });

    expect(await backend.fail(firstAttempt, "gone", undefined)).toBe("queued");
    expect(archived).toEqual([]);
    expect(await backend.fail(firstAttempt, "gone", undefined, true)).toBe(
      "dead",
    );
    expect(archived).toEqual([{ queue_name: "emails", message_id: 3 }]);
  });
});

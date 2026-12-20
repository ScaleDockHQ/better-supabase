import { beforeEach, describe, expect, it, vi } from "vitest";
import { HookNotFoundError } from "workflow/errors";

interface FakeHook {
  token: string;
  then: Promise<unknown>["then"];
  dispose: () => void;
}

let resume: (payload: unknown) => void = () => undefined;
let wake: () => void = () => undefined;
const dispose = vi.fn();

const createHook = vi.fn((options: { token: string }): FakeHook => {
  const payload = new Promise<unknown>((resolve) => {
    resume = resolve;
  });

  // oxlint-disable-next-line unicorn/no-thenable -- a workflow Hook is a thenable
  return { token: options.token, then: payload.then.bind(payload), dispose };
});

const sleep = vi.fn(
  (_until: Date) =>
    new Promise<void>((resolve) => {
      wake = resolve;
    }),
);

const resumeHook = vi.fn(async (_token: string, _payload: unknown) => ({
  runId: "wrun_1",
}));

vi.mock("workflow", () => ({ createHook, sleep }));

vi.mock("workflow/api", () => ({ resumeHook }));

const { approvalWaiter, wakeOnApproval } =
  await import("../../src/workflow-sdk/approval-waiter.ts");

const LATER = "2999-01-01T00:00:00Z";

beforeEach(() => {
  createHook.mockClear();
  sleep.mockClear();
  dispose.mockClear();
  resumeHook.mockClear();
});

describe("approvalWaiter.create", () => {
  it("releases the hook when a using block ends", () => {
    {
      using handle = approvalWaiter.create("apr_using");

      expect(handle.token).toBe("apr_using");
    }

    expect(dispose).toHaveBeenCalledOnce();
  });

  it("registers the hook before wait and resolves with a wake", async () => {
    const handle = approvalWaiter.create<{ approved: boolean }>("apr_9");

    expect(createHook).toHaveBeenCalledWith({ token: "apr_9" });
    expect(handle.token).toBe("apr_9");

    const waiting = handle.wait({ expiresAt: Temporal.Instant.from(LATER) });

    await vi.waitFor(() => {
      expect(sleep.mock.calls.length).toBeGreaterThan(0);
    });
    resume({ approved: true });

    expect(await waiting).toEqual({
      status: "resumed",
      payload: { approved: true },
    });
    expect(dispose).toHaveBeenCalledOnce();
  });

  it("expires at once for a past time and disposes the hook", async () => {
    const handle = approvalWaiter.create("apr_10");

    expect(await handle.wait({ expiresAt: "2000-01-01T00:00:00Z" })).toEqual({
      status: "expired",
    });
    expect(dispose).toHaveBeenCalledOnce();
  });

  it("releases the hook without waiting", () => {
    approvalWaiter.create("apr_11").dispose();

    expect(dispose).toHaveBeenCalledOnce();
  });

  it("refuses an empty token", () => {
    expect(() => approvalWaiter.create("")).toThrow(TypeError);
  });
});

describe("approvalWaiter.wait", () => {
  it("resolves with the payload a wake sends", async () => {
    const waiting = approvalWaiter.wait<{ approved: boolean }>("apr_1", {
      expiresAt: Temporal.Instant.from(LATER),
    });

    await vi.waitFor(() => {
      expect(createHook).toHaveBeenCalledWith({ token: "apr_1" });
    });

    expect(createHook).toHaveBeenCalledWith({ token: "apr_1" });
    expect(sleep.mock.calls[0]?.[0]).toEqual(new Date(LATER));

    resume({ approved: true });

    expect(await waiting).toEqual({
      status: "resumed",
      payload: { approved: true },
    });
    expect(dispose).toHaveBeenCalledOnce();
  });

  it("expires when the sleep ends first", async () => {
    const waiting = approvalWaiter.wait("apr_2", { expiresAt: LATER });
    await vi.waitFor(() => {
      expect(sleep).toHaveBeenCalledWith(new Date(LATER));
    });
    wake();

    expect(await waiting).toEqual({ status: "expired" });
    expect(dispose).toHaveBeenCalledOnce();
  });

  it("expires at once for a past expiry, without a hook", async () => {
    expect(
      await approvalWaiter.wait("apr_3", { expiresAt: "2000-01-01T00:00:00Z" }),
    ).toEqual({ status: "expired" });
    expect(createHook).not.toHaveBeenCalled();
  });

  it("rejects an empty token and an expiry that is not RFC 3339", async () => {
    await expect(approvalWaiter.wait("", { expiresAt: LATER })).rejects.toThrow(
      TypeError,
    );
    await expect(
      approvalWaiter.wait("apr_4", { expiresAt: "tomorrow" }),
    ).rejects.toThrow("RFC 3339");
  });
});

describe("approvalWaiter.wake", () => {
  it("resumes the hook by token", async () => {
    await approvalWaiter.wake("apr_1", { approved: false });
    await approvalWaiter.wake("apr_2");

    expect(resumeHook.mock.calls).toEqual([
      ["apr_1", { approved: false }],
      ["apr_2", null],
    ]);
    await expect(approvalWaiter.wake("")).rejects.toThrow(TypeError);
  });
});

describe("approvalWaiter.wake retries", () => {
  it("retries a missing hook a bounded number of times", async () => {
    resumeHook
      .mockRejectedValueOnce(new HookNotFoundError("apr_9"))
      .mockRejectedValueOnce(new HookNotFoundError("apr_9"));
    await approvalWaiter.wake("apr_9", { approved: true });

    expect(resumeHook).toHaveBeenCalledTimes(3);

    resumeHook.mockClear();
    resumeHook.mockRejectedValue(new HookNotFoundError("apr_10"));

    await expect(approvalWaiter.wake("apr_10")).rejects.toThrow(
      HookNotFoundError,
    );
    expect(resumeHook).toHaveBeenCalledTimes(4);

    resumeHook.mockReset();
    resumeHook.mockResolvedValue({ runId: "wrun_1" });
  });
});

describe("wakeOnApproval", () => {
  it("wakes the run waiting on the request id with the outcome", async () => {
    const woken: unknown[] = [];

    const waiter = {
      wake: async (token: string, payload: unknown) => {
        woken.push([token, payload]);
      },
    };

    expect(
      await wakeOnApproval(
        { type: "approval.approved", payload: { id: "req-1" } },
        waiter,
      ),
    ).toBe(true);
    expect(
      await wakeOnApproval(
        { type: "approval.rejected", payload: { id: "req-2" } },
        waiter,
      ),
    ).toBe(true);
    expect(
      await wakeOnApproval(
        { type: "approval.requested", payload: { id: "req-3" } },
        waiter,
      ),
    ).toBe(false);
    expect(
      await wakeOnApproval({ type: "approval.expired", payload: {} }, waiter),
    ).toBe(false);
    expect(woken).toEqual([
      [
        "req-1",
        {
          approved: true,
          status: "approved",
          requestId: "req-1",
          decidedBy: null,
          comment: null,
        },
      ],
      [
        "req-2",
        {
          approved: false,
          status: "rejected",
          requestId: "req-2",
          decidedBy: null,
          comment: null,
        },
      ],
    ]);
  });

  it("carries the decider and the comment, and wakes the token the caller picks", async () => {
    const woken: unknown[] = [];

    const waiter = {
      wake: async (token: string, payload: unknown) => {
        woken.push([token, payload]);
      },
    };

    const tokens = new Map([["req-5", "run-1:approve-node"]]);

    expect(
      await wakeOnApproval(
        {
          type: "approval.rejected",
          payload: { id: "req-5", decidedBy: "user-1", comment: "too high" },
        },
        waiter,
        { token: async (outcome) => tokens.get(outcome.requestId) },
      ),
    ).toBe(true);
    expect(
      await wakeOnApproval(
        { type: "approval.approved", payload: { id: "req-6" } },
        waiter,
        { token: (outcome) => tokens.get(outcome.requestId) },
      ),
    ).toBe(false);
    expect(woken).toEqual([
      [
        "run-1:approve-node",
        {
          approved: false,
          status: "rejected",
          requestId: "req-5",
          decidedBy: "user-1",
          comment: "too high",
        },
      ],
    ]);
  });

  it("ignores a request no run waits on, and rethrows anything else", async () => {
    const missing = new HookNotFoundError("req-4");

    await expect(
      wakeOnApproval(
        { type: "approval.cancelled", payload: { id: "req-4" } },
        { wake: () => Promise.reject(missing) },
      ),
    ).resolves.toBe(true);
    await expect(
      wakeOnApproval(
        { type: "approval.cancelled", payload: { id: "req-4" } },
        { wake: () => Promise.reject(new Error("down")) },
      ),
    ).rejects.toThrow("down");
  });

  it("defaults to approvalWaiter", async () => {
    resumeHook.mockClear();
    await wakeOnApproval({ type: "approval.approved", payload: { id: "r" } });

    expect(resumeHook).toHaveBeenCalledWith("r", {
      approved: true,
      status: "approved",
      requestId: "r",
      decidedBy: null,
      comment: null,
    });
  });
});

describe("approval decision schemas", () => {
  // A minimal Standard Schema: `{ approved: boolean }`.
  const decision = {
    "~standard": {
      version: 1 as const,
      vendor: "test",
      validate: (value: unknown) =>
        typeof value === "object" &&
        value !== null &&
        "approved" in value &&
        typeof value.approved === "boolean"
          ? { value: { approved: value.approved } }
          : { issues: [{ message: "approved must be a boolean" }] },
    },
  } satisfies import("@standard-schema/spec").StandardSchemaV1<
    unknown,
    { approved: boolean }
  >;

  it("resumes with the schema's output for a valid decision", async () => {
    const waiting = approvalWaiter
      .create("apr_schema_ok")
      .wait({ expiresAt: LATER, schema: decision });

    await vi.waitFor(() => {
      expect(sleep.mock.calls.length).toBeGreaterThan(0);
    });
    resume({ approved: false, extra: "dropped" });

    expect(await waiting).toEqual({
      status: "resumed",
      payload: { approved: false },
    });
  });

  it("ends invalid for a decision that does not pass", async () => {
    const waiting = approvalWaiter.wait("apr_schema_bad", {
      expiresAt: LATER,
      schema: decision,
    });

    await vi.waitFor(() => {
      expect(sleep.mock.calls.length).toBeGreaterThan(0);
    });
    resume({ approved: "yes" });

    expect(await waiting).toEqual({
      status: "invalid",
      issues: [{ message: "approved must be a boolean" }],
    });
    expect(dispose).toHaveBeenCalledOnce();
  });

  it("counts a schema that throws as invalid", async () => {
    const throwing = {
      "~standard": {
        version: 1 as const,
        vendor: "test",
        validate: () => {
          throw new Error("boom");
        },
      },
    };

    const waiting = approvalWaiter.wait("apr_schema_throw", {
      expiresAt: LATER,
      schema: throwing,
    });

    await vi.waitFor(() => {
      expect(sleep.mock.calls.length).toBeGreaterThan(0);
    });
    resume({ approved: true });

    expect(await waiting).toMatchObject({ status: "invalid" });
  });

  it("refuses to wake a run with a decision that does not pass", async () => {
    const { ApprovalDecisionInvalidError } =
      await import("../../src/workflow-sdk/approval-waiter.ts");

    await expect(
      approvalWaiter.wake(
        "apr_wake_bad",
        { approved: 1 },
        { schema: decision },
      ),
    ).rejects.toBeInstanceOf(ApprovalDecisionInvalidError);
    expect(resumeHook).not.toHaveBeenCalled();

    await approvalWaiter.wake(
      "apr_wake_ok",
      { approved: true },
      { schema: decision },
    );

    expect(resumeHook).toHaveBeenCalledWith("apr_wake_ok", { approved: true });
  });
});

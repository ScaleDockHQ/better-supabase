import { beforeEach, describe, expect, it, vi } from "vitest";
import { HookConflictError, HookNotFoundError } from "workflow/errors";

const start = vi.fn(
  async (_workflow: unknown, _args: unknown[], _options: unknown) => ({
    runId: "wrun_new",
  }),
);

const getRun = vi.fn((runId: string) => ({ runId }));

const getHookByToken = vi.fn(
  async (token: string): Promise<{ token: string; runId: string }> => {
    throw new HookNotFoundError(token);
  },
);

const resumeHook = vi.fn(async (token: string, _payload: unknown) => ({
  token,
  runId: "wrun_live",
}));

// SAFETY: structural stand-ins for the members the module imports.
vi.mock(
  import("workflow/api"),
  () => ({ start, getRun, getHookByToken, resumeHook }) as never,
);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => ({}) }) as never,
);

const { resumeThreadHook, startForThread, threadRun, threadRunToken } =
  await import("../../src/workflow-sdk/thread-runs.ts");

const reply = async (_threadId: string): Promise<void> => undefined;

const acme = { actor: { id: "u1", kind: "user" as const }, tenant: "acme" };
const globex = { actor: { id: "u2", kind: "user" as const }, tenant: "globex" };

const stopToken = (runId: string): string => `stop:${runId}`;

beforeEach(() => {
  start.mockClear();
  getRun.mockClear();
  getHookByToken.mockClear();
  resumeHook.mockClear();
});

describe("threadRunToken", () => {
  it("keeps the threads of two tenants apart, and those without a tenant", () => {
    const tokens = [
      threadRunToken("whatsapp:1:2", "acme"),
      threadRunToken("whatsapp:1:2", "globex"),
      threadRunToken("whatsapp:1:2"),
      threadRunToken("whatsapp:1:3", "acme"),
    ];

    expect(new Set(tokens).size).toBe(4);
    expect(tokens[0]).toBe('bsb:thread:["acme","whatsapp:1:2"]');
    expect(tokens[2]).toBe('bsb:thread:[null,"whatsapp:1:2"]');
  });

  it("refuses an empty thread id", () => {
    expect(() => threadRunToken("")).toThrow(TypeError);
  });
});

describe("startForThread", () => {
  it("starts the run with the thread's token as its start hook", async () => {
    const started = await startForThread(acme, reply, ["whatsapp:1:2"], {
      threadId: "whatsapp:1:2",
      metadata: { channel: "whatsapp" },
    });

    expect(started).toEqual({ run: { runId: "wrun_new" }, started: true });

    expect(start.mock.calls[0]?.[2]).toMatchObject({
      hook: {
        token: threadRunToken("whatsapp:1:2", "acme"),
        metadata: { channel: "whatsapp" },
      },
      attributes: { "bsb.tenant": "acme", "bsb.actor": "u1" },
    });
  });

  it("resolves to the thread's running run instead of starting a second", async () => {
    start.mockRejectedValueOnce(
      new HookConflictError(threadRunToken("t1", "acme"), "wrun_live", {
        kind: "start",
      }),
    );

    const joined = await startForThread(acme, reply, ["t1"], {
      threadId: "t1",
    });

    expect(joined).toEqual({ run: { runId: "wrun_live" }, started: false });
    expect(start).toHaveBeenCalledOnce();
  });

  it("gives the same thread id in two tenants a run each", async () => {
    await startForThread(acme, reply, ["t1"], { threadId: "t1" });
    await startForThread(globex, reply, ["t1"], { threadId: "t1" });

    const tokens = start.mock.calls.map(
      ([, , options]) =>
        // SAFETY: the starter passes the hook it built.
        (options as { hook: { token: string } }).hook.token,
    );

    expect(tokens).toEqual([
      threadRunToken("t1", "acme"),
      threadRunToken("t1", "globex"),
    ]);
  });

  it("rejects an empty thread id before it starts anything", async () => {
    await expect(
      startForThread(acme, reply, ["t1"], { threadId: "" }),
    ).rejects.toBeInstanceOf(TypeError);

    expect(start).not.toHaveBeenCalled();
  });
});

describe("threadRun", () => {
  it("finds the running run of a thread through its start hook", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: threadRunToken("t1", "acme"),
      runId: "wrun_live",
    });

    await expect(threadRun("t1", { tenant: "acme" })).resolves.toEqual({
      runId: "wrun_live",
    });

    expect(getHookByToken).toHaveBeenCalledWith(threadRunToken("t1", "acme"));
  });

  it("resolves to undefined for a thread without a running run", async () => {
    await expect(threadRun("t1", { tenant: "acme" })).resolves.toBeUndefined();
  });

  it("rejects with a World error other than a missing hook", async () => {
    getHookByToken.mockRejectedValueOnce(new Error("the World is away"));

    await expect(threadRun("t1")).rejects.toThrow("the World is away");
  });
});

describe("resumeThreadHook", () => {
  it("resumes the hook the running run of the thread names", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: threadRunToken("t1", "acme"),
      runId: "wrun_live",
    });

    const resumed = await resumeThreadHook(
      "t1",
      { reason: "stopped from the thread" },
      { tenant: "acme", token: stopToken },
    );

    expect(resumed).toEqual({ runId: "wrun_live", resumed: true });

    expect(resumeHook).toHaveBeenCalledWith("stop:wrun_live", {
      reason: "stopped from the thread",
    });
  });

  it("resumes nothing for a thread without a running run", async () => {
    await expect(
      resumeThreadHook("t1", {}, { token: stopToken }),
    ).resolves.toBeUndefined();

    expect(resumeHook).not.toHaveBeenCalled();
  });

  it("names the run whose hook does not exist yet, and delivers nothing", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: threadRunToken("t1"),
      runId: "wrun_live",
    });

    resumeHook.mockRejectedValueOnce(new HookNotFoundError("stop:wrun_live"));

    await expect(
      resumeThreadHook("t1", {}, { token: stopToken }),
    ).resolves.toEqual({ runId: "wrun_live", resumed: false });
  });

  it("rejects with an error of the World that is not a missing hook", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: threadRunToken("t1"),
      runId: "wrun_live",
    });

    resumeHook.mockRejectedValueOnce(new Error("the World is down"));

    await expect(
      resumeThreadHook("t1", {}, { token: stopToken }),
    ).rejects.toThrow("the World is down");
  });

  it("keeps the threads of two tenants apart", async () => {
    await resumeThreadHook("t1", {}, { tenant: "globex", token: stopToken });

    expect(getHookByToken).toHaveBeenCalledWith(threadRunToken("t1", "globex"));
  });
});

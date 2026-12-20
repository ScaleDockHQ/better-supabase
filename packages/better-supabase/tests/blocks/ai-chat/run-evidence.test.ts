import { describe, expect, it, vi } from "vitest";

import type { BlockTransport } from "../../../src/blocks/ai-chat/index.ts";

import { aiRunEvidence } from "../../../src/blocks/ai-chat/run-evidence.ts";

const AT = "2026-01-01T00:00:00Z";

const eventRow = {
  id: "e1",
  run_id: "r1",
  chat_id: "c1",
  seq: 2,
  kind: "tool_call",
  event_key: "k1",
  agent_id: "a1",
  tool: "search",
  tool_call_id: "t1",
  payload: { q: "x" },
  created_at: AT,
};

const bareEvent = {
  id: "e2",
  run_id: "r1",
  chat_id: null,
  seq: "3",
  kind: "status",
  event_key: null,
  agent_id: null,
  tool: null,
  tool_call_id: null,
  payload: "junk",
  created_at: AT,
};

const handoffRow = {
  id: "h1",
  run_id: "r1",
  from_agent_id: "a1",
  to_agent_id: "a2",
  reason: "billing",
  metadata: { ticket: 4 },
  created_at: AT,
};

const bareHandoff = {
  id: "h2",
  run_id: "r1",
  from_agent_id: null,
  to_agent_id: "a3",
  reason: null,
  metadata: null,
  created_at: AT,
};

const ANSWERS: Record<string, unknown> = {
  update_ai_run: {
    id: "r1",
    parent_run_id: "r0",
    actor_kind: "agent",
    actor_id: "a1",
    agent_id: "a1",
  },
  record_ai_run_event: eventRow,
  list_ai_run_events: [eventRow, bareEvent],
  record_ai_run_handoff: handoffRow,
  list_ai_run_handoffs: [handoffRow, bareHandoff],
};

function fake(answers: Record<string, unknown> = ANSWERS, withService = true) {
  const user = vi.fn(
    async (_schema: string, fn: string, _args: Record<string, unknown>) =>
      answers[fn],
  );

  const server = vi.fn(
    async (_schema: string, fn: string, _args: Record<string, unknown>) =>
      answers[fn],
  );

  const transport: BlockTransport = { call: user };
  const service: BlockTransport = { call: server };

  return {
    user,
    server,
    runs: aiRunEvidence(withService ? { transport, service } : { transport }),
  };
}

const lastArgs = (mock: ReturnType<typeof vi.fn>): unknown =>
  mock.mock.calls.at(-1)?.[2];

describe("ai-chat run evidence", () => {
  it("sends only the link fields a patch names, null for a cleared one", async () => {
    const { runs, server } = fake();

    const links = await runs
      .update({
        runId: "r1",
        patch: {
          parentRunId: "r0",
          actorKind: "agent",
          actorId: "a1",
          agentId: "a1",
        },
      })
      .orThrow();

    expect(links).toEqual({
      runId: "r1",
      parentRunId: "r0",
      actorKind: "agent",
      actorId: "a1",
      agentId: "a1",
    });
    expect(lastArgs(server)).toEqual({
      run: "r1",
      fields: {
        parent_run_id: "r0",
        actor_kind: "agent",
        actor_id: "a1",
        agent_id: "a1",
      },
    });

    await runs
      .update({
        runId: "r1",
        patch: {
          parentRunId: null,
          actorKind: null,
          actorId: null,
          agentId: null,
        },
      })
      .orThrow();

    expect(lastArgs(server)).toEqual({
      run: "r1",
      fields: {
        parent_run_id: null,
        actor_kind: null,
        actor_id: null,
        agent_id: null,
      },
    });

    await runs.update({ runId: "r1", patch: {} }).orThrow();

    expect(lastArgs(server)).toEqual({ run: "r1", fields: {} });
  });

  it("reads a run without links as undefined fields", async () => {
    const { runs } = fake({
      update_ai_run: {
        id: "r1",
        parent_run_id: null,
        actor_kind: null,
        actor_id: null,
        agent_id: null,
      },
    });

    expect(await runs.update({ runId: "r1", patch: {} }).orThrow()).toEqual({
      runId: "r1",
      parentRunId: undefined,
      actorKind: undefined,
      actorId: undefined,
      agentId: undefined,
    });
  });

  it("records an event with every optional field, or with its kind alone", async () => {
    const { runs, server } = fake();

    const event = await runs.events
      .record({
        runId: "r1",
        event: {
          kind: "tool_call",
          key: "k1",
          agentId: "a1",
          tool: "search",
          toolCallId: "t1",
          payload: { q: "x" },
        },
      })
      .orThrow();

    expect(event).toMatchObject({
      id: "e1",
      chatId: "c1",
      seq: 2,
      key: "k1",
      agentId: "a1",
      tool: "search",
      toolCallId: "t1",
      payload: { q: "x" },
    });
    expect(event.createdAt.toString()).toBe(AT);
    expect(lastArgs(server)).toEqual({
      run: "r1",
      event: {
        kind: "tool_call",
        key: "k1",
        agent_id: "a1",
        tool: "search",
        tool_call_id: "t1",
        payload: { q: "x" },
      },
    });

    await runs.events
      .record({ runId: "r1", event: { kind: "status" } })
      .orThrow();

    expect(lastArgs(server)).toEqual({ run: "r1", event: { kind: "status" } });
  });

  it("lists events after a sequence, reading empty columns as undefined", async () => {
    const { runs, user } = fake();

    const events = await runs.events
      .list({ runId: "r1", after: 1, limit: 10 })
      .orThrow();

    expect(lastArgs(user)).toEqual({ run: "r1", after: 1, size: 10 });
    expect(events).toHaveLength(2);
    expect(events[1]).toMatchObject({
      chatId: undefined,
      seq: 3,
      key: undefined,
      agentId: undefined,
      tool: undefined,
      toolCallId: undefined,
      payload: {},
    });

    await runs.events.list({ runId: "r1" }).orThrow();

    expect(lastArgs(user)).toEqual({
      run: "r1",
      after: undefined,
      size: undefined,
    });
  });

  it("records a handoff with every optional field, or with its target alone", async () => {
    const { runs, server } = fake();

    const handoff = await runs.handoffs
      .record({
        runId: "r1",
        handoff: {
          toAgentId: "a2",
          fromAgentId: "a1",
          reason: "billing",
          metadata: { ticket: 4 },
        },
      })
      .orThrow();

    expect(handoff).toMatchObject({
      fromAgentId: "a1",
      toAgentId: "a2",
      reason: "billing",
      metadata: { ticket: 4 },
    });
    expect(lastArgs(server)).toEqual({
      run: "r1",
      handoff: {
        to_agent_id: "a2",
        from_agent_id: "a1",
        reason: "billing",
        metadata: { ticket: 4 },
      },
    });

    await runs.handoffs
      .record({ runId: "r1", handoff: { toAgentId: "a3" } })
      .orThrow();

    expect(lastArgs(server)).toEqual({
      run: "r1",
      handoff: { to_agent_id: "a3" },
    });
  });

  it("lists handoffs and reads empty columns as undefined", async () => {
    const { runs, user } = fake();

    const handoffs = await runs.handoffs.list({ runId: "r1" }).orThrow();

    expect(lastArgs(user)).toEqual({ run: "r1" });
    expect(handoffs[1]).toMatchObject({
      fromAgentId: undefined,
      toAgentId: "a3",
      reason: undefined,
      metadata: {},
    });
  });

  it("records through the user transport without a service transport", async () => {
    const { runs, user, server } = fake(ANSWERS, false);

    await runs.events
      .record({ runId: "r1", event: { kind: "status" } })
      .orThrow();

    expect(server).not.toHaveBeenCalled();
    expect(user).toHaveBeenCalledWith(
      expect.any(String),
      "record_ai_run_event",
      { run: "r1", event: { kind: "status" } },
    );
  });

  it("reads no rows as an empty list and fails on a malformed answer", async () => {
    const empty = fake({
      list_ai_run_events: null,
      list_ai_run_handoffs: null,
    });

    expect(await empty.runs.events.list({ runId: "r1" }).orThrow()).toEqual([]);
    expect(await empty.runs.handoffs.list({ runId: "r1" }).orThrow()).toEqual(
      [],
    );

    const malformed = fake({
      list_ai_run_events: 1,
      list_ai_run_handoffs: [1],
    });

    expect((await malformed.runs.events.list({ runId: "r1" })).ok).toBe(false);
    expect((await malformed.runs.handoffs.list({ runId: "r1" })).ok).toBe(
      false,
    );
  });
});

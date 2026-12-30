import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import type {
  AiMessage,
  BlockTransport,
} from "../../../src/blocks/ai-chat/index.ts";

import {
  aiChatListTopic,
  aiChatTopic,
  createAiChat,
} from "../../../src/blocks/ai-chat/index.ts";

const AT = "2026-01-01T00:00:00Z";

const chatRow = {
  id: "c1",
  organization_id: "o1",
  owner_id: "u1",
  project_id: null,
  agent_id: "agent",
  title: "Hello",
  model: "openai/gpt-5",
  visibility: "organization",
  pinned: true,
  archived_at: null,
  is_temporary: false,
  expires_at: null,
  current_leaf_id: "m2",
  active_stream_id: null,
  active_run_id: null,
  last_message_at: AT,
  created_at: AT,
  updated_at: AT,
};

const projectRow = {
  id: "p1",
  organization_id: "o1",
  owner_id: "u1",
  name: "Research",
  instructions: null,
  default_model: "openai/gpt-5",
  pinned: false,
  archived_at: AT,
  created_at: AT,
  updated_at: AT,
};

const messageRow = {
  id: "m1",
  parent_id: null,
  role: "user",
  parts: [{ type: "text", text: "hi" }, "junk"],
  metadata: {},
  format: "canonical",
  native: null,
  model: null,
  status: "complete",
  created_at: AT,
  sibling_count: 2,
  sibling_index: 1,
};

const approvalRow = {
  approval_id: "ap1",
  chat_id: "c1",
  run_id: null,
  message_id: "m2",
  tool: "search",
  tool_call_id: "t1",
  input: { q: "x" },
  decision: "approved",
  reason: null,
  signature: "sig",
  decided_by: "u1",
  decided_at: AT,
  created_at: AT,
};

const inputRow = {
  id: "i1",
  chat_id: "c1",
  run_id: null,
  tool_call_id: "t1",
  question: "Which?",
  schema: { type: "string" },
  answer: { value: "this" },
  answered_at: AT,
  created_at: AT,
};

const modelRow = {
  model_id: "openai/gpt-5",
  provider: "openai",
  name: "GPT-5",
  pricing: { input: 1 },
  capabilities: null,
  plans: ["pro"],
  enabled: true,
  refreshed_at: AT,
};

const moderationRow = {
  id: "md1",
  organization_id: "o1",
  chat_id: "c1",
  message_id: null,
  user_id: "u1",
  stage: "output",
  category: "pii",
  score: 0.9,
  action: "redact",
  created_at: AT,
};

const ANSWERS: Record<string, unknown> = {
  create_ai_chat: chatRow,
  get_ai_chat: chatRow,
  update_ai_chat: { ...chatRow, visibility: "weird" },
  list_ai_chats: { items: [chatRow], next: `${AT}|c1` },
  delete_ai_chat: true,
  purge_ai_chats: "3",
  upsert_ai_project: projectRow,
  list_ai_projects: [projectRow],
  delete_ai_project: true,
  append_ai_user_message: { message_id: "m1", parent_id: null, created: true },
  upsert_ai_assistant_message: {
    message_id: "m2",
    parent_id: "m1",
    created: false,
  },
  ai_message_path: [
    messageRow,
    {
      ...messageRow,
      id: "m2",
      parent_id: "m1",
      role: "assistant",
      parts: "none",
      metadata: { tokens: 3 },
      format: "ai-sdk-ui",
      native: { value: { id: "m2" } },
      status: "aborted",
      sibling_count: null,
      sibling_index: undefined,
    },
  ],
  ai_message_siblings: [{ id: "m1", role: "bogus", created_at: AT }],
  switch_ai_branch: { leaf_id: "m9" },
  claim_ai_chat_stream: { claimed: true, stream_id: "s1", run_id: "r1" },
  release_ai_chat_stream: true,
  request_ai_chat_stop: { stream_id: "s1", run_id: "r1" },
  set_ai_run_cost: false,
  record_ai_tool_approval: { ...approvalRow, decision: "pending" },
  decide_ai_tool_approval: approvalRow,
  get_ai_tool_approvals: [approvalRow],
  set_ai_tool_policy: { tool: "search", policy: "ask" },
  ai_tool_policies_for: { search: "deny", other: "bogus" },
  open_ai_pending_input: { ...inputRow, answer: null, answered_at: null },
  answer_ai_pending_input: inputRow,
  rate_ai_message: {
    chat_id: "c1",
    message_id: "m2",
    rating: -1,
    reason: "wrong",
    comment: null,
  },
  share_ai_chat: { id: "sh1", token: "tok", leaf_id: "m2", created_at: AT },
  revoke_ai_chat_share: true,
  list_ai_chat_shares: [
    {
      id: "sh1",
      leaf_id: "m2",
      created_by: "u1",
      created_at: AT,
      revoked_at: null,
    },
  ],
  get_shared_ai_chat: {
    chat: { id: "c1", title: null, model: null, created_at: AT },
    leaf_id: "m2",
    messages: [messageRow],
  },
  allowed_ai_models: [modelRow],
  upsert_ai_models: 2,
  record_ai_moderation_event: moderationRow,
  list_ai_moderation_events: [{ ...moderationRow, score: null }],
};

function fake(answers: Record<string, unknown> = ANSWERS) {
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

  return { user, server, chat: createAiChat({ transport, service }) };
}

const lastArgs = (mock: ReturnType<typeof vi.fn>): unknown =>
  mock.mock.calls.at(-1)?.[2];

const message: AiMessage = {
  id: "m1",
  role: "user",
  parts: [{ type: "text", text: "hi" }],
};

describe("createAiChat", () => {
  it("names the topics", () => {
    expect(aiChatTopic("c1")).toBe("ai-chat:c1");
    expect(aiChatTopic("c1", "chat")).toBe("chat:c1");
    expect(aiChatListTopic("u1")).toBe("ai-chats:u1");
    expect(aiChatListTopic("u1", "lists")).toBe("lists:u1");
  });

  it("creates, reads, lists, updates and removes chats", async () => {
    const { user, server, chat } = fake();
    const created = await chat.chats.create({ organizationId: "o1" }).orThrow();

    expect(created).toMatchObject({
      id: "c1",
      projectId: undefined,
      agentId: "agent",
      visibility: "organization",
      pinned: true,
      temporary: false,
      leafId: "m2",
    });
    expect(created.lastMessageAt.toString()).toBe(AT);
    expect(lastArgs(user)).toEqual({ tenant: "o1", fields: {} });

    await chat.chats
      .create({
        organizationId: "o1",
        input: {
          id: "c1",
          title: "T",
          model: null,
          projectId: "p1",
          agentId: "a",
          visibility: "private",
          pinned: false,
          temporary: true,
          ownerId: "u2",
        },
      })
      .orThrow();

    expect(lastArgs(server)).toEqual({
      tenant: "o1",
      fields: {
        id: "c1",
        title: "T",
        model: null,
        project_id: "p1",
        agent_id: "a",
        visibility: "private",
        pinned: false,
        is_temporary: true,
        owner_id: "u2",
      },
    });

    expect((await chat.chats.get("c1").orThrow()).id).toBe("c1");

    const page = await chat.chats.list().orThrow();

    expect(page.items).toHaveLength(1);
    expect(page.next).toBe(`${AT}|c1`);
    expect(lastArgs(user)).toMatchObject({ tenant: null });

    await chat.chats
      .list({
        organizationId: "o1",
        search: "x",
        projectId: "p1",
        pinned: true,
        archived: true,
        cursor: "a",
        limit: 5,
      })
      .orThrow();

    expect(lastArgs(user)).toEqual({
      tenant: "o1",
      search: "x",
      project: "p1",
      pinned: true,
      archived: true,
      after: "a",
      size: 5,
    });

    const updated = await chat.chats
      .update({
        chatId: "c1",
        patch: {
          title: "New",
          model: "m",
          projectId: null,
          visibility: "private",
          pinned: false,
          archived: true,
        },
      })
      .orThrow();

    expect(updated.visibility).toBe("private");
    expect(lastArgs(user)).toEqual({
      chat: "c1",
      fields: {
        title: "New",
        model: "m",
        project_id: null,
        visibility: "private",
        pinned: false,
        archived: true,
      },
    });

    await chat.chats.update({ chatId: "c1", patch: {} }).orThrow();

    expect(await chat.chats.remove("c1").orThrow()).toBe(true);
    expect(await chat.chats.purge(10).orThrow()).toBe(3);
    expect(lastArgs(server)).toEqual({ batch: 10 });
  });

  it("saves and lists projects", async () => {
    const { user, chat } = fake();

    const project = await chat.projects
      .create({
        organizationId: "o1",
        input: {
          name: "Research",
          instructions: "Be brief",
          defaultModel: null,
          pinned: true,
          archived: false,
        },
      })
      .orThrow();

    expect(project).toMatchObject({
      name: "Research",
      instructions: "",
      defaultModel: "openai/gpt-5",
    });
    expect(project.archivedAt?.toString()).toBe(AT);
    expect(lastArgs(user)).toEqual({
      id: null,
      tenant: "o1",
      fields: {
        name: "Research",
        instructions: "Be brief",
        default_model: null,
        pinned: true,
        archived: false,
      },
    });

    await chat.projects.update({ projectId: "p1", input: {} }).orThrow();

    expect(lastArgs(user)).toEqual({ id: "p1", tenant: null, fields: {} });
    expect(await chat.projects.list("o1").orThrow()).toHaveLength(1);
    expect(await chat.projects.remove("p1").orThrow()).toBe(true);
  });

  it("appends, saves and reads the message tree", async () => {
    const { user, server, chat } = fake();

    expect(
      await chat.messages.appendUser({ chatId: "c1", message }).orThrow(),
    ).toEqual({ messageId: "m1", parentId: undefined, created: true });

    await chat.messages
      .appendUser({
        chatId: "c1",
        message: { ...message, metadata: { a: 1 } },
        trigger: "regenerate-message",
        messageId: "m1",
      })
      .orThrow();

    expect(lastArgs(user)).toEqual({
      chat: "c1",
      message: { ...message, metadata: { a: 1 } },
      trigger: "regenerate-message",
      message_id: "m1",
    });

    const saved = await chat.messages
      .saveAssistant({
        chatId: "c1",
        message: { id: "m2", role: "assistant", parts: [] },
        options: {
          parentId: "m1",
          status: "aborted",
          model: "m",
          format: "ai-sdk-ui",
          native: { id: "m2" },
          runId: "r1",
        },
      })
      .orThrow();

    expect(saved).toEqual({ messageId: "m2", parentId: "m1", created: false });
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      message: { id: "m2", role: "assistant", parts: [] },
      parent_id: "m1",
      status: "aborted",
      model: "m",
      format: "ai-sdk-ui",
      native: { value: { id: "m2" } },
      run: "r1",
    });

    await chat.messages
      .saveAssistant({
        chatId: "c1",
        message: { id: "m2", role: "assistant", parts: [] },
        options: { parentId: "m1" },
      })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({ native: undefined });

    const [first, second] = await chat.messages
      .path({ chatId: "c1", leafId: "m2", native: true })
      .orThrow();

    expect(lastArgs(user)).toEqual({
      chat: "c1",
      leaf: "m2",
      include_native: true,
    });
    expect(first).toMatchObject({
      id: "m1",
      parentId: undefined,
      parts: [{ type: "text", text: "hi" }],
      siblingCount: 2,
      siblingIndex: 1,
      native: undefined,
    });
    expect(first).not.toHaveProperty("metadata");
    expect(second).toMatchObject({
      role: "assistant",
      parts: [],
      metadata: { tokens: 3 },
      format: "ai-sdk-ui",
      native: { id: "m2" },
      status: "aborted",
      siblingCount: 1,
      siblingIndex: 0,
    });

    await chat.messages.path({ chatId: "c1" }).orThrow();

    const [sibling] = await chat.messages
      .siblings({ chatId: "c1", messageId: "m1" })
      .orThrow();

    expect(sibling?.role).toBe("user");
    expect(
      await chat.messages
        .switchBranch({ chatId: "c1", messageId: "m1" })
        .orThrow(),
    ).toBe("m9");
  });

  it("claims, releases and stops runs", async () => {
    const { user, server, chat } = fake();

    expect(
      await chat.runs
        .claim({ chatId: "c1", streamId: "s1", model: "m", messageId: "m2" })
        .orThrow(),
    ).toEqual({ claimed: true, streamId: "s1", runId: "r1" });
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      stream: "s1",
      model: "m",
      message_id: "m2",
      engine: undefined,
      external_run_id: undefined,
    });

    await chat.runs
      .claim({
        chatId: "c1",
        streamId: "s1",
        engine: "workflow",
        externalRunId: "wrun_1",
      })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({
      engine: "workflow",
      external_run_id: "wrun_1",
    });

    await chat.runs.claim({ chatId: "c1", streamId: "s1" }).orThrow();

    expect(
      await chat.runs
        .release({
          chatId: "c1",
          streamId: "s1",
          status: "failed",
          usage: { tokens: 1 },
          generationId: "g",
          error: "boom",
          costMicroUsd: 5,
        })
        .orThrow(),
    ).toBe(true);
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      stream: "s1",
      status: "failed",
      usage: { tokens: 1 },
      generation_id: "g",
      error: "boom",
      cost_micro_usd: 5,
    });

    await chat.runs
      .release({ chatId: "c1", streamId: "s1", status: "cancelled" })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({ status: "cancelled" });

    await chat.runs.release({ chatId: "c1", streamId: "s1" }).orThrow();

    expect(await chat.runs.stop("c1").orThrow()).toEqual({
      streamId: "s1",
      runId: "r1",
    });
    expect(lastArgs(user)).toEqual({ chat: "c1" });
    expect(
      await chat.runs
        .setCost({ generationId: "g", costMicroUsd: 7, usage: { tokens: 2 } })
        .orThrow(),
    ).toBe(false);

    const idle = fake({ request_ai_chat_stop: null });

    expect(await idle.chat.runs.stop("c1").orThrow()).toBeUndefined();
  });

  it("records and decides approvals and policies", async () => {
    const { user, server, chat } = fake();

    const pending = await chat.approvals
      .request({
        chatId: "c1",
        request: { approvalId: "ap1", tool: "search", toolCallId: "t1" },
      })
      .orThrow();

    expect(pending.decision).toBe("pending");
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      approval: {
        approval_id: "ap1",
        tool: "search",
        tool_call_id: "t1",
        input: null,
        run_id: null,
        message_id: null,
        signature: null,
      },
    });

    await chat.approvals
      .request({
        chatId: "c1",
        request: {
          approvalId: "ap1",
          tool: "search",
          toolCallId: "t1",
          input: { q: 1 },
          runId: "r1",
          messageId: "m2",
          signature: "s",
        },
      })
      .orThrow();

    const decided = await chat.approvals
      .decide({ approvalId: "ap1", approved: true, reason: "ok" })
      .orThrow();

    expect(decided).toMatchObject({
      decision: "approved",
      decidedBy: "u1",
      runId: undefined,
      input: { q: "x" },
    });
    expect(decided.decidedAt?.toString()).toBe(AT);
    expect(lastArgs(user)).toEqual({
      approval_id: "ap1",
      approved: true,
      reason: "ok",
    });
    expect(
      await chat.approvals
        .list({ chatId: "c1", approvalIds: ["ap1"] })
        .orThrow(),
    ).toHaveLength(1);
    expect(
      await chat.approvals
        .setPolicy({ organizationId: "o1", tool: "search", policy: "ask" })
        .orThrow(),
    ).toBe("ask");
    expect(await chat.approvals.policies("o1").orThrow()).toEqual({
      search: "deny",
    });
  });

  it("reports the run a claim took over from", async () => {
    const { chat } = fake({
      claim_ai_chat_stream: {
        claimed: true,
        stream_id: "s2",
        run_id: "r2",
        displaced: {
          run_id: "r1",
          stream_id: "s1",
          engine: "workflow",
          external_run_id: "wrun_1",
        },
      },
    });

    expect(
      await chat.runs.claim({ chatId: "c1", streamId: "s2" }).orThrow(),
    ).toEqual({
      claimed: true,
      streamId: "s2",
      runId: "r2",
      displaced: {
        runId: "r1",
        streamId: "s1",
        engine: "workflow",
        externalRunId: "wrun_1",
      },
    });

    const plain = fake();

    expect(
      await plain.chat.runs.claim({ chatId: "c1", streamId: "s1" }).orThrow(),
    ).toEqual({ claimed: true, streamId: "s1", runId: "r1" });
  });

  it("reports a stop the user asked for while the run started", async () => {
    const { server, chat } = fake({
      claim_ai_chat_stream: {
        claimed: true,
        stream_id: "s1",
        run_id: "r1",
        stop_requested: true,
      },
    });

    expect(
      await chat.runs
        .claim({
          chatId: "c1",
          streamId: "s1",
          engine: "workflow",
          externalRunId: "wrun_1",
        })
        .orThrow(),
    ).toEqual({
      claimed: true,
      streamId: "s1",
      runId: "r1",
      stopRequested: true,
    });
    expect(lastArgs(server)).toMatchObject({ external_run_id: "wrun_1" });
  });

  it("keeps a chat's summary through the service role", async () => {
    const { user, server, chat } = fake({
      set_ai_chat_summary: true,
      get_ai_chat: {
        ...chatRow,
        summary: "They talked about invoices.",
        summary_through_id: "m2",
      },
    });

    expect(
      await chat.chats
        .setSummary({
          chatId: "c1",
          summary: "They talked about invoices.",
          throughMessageId: "m2",
        })
        .orThrow(),
    ).toBe(true);
    expect(user).not.toHaveBeenCalled();
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      summary: "They talked about invoices.",
      through_message_id: "m2",
    });

    await chat.chats.setSummary({ chatId: "c1", summary: null }).orThrow();

    expect(lastArgs(server)).toEqual({
      chat: "c1",
      summary: null,
      through_message_id: null,
    });

    expect((await chat.chats.get("c1").orThrow()).summary).toEqual({
      text: "They talked about invoices.",
      throughMessageId: "m2",
    });

    // A summary without the message it covers can't replace any message.
    const half = fake({ get_ai_chat: { ...chatRow, summary: "Only text." } });

    expect((await half.chat.chats.get("c1").orThrow()).summary).toBeUndefined();
  });

  it("records multiple approvals in one service RPC with requestAll", async () => {
    const { user, server, chat } = fake({
      record_ai_tool_approvals: [
        { ...approvalRow, approval_id: "ap1", decision: "pending" },
        { ...approvalRow, approval_id: "ap2", decision: "pending" },
      ],
    });

    const recorded = await chat.approvals
      .requestAll({
        chatId: "c1",
        requests: [
          {
            approvalId: "ap1",
            tool: "send_email",
            toolCallId: "tc1",
            input: { to: "a@b.test" },
            runId: "r1",
            messageId: "m1",
          },
          {
            approvalId: "ap2",
            tool: "delete_file",
            toolCallId: "tc2",
            signature: "sig2",
          },
        ],
      })
      .orThrow();

    expect(recorded.map((row) => row.approvalId)).toEqual(["ap1", "ap2"]);
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      approvals: [
        {
          approval_id: "ap1",
          tool: "send_email",
          tool_call_id: "tc1",
          input: { to: "a@b.test" },
          run_id: "r1",
          message_id: "m1",
          signature: null,
        },
        {
          approval_id: "ap2",
          tool: "delete_file",
          tool_call_id: "tc2",
          input: null,
          run_id: null,
          message_id: null,
          signature: "sig2",
        },
      ],
    });
    expect(user).not.toHaveBeenCalled();
  });

  it("decides approvals together and claims the turn they settle", async () => {
    const { user, server, chat } = fake({
      decide_ai_tool_approvals: {
        continued: true,
        chat_id: "c1",
        stream_id: "s2",
        run_id: "r2",
        external_run_id: "wrun_1",
        message_id: "m2",
        approvals: [approvalRow],
      },
    });

    const decided = await chat.approvals
      .decideAll({
        chatId: "c1",
        decisions: [
          { approvalId: "ap1", approved: true, reason: "ok" },
          { approvalId: "ap2", approved: false },
        ],
      })
      .orThrow();

    expect(decided.turn).toEqual({
      continued: true,
      resumed: false,
      chatId: "c1",
      streamId: "s2",
      runId: "r2",
      externalRunId: "wrun_1",
      messageId: "m2",
      displaced: undefined,
    });
    expect(decided.approvals.map((approval) => approval.decision)).toEqual([
      "approved",
    ]);
    expect(lastArgs(user)).toEqual({
      chat: "c1",
      decisions: [
        { approval_id: "ap1", approved: true, reason: "ok" },
        { approval_id: "ap2", approved: false, reason: null },
      ],
    });
    expect(server).not.toHaveBeenCalled();
  });

  it("says why a decision did not continue the turn", async () => {
    const waiting = fake({
      decide_ai_tool_approvals: {
        continued: false,
        reason: "pending",
        pending: 2,
        approvals: [],
      },
    });

    expect(
      (
        await waiting.chat.approvals
          .decideAll({
            chatId: "c1",
            decisions: [{ approvalId: "ap1", approved: true }],
          })
          .orThrow()
      ).turn,
    ).toEqual({ continued: false, reason: "pending", pending: 2 });

    // An answer the client does not know is read as "not durable", so the
    // caller never resumes a turn the database did not claim.
    const odd = fake({
      decide_ai_tool_approvals: { continued: true, reason: "new" },
    });

    expect(
      await odd.chat.approvals
        .decideAll({
          chatId: "c1",
          decisions: [{ approvalId: "ap1", approved: true }],
        })
        .orThrow(),
    ).toEqual({
      turn: { continued: false, reason: "not_durable", pending: 0 },
      approvals: [],
    });
  });

  it("continues a turn from an approval decided elsewhere", async () => {
    const { user, server, chat } = fake({
      continue_ai_chat_turn: {
        continued: true,
        resumed: true,
        chat_id: "c1",
        stream_id: "s2",
        run_id: "r2",
        external_run_id: "wrun_1",
        message_id: null,
        displaced: { run_id: "r0", engine: "ai-sdk" },
      },
    });

    expect(
      await chat.runs.continueTurn({ approvalId: "ap1" }).orThrow(),
    ).toEqual({
      continued: true,
      resumed: true,
      chatId: "c1",
      streamId: "s2",
      runId: "r2",
      externalRunId: "wrun_1",
      messageId: undefined,
      displaced: {
        runId: "r0",
        streamId: undefined,
        engine: "ai-sdk",
        externalRunId: undefined,
      },
    });
    expect(lastArgs(server)).toEqual({ approval_id: "ap1" });
    expect(user).not.toHaveBeenCalled();

    const done = fake({
      continue_ai_chat_turn: { continued: false, reason: "continued" },
    });

    expect(
      await done.chat.runs.continueTurn({ approvalId: "ap1" }).orThrow(),
    ).toEqual({ continued: false, reason: "continued", pending: 0 });
  });

  it("opens and answers pending inputs", async () => {
    const { user, server, chat } = fake();

    const open = await chat.inputs
      .open({ chatId: "c1", request: { question: "Which?" } })
      .orThrow();

    expect(open).toMatchObject({ answer: null, answeredAt: undefined });
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      input: {
        question: "Which?",
        schema: null,
        run_id: null,
        tool_call_id: null,
      },
    });

    await chat.inputs
      .open({
        chatId: "c1",
        request: {
          question: "Q",
          schema: { type: "string" },
          runId: "r1",
          toolCallId: "t1",
        },
      })
      .orThrow();

    const answered = await chat.inputs
      .answer({ inputId: "i1", answer: "this" })
      .orThrow();

    expect(answered.answer).toBe("this");
    expect(lastArgs(user)).toEqual({ id: "i1", answer: { value: "this" } });
  });

  it("rates messages", async () => {
    const { user, chat } = fake();

    expect(
      await chat.feedback
        .rate({
          chatId: "c1",
          messageId: "m2",
          rating: -1,
          reason: "wrong",
          comment: "no",
        })
        .orThrow(),
    ).toEqual({
      chatId: "c1",
      messageId: "m2",
      rating: -1,
      reason: "wrong",
      comment: undefined,
    });

    await chat.feedback
      .rate({ chatId: "c1", messageId: "m2", rating: 0 })
      .orThrow();

    expect(lastArgs(user)).toMatchObject({ rating: null });

    const cleared = fake({
      rate_ai_message: { chat_id: "c1", message_id: "m2", rating: null },
    });

    expect(
      (
        await cleared.chat.feedback
          .rate({ chatId: "c1", messageId: "m2", rating: 0 })
          .orThrow()
      ).rating,
    ).toBe(0);

    const removed = fake({ rate_ai_message: null });

    expect(
      await removed.chat.feedback
        .rate({ chatId: "c1", messageId: "m2", rating: 0 })
        .orThrow(),
    ).toEqual({
      chatId: "c1",
      messageId: "m2",
      rating: 0,
      reason: undefined,
      comment: undefined,
    });
  });

  it("shares chats by token", async () => {
    const { chat } = fake();
    const link = await chat.shares.create({ chatId: "c1" }).orThrow();

    expect(link).toMatchObject({ id: "sh1", token: "tok", leafId: "m2" });
    expect(await chat.shares.revoke("sh1").orThrow()).toBe(true);

    const [share] = await chat.shares.list("c1").orThrow();

    expect(share).toMatchObject({ createdBy: "u1", revokedAt: undefined });

    const shared = await chat.shares.get("tok").orThrow();

    expect(shared.chat).toMatchObject({ title: "", model: undefined });
    expect(shared.messages).toHaveLength(1);
  });

  it("reads and refreshes the model catalog and moderation", async () => {
    const { server, chat } = fake();
    const [model] = await chat.models.allowed().orThrow();

    expect(model).toMatchObject({
      id: "openai/gpt-5",
      capabilities: {},
      plans: ["pro"],
      enabled: true,
    });

    await chat.models.allowed("o1").orThrow();

    expect(
      await chat.models
        .upsert({ models: [{ id: "openai/gpt-5" }], prune: true })
        .orThrow(),
    ).toBe(2);
    expect(lastArgs(server)).toEqual({
      models: { models: [{ id: "openai/gpt-5" }] },
      prune: true,
    });

    await chat.models.upsert({ models: [] }).orThrow();

    const event = await chat.moderation
      .record({
        event: {
          organizationId: "o1",
          stage: "output",
          action: "redact",
          category: "pii",
        },
      })
      .orThrow();

    expect(event).toMatchObject({ action: "redact", score: 0.9 });
    expect(lastArgs(server)).toMatchObject({
      event: { organization_id: "o1", chat_id: null, score: null },
    });

    await chat.moderation
      .record({
        event: {
          organizationId: "o1",
          stage: "input",
          action: "block",
          chatId: "c1",
          messageId: "m1",
          userId: "u1",
          category: "abuse",
          score: 1,
        },
      })
      .orThrow();

    const [listed] = await chat.moderation
      .list({ organizationId: "o1", size: 5 })
      .orThrow();

    expect(listed?.score).toBeUndefined();

    const blank = fake({
      list_ai_moderation_events: [{ ...moderationRow, category: null }],
    });

    const [none] = await blank.chat.moderation
      .list({ organizationId: "o1" })
      .orThrow();

    expect(none?.category).toBe("");
  });

  it("uses the user transport when no service transport is given", async () => {
    const call = vi.fn(async () => 1);
    const chat = createAiChat({ transport: { call }, schema: "api" });

    expect(await chat.models.upsert({ models: [] }).orThrow()).toBe(1);
    expect(call).toHaveBeenCalledWith("api", "upsert_ai_models", {
      models: { models: [] },
      prune: undefined,
    });
  });

  it("returns database errors as results", async () => {
    const chat = createAiChat({
      transport: {
        call: () =>
          Promise.reject(
            Object.assign(new Error("No chat"), {
              code: "P0002",
              hint: "AI_CHAT_NOT_FOUND",
            }),
          ),
      },
    });

    expect(await chat.chats.get("c1")).toMatchObject({
      ok: false,
      error: { kind: "not_found" },
    });
  });

  it("adds, lists and removes participants", async () => {
    const participant = {
      chat_id: "c1",
      user_id: "u2",
      role: "editor",
      added_by: "u1",
      created_at: AT,
      fields: { note: "hey" },
    };

    const { user, chat } = fake({
      create_ai_chat_participant: participant,
      list_ai_chat_participants: [{ ...participant, role: "viewer" }],
      delete_ai_chat_participant: true,
    });

    const added = await chat.participants
      .add({
        chatId: "c1",
        userId: "u2",
        role: "editor",
        fields: { note: "hey" },
      })
      .orThrow();

    expect(added).toMatchObject({
      chatId: "c1",
      userId: "u2",
      role: "editor",
      addedBy: "u1",
      fields: { note: "hey" },
    });
    expect(added.createdAt?.toString()).toBe(AT);
    expect(lastArgs(user)).toEqual({
      chat: "c1",
      participant: "u2",
      participant_role: "editor",
      fields: { note: "hey" },
    });

    await chat.participants.add({ chatId: "c1", userId: "u2" }).orThrow();

    expect(lastArgs(user)).toEqual({
      chat: "c1",
      participant: "u2",
      participant_role: undefined,
      fields: undefined,
    });

    const [listed] = await chat.participants.list("c1").orThrow();

    expect(listed?.role).toBe("viewer");
    expect(
      await chat.participants.remove({ chatId: "c1", userId: "u2" }).orThrow(),
    ).toBe(true);
    expect(lastArgs(user)).toEqual({ chat: "c1", participant: "u2" });
  });

  it("shares with parties, links and summaries", async () => {
    const participant = {
      chat_id: "c1",
      kind: "team",
      team_id: "t1",
      role: "viewer",
    };

    const { user, chat } = fake({
      create_ai_chat_party: participant,
      delete_ai_chat_party: true,
      list_ai_chat_participants: [participant],
      ai_chat_share_summaries: [
        {
          chat_id: "c1",
          users: [{ user_id: "u2", role: "editor" }, { user_id: "u3" }],
          team_count: 2,
          has_link: true,
        },
        { chat_id: "c2" },
      ],
      create_ai_chat_link: { chat_id: "c1", token: "tok" },
      rotate_ai_chat_link: { chat_id: "c1", token: "tok2" },
      revoke_ai_chat_link: true,
      get_ai_chat_by_link: {
        chat: { id: "c1", title: "T", created_at: AT },
        leaf_id: "m1",
        messages: [],
      },
    });

    const parties = [
      { party: { kind: "team", teamId: "t1" }, value: "t1" },
      { party: { kind: "customer", userId: "u9" }, value: "u9" },
      { party: { kind: "external", email: "a@b.c" }, value: "a@b.c" },
    ] as const;

    for (const { party, value } of parties) {
      await chat.participants.addParty({ chatId: "c1", party }).orThrow();

      expect(lastArgs(user)).toMatchObject({
        party_kind: party.kind,
        party: value,
      });

      await chat.participants.removeParty({ chatId: "c1", party }).orThrow();

      expect(lastArgs(user)).toEqual({
        chat: "c1",
        party_kind: party.kind,
        party: value,
      });
    }

    const summaries = await chat.chats.shareSummaries(["c1", "c2"]).orThrow();

    expect(summaries[0]).toEqual({
      chatId: "c1",
      users: [
        { userId: "u2", role: "editor" },
        { userId: "u3", role: "viewer" },
      ],
      teamCount: 2,
      hasLink: true,
    });
    expect(summaries[1]).toEqual({
      chatId: "c2",
      users: [],
      teamCount: 0,
      hasLink: false,
    });

    expect(await chat.links.create("c1").orThrow()).toEqual({
      chatId: "c1",
      token: "tok",
    });
    expect((await chat.links.rotate("c1").orThrow()).token).toBe("tok2");
    expect(await chat.links.revoke("c1").orThrow()).toBe(true);
    expect((await chat.links.get("tok").orThrow()).chat.id).toBe("c1");
  });

  it("works without a tenant and writes extra fields", async () => {
    const { user, server, chat } = fake({
      ...ANSWERS,
      create_ai_chat: { ...chatRow, organization_id: null },
      upsert_ai_project: { ...projectRow, organization_id: null },
      record_ai_moderation_event: { ...moderationRow, organization_id: null },
    });

    const created = await chat.chats.create({ organizationId: null }).orThrow();

    expect(created.organizationId).toBeUndefined();
    expect(lastArgs(user)).toEqual({ tenant: null, fields: {} });

    const project = await chat.projects
      .create({
        organizationId: null,
        input: { name: "Mine" },
        fields: { color: "red" },
      })
      .orThrow();

    expect(project.organizationId).toBeUndefined();
    expect(lastArgs(user)).toEqual({
      id: null,
      tenant: null,
      fields: { color: "red", name: "Mine" },
    });

    await chat.projects.list(null).orThrow();

    expect(lastArgs(user)).toEqual({ tenant: null });

    await chat.messages
      .appendUser({ chatId: "c1", message, fields: { thread_kind: "q" } })
      .orThrow();

    expect(lastArgs(user)).toMatchObject({
      message: { ...message, fields: { thread_kind: "q" } },
    });

    const event = await chat.moderation
      .record({
        event: { stage: "input", action: "flag", category: "pii" },
        fields: { lang: "en" },
      })
      .orThrow();

    expect(event.organizationId).toBeUndefined();
    expect(lastArgs(server)).toMatchObject({
      event: { organization_id: null, fields: { lang: "en" } },
    });
  });

  it("stores the SDK's own message with parts: native", async () => {
    const user = vi.fn(
      async (_schema: string, fn: string, _args: Record<string, unknown>) =>
        ANSWERS[fn],
    );

    const server = vi.fn(
      async (_schema: string, fn: string, _args: Record<string, unknown>) =>
        ANSWERS[fn],
    );

    const chat = createAiChat({
      transport: { call: user },
      service: { call: server },
      messages: { key: "uuid", tree: false, parts: "native" },
    });

    const raw = {
      id: "m1",
      role: "user",
      parts: [{ type: "step-start" }],
      metadata: { a: 1 },
    };

    await chat.messages
      .appendUser({ chatId: "c1", message, native: raw })
      .orThrow();

    expect(lastArgs(user)).toMatchObject({ message: raw });

    await chat.messages
      .appendUser({
        chatId: "c1",
        message,
        native: { ...raw, metadata: undefined },
      })
      .orThrow();

    expect(lastArgs(user)).toMatchObject({
      message: { id: "m1", role: "user", parts: [{ type: "step-start" }] },
    });

    await chat.messages.appendUser({ chatId: "c1", message }).orThrow();

    expect(lastArgs(user)).toMatchObject({ message });

    await chat.messages
      .saveAssistant({
        chatId: "c1",
        message: { ...message, role: "assistant" },
        options: { parentId: "m1", native: { ...raw, role: "assistant" } },
      })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({
      message: { role: "assistant", parts: [{ type: "step-start" }] },
      format: "native",
    });
    expect(lastArgs(server)).not.toHaveProperty("native");

    await chat.messages
      .saveAssistant({
        chatId: "c1",
        message: { ...message, role: "assistant" },
        options: { parentId: "m1" },
      })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({ native: undefined });

    const reader = fake({
      ai_message_path: [
        {
          ...messageRow,
          author_id: "u1",
          format: "native",
          parts: [{ type: "step-start" }],
          metadata: { a: 1 },
        },
        { ...messageRow, id: "m2", format: "native", parts: null },
      ],
    });

    const [first, second] = await reader.chat.messages
      .path({ chatId: "c1" })
      .orThrow();

    expect(first).toMatchObject({
      authorId: "u1",
      parts: [],
      native: {
        id: "m1",
        role: "user",
        parts: [{ type: "step-start" }],
        metadata: { a: 1 },
      },
    });
    expect(second?.native).toEqual({ id: "m2", role: "user", parts: [] });
  });
});

describe("ai-chat chats about a record", () => {
  const region = v.object({ region: v.picklist(["eu", "us"]) });

  const bound = {
    ...chatRow,
    subject_type: "contact",
    subject_id: "p1",
    fields: { region: "eu" },
  };

  it("creates a chat about a record and reads its subject back", async () => {
    const { chat, user } = fake({ create_ai_chat: bound });

    const created = await chat.chats
      .create({
        organizationId: "o1",
        input: { subject: { type: "contact", id: "p1" } },
      })
      .orThrow();

    expect(lastArgs(user)).toEqual({
      tenant: "o1",
      fields: { subject_type: "contact", subject_id: "p1" },
    });
    expect(created.subject).toEqual({ type: "contact", id: "p1" });
  });

  it("reads a chat with half a subject as one about no record", async () => {
    const { chat } = fake({
      get_ai_chat: { ...chatRow, subject_type: "contact", subject_id: null },
    });

    expect((await chat.chats.get("c1").orThrow()).subject).toBeUndefined();
  });

  it("lists the chats about a record, with their extra fields", async () => {
    const user = vi.fn(
      async (_schema: string, _fn: string, _args: Record<string, unknown>) => [
        bound,
      ],
    );

    const chat = createAiChat({ transport: { call: user }, fields: region });

    const chats = await chat.chats
      .listForSubject({
        organizationId: "o1",
        subject: { type: "contact", id: "p1" },
        limit: 5,
      })
      .orThrow();

    expect(user.mock.calls.at(-1)?.[1]).toBe("list_ai_chats_for_subject");
    expect(lastArgs(user)).toEqual({
      tenant: "o1",
      subject_type: "contact",
      subject_id: "p1",
      size: 5,
    });
    expect(chats[0]).toMatchObject({ id: "c1", region: "eu" });
  });

  it("fails the list when a chat's extra fields do not parse", async () => {
    const user = vi.fn(async () => [{ ...bound, fields: { region: "mars" } }]);
    const chat = createAiChat({ transport: { call: user }, fields: region });

    const listed = await chat.chats.listForSubject({
      organizationId: "o1",
      subject: { type: "contact", id: "p1" },
    });

    expect(listed.ok).toBe(false);
  });

  it("adds and removes a contact as a participant", async () => {
    const { chat, user } = fake({
      create_ai_chat_party: {
        chat_id: "c1",
        kind: "contact",
        contact_id: "p1",
        role: "viewer",
      },
      delete_ai_chat_party: true,
    });

    const party = { kind: "contact", contactId: "p1" } as const;

    const added = await chat.participants
      .addParty({ chatId: "c1", party })
      .orThrow();

    expect(lastArgs(user)).toMatchObject({
      party_kind: "contact",
      party: "p1",
    });
    expect(added).toMatchObject({ kind: "contact", contactId: "p1" });

    await chat.participants.removeParty({ chatId: "c1", party }).orThrow();

    expect(lastArgs(user)).toEqual({
      chat: "c1",
      party_kind: "contact",
      party: "p1",
    });
  });

  it("sets a run's cost by its id and uses an approval once", async () => {
    const { chat, server } = fake({
      set_ai_run_cost: true,
      consume_ai_tool_approval: approvalRow,
    });

    expect(
      await chat.runs.setCost({ runId: "r1", costMicroUsd: 9 }).orThrow(),
    ).toBe(true);
    expect(lastArgs(server)).toEqual({
      generation_id: null,
      cost_micro_usd: 9,
      usage: undefined,
      run: "r1",
    });

    await chat.approvals
      .consume({ approvalId: "ap1", input: undefined })
      .orThrow();

    expect(lastArgs(server)).toEqual({ approval_id: "ap1", input: null });

    await chat.approvals
      .consume({ approvalId: "ap1", input: { q: "x" } })
      .orThrow();

    expect(lastArgs(server)).toEqual({ approval_id: "ap1", input: { q: "x" } });
  });
});

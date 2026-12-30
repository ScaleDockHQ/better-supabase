import type { ModelMessage, UIMessage } from "ai";

import { describe, expect, it } from "vitest";

import {
  settleInterruptedToolCalls,
  withStableToolInputs,
} from "../../src/ai-sdk/index.ts";
import { expectStablePromptPrefix } from "../../src/testing/prompt-cache.ts";

describe("settleInterruptedToolCalls", () => {
  it("settles dangling tool calls before the latest user message into deterministic outputs", () => {
    const messages: UIMessage[] = [
      { id: "u1", role: "user", parts: [{ type: "text", text: "Run tools" }] },
      {
        id: "a1",
        role: "assistant",
        parts: [
          {
            type: "tool-lookup",
            toolCallId: "c1",
            state: "input-available",
            input: { q: "invoice" },
          },
          {
            type: "tool-delete",
            toolCallId: "c2",
            state: "approval-requested",
            input: { id: "1" },
            approval: { id: "apr1" },
          },
          {
            type: "tool-send",
            toolCallId: "c3",
            state: "approval-responded",
            input: { to: "a@b.test" },
            approval: { id: "apr2", approved: true },
          },
          {
            type: "tool-web_search",
            toolCallId: "c4",
            state: "input-available",
            input: { q: "provider" },
            providerExecuted: true,
          },
        ],
      },
      { id: "u2", role: "user", parts: [{ type: "text", text: "Try again" }] },
    ];

    const settled = settleInterruptedToolCalls(messages);
    const assistant = settled[1];

    expect(assistant?.parts).toEqual([
      {
        type: "tool-lookup",
        toolCallId: "c1",
        state: "output-error",
        input: { q: "invoice" },
        errorText: "Interrupted before the tool completed.",
      },
      {
        type: "tool-delete",
        toolCallId: "c2",
        state: "output-denied",
        input: { id: "1" },
        approval: {
          id: "apr1",
          approved: false,
          reason: "Interrupted before approval was answered.",
        },
      },
      {
        type: "tool-send",
        toolCallId: "c3",
        state: "output-error",
        input: { to: "a@b.test" },
        errorText: "Interrupted before the approved tool ran.",
      },
      {
        type: "tool-web_search",
        toolCallId: "c4",
        state: "input-available",
        input: { q: "provider" },
        providerExecuted: true,
      },
    ]);
  });

  it("leaves active tool approvals after the latest user message untouched", () => {
    const messages: UIMessage[] = [
      { id: "u1", role: "user", parts: [{ type: "text", text: "Send it" }] },
      {
        id: "a1",
        role: "assistant",
        parts: [
          {
            type: "tool-send",
            toolCallId: "c1",
            state: "approval-requested",
            input: {},
            approval: { id: "apr1" },
          },
        ],
      },
    ];

    const settled = settleInterruptedToolCalls(messages);

    expect(settled[1]).toBe(messages[1]);
  });
});

describe("withStableToolInputs", () => {
  it("sorts nested object keys deterministically in tool-call inputs and tool-result outputs", () => {
    const turn1: ModelMessage[] = [
      { role: "user", content: "Check customer" },
      {
        role: "assistant",
        content: [
          {
            type: "tool-call",
            toolCallId: "c1",
            toolName: "lookup",
            input: { z: 1, a: { d: true, b: [2, { y: "x", m: "n" }] } },
          },
        ],
      },
      {
        role: "tool",
        content: [
          {
            type: "tool-result",
            toolCallId: "c1",
            toolName: "lookup",
            output: {
              type: "json",
              value: { status: "ok", customer: { name: "Ada", id: "1" } },
            },
          },
        ],
      },
    ];

    // Same data after Postgres jsonb key reordering, plus a new user turn.
    const turn2: ModelMessage[] = [
      { role: "user", content: "Check customer" },
      {
        role: "assistant",
        content: [
          {
            type: "tool-call",
            toolCallId: "c1",
            toolName: "lookup",
            input: { a: { b: [2, { m: "n", y: "x" }], d: true }, z: 1 },
          },
        ],
      },
      {
        role: "tool",
        content: [
          {
            type: "tool-result",
            toolCallId: "c1",
            toolName: "lookup",
            output: {
              type: "json",
              value: { customer: { id: "1", name: "Ada" }, status: "ok" },
            },
          },
        ],
      },
      { role: "user", content: "And their invoices?" },
    ];

    const stable1 = withStableToolInputs(turn1);
    const stable2 = withStableToolInputs(turn2);

    expectStablePromptPrefix(stable1, stable2);
  });
});

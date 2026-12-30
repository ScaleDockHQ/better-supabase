import type {
  DynamicToolUIPart,
  ModelMessage,
  ToolUIPart,
  UIMessage,
} from "ai";

import { isRecord } from "../core/block-helpers.ts";

/** Copy used when `settleInterruptedToolCalls` closes dangling tool calls. */
export interface SettleInterruptedToolCallsOptions {
  /** Error text for an interrupted `input-available` tool call. */
  readonly interruptedReason?: string;
  /** Denial reason for an unanswered `approval-requested` tool call. */
  readonly approvalDeniedReason?: string;
  /**
   * Error text for an approved `approval-responded` tool call that never
   * finished.
   */
  readonly approvalInterruptedReason?: string;
}

const DEFAULT_INTERRUPTED_REASON = "Interrupted before the tool completed.";

const DEFAULT_APPROVAL_DENIED_REASON =
  "Interrupted before approval was answered.";

const DEFAULT_APPROVAL_INTERRUPTED_REASON =
  "Interrupted before the approved tool ran.";

type UIPart = UIMessage["parts"][number];

type ToolPart = ToolUIPart | DynamicToolUIPart;

function isToolPart(part: UIPart): part is ToolPart {
  return part.type === "dynamic-tool" || part.type.startsWith("tool-");
}

function settleToolPart(
  part: ToolPart,
  reasons: {
    readonly interrupted: string;
    readonly approvalDenied: string;
    readonly approvalInterrupted: string;
  },
): UIPart {
  if (part.providerExecuted === true) {
    return part;
  }

  switch (part.state) {
    case "approval-requested": {
      return {
        ...part,
        state: "output-denied",
        approval: {
          ...part.approval,
          approved: false,
          reason: reasons.approvalDenied,
        },
      };
    }

    case "approval-responded": {
      if (!part.approval.approved) {
        return part;
      }

      const { approval: _approval, ...rest } = part;

      return {
        ...rest,
        state: "output-error",
        errorText: reasons.approvalInterrupted,
      };
    }

    case "input-available": {
      return { ...part, state: "output-error", errorText: reasons.interrupted };
    }

    case "input-streaming":
    case "output-available":
    case "output-denied":
    case "output-error": {
      return part;
    }

    default: {
      const unreachable: never = part;

      return unreachable;
    }
  }
}

/**
 * Turns dangling, incomplete tool calls in assistant messages before the latest
 * user message into deterministic error or denied outputs so conversion keeps
 * them in place instead of dropping them and shifting the cached prompt
 * prefix.
 */
export function settleInterruptedToolCalls<
  UI_MESSAGE extends UIMessage = UIMessage,
>(
  messages: readonly UI_MESSAGE[],
  options: SettleInterruptedToolCallsOptions = {},
): UI_MESSAGE[] {
  const lastUserIndex = messages.findLastIndex(
    (message) => message.role === "user",
  );

  if (lastUserIndex <= 0) {
    return [...messages];
  }

  const reasons = {
    interrupted: options.interruptedReason ?? DEFAULT_INTERRUPTED_REASON,
    approvalDenied:
      options.approvalDeniedReason ?? DEFAULT_APPROVAL_DENIED_REASON,
    approvalInterrupted:
      options.approvalInterruptedReason ?? DEFAULT_APPROVAL_INTERRUPTED_REASON,
  };

  return messages.map((message, index) => {
    if (index >= lastUserIndex || message.role !== "assistant") {
      return message;
    }

    const parts = message.parts.map((part) =>
      isToolPart(part) ? settleToolPart(part, reasons) : part,
    );

    const changed = parts.some((part, i) => part !== message.parts[i]);

    return changed ? { ...message, parts } : message;
  });
}

function compareKeys(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function canonicalizeValue(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map(canonicalizeValue);
  }

  if (!isRecord(value)) {
    return value;
  }

  const sorted: Record<string, unknown> = {};

  for (const key of Object.keys(value).toSorted(compareKeys)) {
    const entry = value[key];

    if (entry !== undefined) {
      sorted[key] = canonicalizeValue(entry);
    }
  }

  return sorted;
}

/**
 * Recursively sorts object keys in tool-call inputs and tool-result outputs so
 * Postgres `jsonb` key reordering never shifts earlier prompt bytes and breaks
 * prompt caching.
 */
export function withStableToolInputs(
  messages: readonly ModelMessage[],
): ModelMessage[] {
  return messages.map((message) => {
    if (message.role === "assistant" && Array.isArray(message.content)) {
      const hasToolCall = message.content.some(
        (part) => part.type === "tool-call",
      );

      if (!hasToolCall) {
        return message;
      }

      const content = message.content.map((part) =>
        part.type === "tool-call"
          ? { ...part, input: canonicalizeValue(part.input) }
          : part,
      );

      return { ...message, content };
    }

    if (message.role === "tool" && Array.isArray(message.content)) {
      const hasToolResult = message.content.some(
        (part) => part.type === "tool-result",
      );

      if (!hasToolResult) {
        return message;
      }

      const content = message.content.map((part) => {
        if (part.type !== "tool-result") {
          return part;
        }

        // SAFETY: canonicalizeValue preserves the tool-result output union shape while sorting nested object keys.
        const output = canonicalizeValue(part.output) as typeof part.output;

        return { ...part, output };
      });

      return { ...message, content };
    }

    return message;
  });
}

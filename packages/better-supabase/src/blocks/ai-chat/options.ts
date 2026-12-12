import type { BlockOptionsSchema } from "../options.ts";
import type { AiChatMessageStorage } from "./option-types.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.ai-chat.options`. */
export type AiChatSqlOptions = {
  readonly topic?: string;
  readonly listTopic?: string;
  /**
   * The values a chat's `mode` may take. A check constraint enforces them and
   * the generated client types `mode` as their union. Any text when unset.
   */
  readonly modes?: readonly string[];
  readonly temporaryTtl?: unknown;
  readonly staleAfter?: unknown;
  readonly sandboxIdleAfter?: number;
  /**
   * How long moderation events stay before `purge_ai_moderation_events` deletes
   * them, such as `"180 days"` (the default).
   */
  readonly moderationRetention?: unknown;
  readonly meterUsage?: boolean;
  readonly inputMeter?: string;
  readonly outputMeter?: string;
  /** The usage meter of a run's cost in micro-dollars. */
  readonly costMeter?: string;
  /** `false` makes the tenant optional: chats and projects outside a tenant. */
  readonly tenant?: boolean;
  readonly messages?: AiChatMessageStorage;
  /**
   * The function that tells whether a user belongs to a team, such as
   * `public.is_team_member`.
   */
  readonly teamMembership?: string;
  /**
   * Where tool approvals are decided. `"table"` (the default) keeps them on
   * `ai_tool_approvals`; `"block"` files each waiting tool call on the
   * approvals block under the tenant's approval rules and consumes it once
   * against the tool input's fingerprint.
   */
  readonly approvals?: "table" | "block";
  /**
   * The subject type of the approval requests `approvals: "block"` files.
   * Default `ai_tool_approval`.
   */
  readonly approvalSubject?: string;
};

export const aiChatSqlOptions: BlockOptionsSchema<AiChatSqlOptions> =
  blockOptions<AiChatSqlOptions>({
    topic: option.string({ default: "ai-chat", client: true }),
    listTopic: option.string({ default: "ai-chats", client: true }),
    modes: option.strings({ client: true }),
    temporaryTtl: option.unknown(),
    staleAfter: option.unknown(),
    sandboxIdleAfter: option.number({ default: 600 }),
    moderationRetention: option.unknown(),
    meterUsage: option.boolean({ default: true }),
    inputMeter: option.string({ default: "ai.input_tokens" }),
    outputMeter: option.string({ default: "ai.output_tokens" }),
    costMeter: option.string({ default: "ai.cost_micro_usd" }),
    tenant: option.boolean({ default: true }),
    messages: option.unknown<AiChatMessageStorage>({ client: true }),
    teamMembership: option.string(),
    approvals: option.string<"table" | "block">({ default: "table" }),
    approvalSubject: option.string({ default: "ai_tool_approval" }),
  });

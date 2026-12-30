import type {
  ExtraColumn,
  BlockSqlContext,
  BlockSqlContractFunction,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { AiChatTable } from "./ai-chat-tables.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { schemaPreamble } from "../shared.ts";
import { aiChatDurable } from "./ai-chat-durable.ts";
import { aiChatFunctions } from "./ai-chat-functions.ts";
import {
  AI_CHAT_NAMES,
  APPROVALS,
  CHATS,
  FEEDBACK,
  HARNESS,
  INPUTS,
  LINKS,
  MESSAGES,
  MODELS,
  MODERATION,
  PARTICIPANTS,
  POLICIES,
  PROJECTS,
  RUNS,
  SANDBOXES,
  SHARES,
  SOURCES,
  STEPS,
} from "./ai-chat-names.ts";
import {
  HANDOFFS,
  RUN_EVENTS,
  runEvidenceFunctions,
  runEvidenceTables,
} from "./ai-chat-run-evidence.ts";
import { sandboxFunctions, sandboxTable } from "./ai-chat-sandboxes.ts";
import { AI_CHAT_CONTRIBUTES } from "./ai-chat-shares.ts";
import {
  AI_CHAT_EXTRA_OPTIONS,
  aiChatTables,
  isAiChatTable,
  NOTICES,
} from "./ai-chat-tables.ts";
import { AI_CHAT_UPGRADES } from "./ai-chat-upgrades.ts";
import { moduleOperations } from "./permissions-model.ts";

type Columns<T> = { readonly [K in keyof T]: string };

/**
 * Every logical column of `table`, quoted. Each is read on use, so a column the
 * app's table lacks throws only where a builder reads it unguarded.
 */
function columnsOf<T extends Readonly<Record<string, string>>>(
  ctx: BlockSqlContext,
  table: string,
  spec: T,
): Columns<T> {
  const columns = {};

  for (const key of Object.keys(spec)) {
    Object.defineProperty(columns, key, {
      enumerable: true,
      get: () => ctx.col(table, key),
    });
  }

  // SAFETY: the object has a getter for each of spec's own keys.
  return columns as Columns<T>;
}

/** The quoted column names of every `ai-chat` table, for the SQL builders. */
export interface AiChatColumns {
  readonly projects: Columns<typeof PROJECTS>;
  readonly chats: Columns<typeof CHATS>;
  readonly participants: Columns<typeof PARTICIPANTS>;
  readonly messages: Columns<typeof MESSAGES>;
  readonly runs: Columns<typeof RUNS>;
  readonly approvals: Columns<typeof APPROVALS>;
  readonly policies: Columns<typeof POLICIES>;
  readonly inputs: Columns<typeof INPUTS>;
  readonly sources: Columns<typeof SOURCES>;
  readonly feedback: Columns<typeof FEEDBACK>;
  readonly notices: Columns<typeof NOTICES>;
  readonly shares: Columns<typeof SHARES>;
  readonly links: Columns<typeof LINKS>;
  readonly models: Columns<typeof MODELS>;
  readonly moderation: Columns<typeof MODERATION>;
  readonly steps: Columns<typeof STEPS>;
  readonly harness: Columns<typeof HARNESS>;
  readonly sandboxes: Columns<typeof SANDBOXES>;
  readonly events: Columns<typeof RUN_EVENTS>;
  readonly handoffs: Columns<typeof HANDOFFS>;
}

/** What the function builders read: names, permissions and topics. */
export interface AiChatNames {
  readonly c: AiChatColumns;
  readonly t: { readonly [K in keyof AiChatColumns]: string };
  readonly perm: {
    readonly read: string;
    readonly create: string;
    readonly share: string;
    readonly moderate: string;
    readonly admin: string;
  };
  readonly topic: string;
  readonly listTopic: string;
  readonly temporaryTtl: string;
  readonly staleAfter: string;
  /** How long moderation events stay before `purge_ai_moderation_events`. */
  readonly moderationRetention: string;
  /** Seconds a sandbox may sit unused before the idle-stop claim takes it. */
  readonly sandboxIdleAfter: number;
  /** The columns your schema files add, which the chats table gets. */
  readonly chatExtras: readonly ExtraColumn[];
  /** The app columns of each table (`AI_CHAT_EXTRA_OPTIONS`). */
  readonly extras: { readonly [K in AiChatTable]: readonly ExtraColumn[] };
  /** `options.tenant: false`: chats and projects may have no tenant. */
  readonly tenantless: boolean;
  readonly messages: AiChatMessageMode;
  /**
   * `(team, user) returns boolean`: the app's function, or the teams module's
   * members table; `undefined` when neither exists, which refuses team
   * participants.
   */
  readonly teamMember: (team: string, user: string) => string | undefined;
}

/** How `options.messages` stores the messages. */
export interface AiChatMessageMode {
  /** `uuid` ids instead of client-made text ids. */
  readonly uuid: boolean;
  /** The SQL type of a message id. */
  readonly idType: "uuid" | "text";
  /** A tree with branches (`parent_id`), or one linear list per chat. */
  readonly tree: boolean;
  /** `parts` holds the SDK's own parts instead of the canonical ones. */
  readonly native: boolean;
  /**
   * `expression` (text) as a message id: through `ai_message_key`, which
   * rejects a malformed uuid, when ids are uuids.
   */
  readonly id: (expression: string) => string;
}

const MESSAGE_KEYS: ReadonlySet<string> = new Set(["key", "tree", "parts"]);

/** Reads `options.messages`: `{ key: "text" | "uuid", tree, parts }`. */
function messageMode(ctx: BlockSqlContext): AiChatMessageMode {
  const value: unknown = ctx.option("messages") ?? {};
  const at = "blocks.ai-chat.options.messages";

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${at} must be an object`);
  }

  const entries = new Map<string, unknown>(Object.entries(value));

  for (const key of entries.keys()) {
    if (!MESSAGE_KEYS.has(key)) {
      throw new TypeError(`${at} has no key "${key}"`);
    }
  }

  const key = entries.get("key") ?? "text";
  const tree = entries.get("tree") ?? ctx.has("messages", "parent");
  const parts = entries.get("parts") ?? "canonical";

  if (key !== "text" && key !== "uuid") {
    throw new TypeError(`${at}.key must be "text" or "uuid"`);
  }

  if (typeof tree !== "boolean") {
    throw new TypeError(`${at}.tree must be a boolean`);
  }

  if (parts !== "canonical" && parts !== "native") {
    throw new TypeError(`${at}.parts must be "canonical" or "native"`);
  }

  if (tree && !ctx.has("messages", "parent")) {
    throw new TypeError(
      `${at}.tree needs a parent column; map blocks.ai-chat.columns.messages.parent to one or set tree: false`,
    );
  }

  const uuid = key === "uuid";

  return {
    uuid,
    idType: uuid ? "uuid" : "text",
    tree,
    native: parts === "native",
    id: (expression) =>
      uuid ? `${ctx.fn("ai_message_key")}(${expression})` : expression,
  };
}

/**
 * The keys of a write's `fields` that aren't columns, which an extra column may
 * not take. Chats and projects read their extra columns from `fields` itself;
 * every other table from `fields` under its own key.
 */
const EXTRA_RESERVED: { readonly [K in AiChatTable]?: readonly string[] } = {
  projects: ["organization_id", "owner_id", "default_model", "archived"],
};

function extrasOf(ctx: BlockSqlContext): AiChatNames["extras"] {
  const extras: Partial<Record<AiChatTable, readonly ExtraColumn[]>> = {};

  for (const table of Object.keys(AI_CHAT_EXTRA_OPTIONS)) {
    if (isAiChatTable(table)) {
      extras[table] = ctx.extraColumns(table, [
        ...(table === "chats" ? CHAT_KEYS : ["fields"]),
        ...(EXTRA_RESERVED[table] ?? []),
      ]);
    }
  }

  // SAFETY: the loop sets every key of AI_CHAT_EXTRA_OPTIONS.
  return extras as AiChatNames["extras"];
}

/** The keys a chat read returns, which no extra column may shadow. */
const CHAT_KEYS: readonly string[] = [
  "id",
  "organization_id",
  "owner_id",
  "project_id",
  "agent_id",
  "title",
  "model",
  "visibility",
  "mode",
  "pinned",
  "archived_at",
  "is_temporary",
  "expires_at",
  "current_leaf_id",
  "active_stream_id",
  "active_run_id",
  "last_message_at",
  "created_at",
  "updated_at",
  "fields",
];

const TOPIC = /^[a-z][a-z0-9_-]{0,30}$/;

const INTERVAL =
  /^\d{1,6} (?:second|minute|hour|day|week)s?(?: \d{1,6} (?:second|minute|hour|day|week)s?)*$/;

function topicOption(
  ctx: BlockSqlContext,
  name: string,
  fallback: string,
): string {
  const value = ctx.text(name, fallback);

  if (!TOPIC.test(value)) {
    throw new TypeError(
      `blocks.ai-chat.options.${name} must be a lowercase name of at most 31 characters`,
    );
  }

  return value;
}

function intervalOption(
  ctx: BlockSqlContext,
  name: string,
  fallback: string,
): string {
  const value = ctx.text(name, fallback);

  if (!INTERVAL.test(value)) {
    throw new TypeError(
      `blocks.ai-chat.options.${name} must be an interval such as "1 day" or "10 minutes"`,
    );
  }

  return value;
}

function sandboxIdleAfter(ctx: BlockSqlContext): number {
  const value = ctx.number("sandboxIdleAfter", 600);

  if (!Number.isInteger(value) || value < 1) {
    throw new TypeError(
      "blocks.ai-chat.options.sandboxIdleAfter must be a whole number of seconds",
    );
  }

  return value;
}

const FUNCTION_NAME = /^[a-z_][a-z0-9_]*(?:\.[a-z_][a-z0-9_]*)?$/;

/**
 * Whether a user belongs to a team: `options.teamMembership` names the app's
 * function, and without it the teams module's members table answers.
 */
function teamMember(ctx: BlockSqlContext): AiChatNames["teamMember"] {
  const named = ctx.option("teamMembership");

  if (named !== undefined && named !== null) {
    if (typeof named !== "string" || !FUNCTION_NAME.test(named)) {
      throw new TypeError(
        'blocks.ai-chat.options.teamMembership must be a function name such as "public.is_team_member"',
      );
    }

    const name = named.split(".").map(sqlIdent).join(".");

    return (team, user) => `${name}(${team}, ${user})`;
  }

  if (!ctx.installed("teams") || ctx.of("teams").mode === "custom") {
    return () => undefined;
  }

  const teams = ctx.of("teams");

  return (team, user) =>
    `exists (select 1 from ${teams.table("members")} tm where tm.${teams.col("members", "team")}::text = ${team}::text and tm.${teams.col("members", "user")} = ${user})`;
}

function namesOf(ctx: BlockSqlContext): AiChatNames {
  const permissions = moduleOperations("ai-chat");
  const topic = topicOption(ctx, "topic", "ai-chat");
  const listTopic = topicOption(ctx, "listTopic", "ai-chats");

  if (topic === listTopic) {
    throw new TypeError(
      "blocks.ai-chat.options.topic and listTopic must differ",
    );
  }

  const extras = extrasOf(ctx);

  return {
    c: {
      projects: columnsOf(ctx, "projects", PROJECTS),
      chats: columnsOf(ctx, "chats", CHATS),
      participants: columnsOf(ctx, "participants", PARTICIPANTS),
      messages: columnsOf(ctx, "messages", MESSAGES),
      runs: columnsOf(ctx, "runs", RUNS),
      approvals: columnsOf(ctx, "approvals", APPROVALS),
      policies: columnsOf(ctx, "policies", POLICIES),
      inputs: columnsOf(ctx, "inputs", INPUTS),
      sources: columnsOf(ctx, "sources", SOURCES),
      feedback: columnsOf(ctx, "feedback", FEEDBACK),
      notices: columnsOf(ctx, "notices", NOTICES),
      shares: columnsOf(ctx, "shares", SHARES),
      links: columnsOf(ctx, "links", LINKS),
      models: columnsOf(ctx, "models", MODELS),
      moderation: columnsOf(ctx, "moderation", MODERATION),
      steps: columnsOf(ctx, "steps", STEPS),
      harness: columnsOf(ctx, "harness", HARNESS),
      sandboxes: columnsOf(ctx, "sandboxes", SANDBOXES),
      events: columnsOf(ctx, "events", RUN_EVENTS),
      handoffs: columnsOf(ctx, "handoffs", HANDOFFS),
    },
    t: {
      projects: ctx.table("projects"),
      chats: ctx.table("chats"),
      participants: ctx.table("participants"),
      messages: ctx.table("messages"),
      runs: ctx.table("runs"),
      approvals: ctx.table("approvals"),
      policies: ctx.table("policies"),
      inputs: ctx.table("inputs"),
      sources: ctx.table("sources"),
      feedback: ctx.table("feedback"),
      notices: ctx.table("notices"),
      shares: ctx.table("shares"),
      links: ctx.table("links"),
      models: ctx.table("models"),
      moderation: ctx.table("moderation"),
      steps: ctx.table("steps"),
      harness: ctx.table("harness"),
      sandboxes: ctx.table("sandboxes"),
      events: ctx.table("events"),
      handoffs: ctx.table("handoffs"),
    },
    perm: {
      read: ctx.permission("read", permissions.read),
      create: ctx.permission("create", permissions.create),
      share: ctx.permission("share", permissions.share),
      moderate: ctx.permission("moderate", permissions.moderate),
      admin: ctx.permission("manage", permissions.manage),
    },
    topic,
    listTopic,
    temporaryTtl: intervalOption(ctx, "temporaryTtl", "1 day"),
    staleAfter: intervalOption(ctx, "staleAfter", "10 minutes"),
    moderationRetention: intervalOption(ctx, "moderationRetention", "180 days"),
    sandboxIdleAfter: sandboxIdleAfter(ctx),
    chatExtras: extras.chats,
    extras,
    tenantless: !ctx.flag("tenant", true),
    messages: messageMode(ctx),
    teamMember: teamMember(ctx),
  };
}

function realtime(ctx: BlockSqlContext, names: AiChatNames): string {
  const chatReceive = ctx.trigger("ai_chat_receive");
  const listReceive = ctx.trigger("ai_chats_receive");
  const prefix = `${names.topic}:`;

  return `-- A chat's readers join ${names.topic}:{chatId}; each user joins
-- ${names.listTopic}:{userId} for their sidebar. Payloads carry ids only.
do $$
begin
  if to_regclass('realtime.messages') is not null then
        ${renderPolicy(
          makePolicy({
            table: "realtime.messages",
            name: chatReceive,
            command: "select",
            roles: ["authenticated"],
            using: `realtime.messages.extension = 'broadcast'
        and (select realtime.topic()) like ${sqlString(`${prefix}%`)}
        and substr((select realtime.topic()), ${String(prefix.length + 1)}) ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        and ${ctx.fn("ai_chat_can_read")}(substr((select realtime.topic()), ${String(prefix.length + 1)})::uuid)`,
          }),
          { target: "realtime.messages" },
        )}
        ${renderPolicy(
          makePolicy({
            table: "realtime.messages",
            name: listReceive,
            command: "select",
            roles: ["authenticated"],
            using: `realtime.messages.extension = 'broadcast'
        and (select realtime.topic()) = ${sqlString(`${names.listTopic}:`)} || (select auth.uid())::text`,
          }),
          { target: "realtime.messages" },
        )}
  end if;
end;
$$;`;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const names = namesOf(ctx);

  return `${schemaPreamble(ctx)}
${aiChatTables(ctx, names)}

${runEvidenceTables(ctx, names)}

${aiChatFunctions(ctx, names, layout)}

${sandboxTable(ctx, names)}

${sandboxFunctions(ctx, names)}

${aiChatDurable(ctx, names)}

${runEvidenceFunctions(ctx, names)}

${realtime(ctx, names)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  const fn = (
    name: string,
    args: readonly string[],
    returns = "jsonb",
  ): BlockSqlContractFunction => ({ name, args, returns });

  return [
    fn("ai_chat_can_read", ["uuid"], "boolean"),
    fn("create_ai_chat", ["{id}", "jsonb"]),
    fn("update_ai_chat", ["uuid", "jsonb"]),
    fn("delete_ai_chat", ["uuid"], "boolean"),
    fn("get_ai_chat", ["uuid"]),
    fn("list_ai_chats", [
      "{id}",
      "text",
      "uuid",
      "boolean",
      "boolean",
      "text",
      "integer",
    ]),
    fn("list_ai_chats_for_subject", ["{id}", "text", "text", "integer"]),
    fn("upsert_ai_project", ["uuid", "{id}", "jsonb"]),
    fn("delete_ai_project", ["uuid"], "boolean"),
    fn("list_ai_projects", ["{id}"]),
    fn("create_ai_chat_participant", ["uuid", "uuid", "text", "jsonb"]),
    fn("delete_ai_chat_participant", ["uuid", "uuid"], "boolean"),
    fn("list_ai_chat_participants", ["uuid"]),
    fn("create_ai_chat_party", ["uuid", "text", "text", "text"]),
    fn("delete_ai_chat_party", ["uuid", "text", "text"], "boolean"),
    fn("ai_chat_share_summaries", ["uuid[]"]),
    fn("create_ai_chat_link", ["uuid"]),
    fn("rotate_ai_chat_link", ["uuid"]),
    fn("revoke_ai_chat_link", ["uuid"], "boolean"),
    fn("get_ai_chat_by_link", ["text"]),
    fn("append_ai_user_message", ["uuid", "jsonb", "text", "text"]),
    fn("upsert_ai_assistant_message", [
      "uuid",
      "jsonb",
      "text",
      "text",
      "text",
      "text",
      "json",
      "uuid",
    ]),
    fn("set_ai_chat_summary", ["uuid", "text", "text"], "boolean"),
    fn("ai_message_path", ["uuid", "text", "boolean"]),
    fn("ai_message_siblings", ["uuid", "text"]),
    fn("switch_ai_branch", ["uuid", "text"]),
    fn("claim_ai_chat_stream", [
      "uuid",
      "text",
      "text",
      "text",
      "text",
      "text",
    ]),
    fn(
      "release_ai_chat_stream",
      ["uuid", "text", "text", "jsonb", "text", "text", "bigint"],
      "boolean",
    ),
    fn("request_ai_chat_stop", ["uuid"]),
    fn("set_ai_run_cost", ["text", "bigint", "jsonb", "uuid"], "boolean"),
    fn("record_ai_tool_approval", ["uuid", "jsonb"]),
    fn("record_ai_tool_approvals", ["uuid", "jsonb"]),
    fn("decide_ai_tool_approval", ["text", "boolean", "text"]),
    fn("decide_ai_tool_approvals", ["uuid", "jsonb"]),
    fn("continue_ai_chat_turn", ["text"]),
    fn("consume_ai_tool_approval", ["text", "jsonb"]),
    fn("get_ai_tool_approvals", ["uuid", "text[]"]),
    fn("set_ai_tool_policy", ["{id}", "text", "text"]),
    fn("ai_tool_policies_for", ["{id}"]),
    fn("open_ai_pending_input", ["uuid", "jsonb"]),
    fn("answer_ai_pending_input", ["uuid", "jsonb"]),
    fn("rate_ai_message", ["uuid", "text", "integer", "text", "text"]),
    fn("record_ai_notice", ["uuid", "text", "text"]),
    fn("list_ai_notices", ["uuid"]),
    fn("share_ai_chat", ["uuid", "text"]),
    fn("revoke_ai_chat_share", ["uuid"], "boolean"),
    fn("list_ai_chat_shares", ["uuid"]),
    fn("get_shared_ai_chat", ["text"]),
    fn("upsert_ai_models", ["jsonb", "boolean"], "integer"),
    fn("allowed_ai_models", ["{id}"]),
    fn("record_ai_moderation_event", ["jsonb"]),
    fn("list_ai_moderation_events", ["{id}", "integer"]),
    fn("purge_ai_chats", ["integer"], "integer"),
    fn("purge_ai_moderation_events", ["integer"], "integer"),
    fn("get_ai_run", ["uuid"]),
    fn("list_ai_runs", ["uuid", "boolean", "integer"]),
    fn("ai_usage_by_user", ["{id}", "timestamptz", "timestamptz", "integer"]),
    fn("attach_ai_run", ["uuid", "text"], "boolean"),
    fn("list_pending_ai_tool_approvals", ["integer"]),
    fn("record_ai_run_step", ["uuid", "jsonb"]),
    fn("list_ai_run_steps", ["uuid"]),
    fn("list_ai_run_steps_for", ["uuid[]", "integer"]),
    fn("update_ai_run", ["uuid", "jsonb"]),
    fn("record_ai_run_event", ["uuid", "jsonb"]),
    fn("list_ai_run_events", ["uuid", "integer", "integer"]),
    fn("record_ai_run_handoff", ["uuid", "jsonb"]),
    fn("list_ai_run_handoffs", ["uuid"]),
    fn("get_ai_harness_session", ["uuid", "text"]),
    fn("upsert_ai_harness_session", ["uuid", "text", "jsonb", "text"]),
    fn(
      "lock_ai_harness_session",
      ["uuid", "text", "text", "integer"],
      "boolean",
    ),
    fn("unlock_ai_harness_session", ["uuid", "text", "text"], "boolean"),
    fn("register_ai_sandbox", ["{id}", "text", "text", "jsonb"]),
    fn("touch_ai_sandbox", ["uuid"], "boolean"),
    fn("ai_sandbox_for", ["uuid", "text"]),
    fn("idle_ai_sandboxes", ["integer", "integer"]),
    fn("finish_ai_sandbox_stop", ["uuid", "boolean", "text"], "boolean"),
    fn("list_ai_sandboxes", ["{id}", "uuid"]),
  ];
}

export const AI_CHAT: BlockSqlDefinition = {
  contributes: AI_CHAT_CONTRIBUTES,
  name: "ai-chat",
  scopes: ["tenant"],
  title: "AI chat",
  description:
    "Chats, projects, participants and a message tree (or one linear list) in the canonical AI message format or the SDK's own parts, with runs (and the id of a durable engine's run), run steps for progress, a compare-and-set stream claim, harness sessions, tool approvals and policies, pending inputs, cited sources, feedback, receipts of the AI notice a person was shown, hashed share links, a model catalog per plan, moderation events and private Realtime topics per chat and per user.",
  requires: ["memberships", "permissions", "streams"],
  integrates: [
    "share-links",
    "entitlements",
    "ai-keys",
    "approvals",
    "data-lifecycle",
    "teams",
    "usage",
    "agents",
    "contacts",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 12,
  names: AI_CHAT_NAMES,
  contract,
  upgrades: AI_CHAT_UPGRADES,
  build,
  topics: (ctx) => [
    `${topicOption(ctx, "topic", "ai-chat")}:{chatId}`,
    `${topicOption(ctx, "listTopic", "ai-chats")}:{userId}`,
  ],
};

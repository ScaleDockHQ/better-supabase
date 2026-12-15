import type { AiChatEvents } from "../../blocks/ai-chat/events.ts";
import type {
  ExtraColumn,
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { AiChatTable } from "./ai-chat-tables.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { schemaPreamble } from "../shared.ts";
import { aiChatDurable } from "./ai-chat-durable.ts";
import { aiChatEvidenceUpgrade } from "./ai-chat-evidence.ts";
import { aiChatFunctions } from "./ai-chat-functions.ts";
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
import { aiChatUpgradeFrom7 } from "./ai-chat-upgrades.ts";
import { moduleOperations } from "./permissions-model.ts";

const PROJECTS = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  name: "name",
  instructions: "instructions",
  model: "default_model",
  pinned: "pinned",
  archivedAt: "archived_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const CHATS = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  project: "project_id",
  agent: "agent_id",
  subjectType: "subject_type",
  subjectId: "subject_id",
  title: "title",
  model: "model",
  visibility: "visibility",
  mode: "mode",
  pinned: "pinned",
  archivedAt: "archived_at",
  temporary: "is_temporary",
  expiresAt: "expires_at",
  leaf: "current_leaf_id",
  activeStream: "active_stream_id",
  activeRun: "active_run_id",
  lastMessageAt: "last_message_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
  search: "search_tsv",
} as const;

const MESSAGES = {
  chat: "chat_id",
  id: "id",
  parent: "parent_id",
  owner: "owner_id",
  author: "author_id",
  role: "role",
  parts: "parts",
  format: "format",
  native: "native",
  metadata: "metadata",
  model: "model",
  status: "status",
  seq: "seq",
  createdAt: "created_at",
  search: "search_tsv",
} as const;

const RUNS = {
  id: "id",
  tenant: "tenant_id",
  chat: "chat_id",
  owner: "owner_id",
  message: "assistant_message_id",
  stream: "stream_id",
  engine: "engine",
  externalRun: "external_run_id",
  model: "model",
  status: "status",
  generation: "provider_generation_id",
  usage: "usage",
  provider: "provider",
  responseModel: "response_model",
  finishReason: "finish_reason",
  inputTokens: "input_tokens",
  outputTokens: "output_tokens",
  cacheReadTokens: "cache_read_tokens",
  cacheWriteTokens: "cache_write_tokens",
  reasoningTokens: "reasoning_tokens",
  cost: "cost_micro_usd",
  error: "error",
  parent: "parent_run_id",
  actorKind: "actor_kind",
  actor: "actor_id",
  agent: "agent_id",
  startedAt: "started_at",
  endedAt: "ended_at",
} as const;

const APPROVALS = {
  id: "approval_id",
  tenant: "tenant_id",
  chat: "chat_id",
  owner: "owner_id",
  run: "run_id",
  message: "message_id",
  tool: "tool",
  toolCall: "tool_call_id",
  input: "input",
  decision: "decision",
  reason: "reason",
  signature: "signature",
  decidedBy: "decided_by",
  decidedAt: "decided_at",
  request: "request_id",
  consumedAt: "consumed_at",
  createdAt: "created_at",
} as const;

const POLICIES = {
  tenant: "tenant_id",
  tool: "tool",
  policy: "policy",
  updatedAt: "updated_at",
} as const;

const INPUTS = {
  id: "id",
  chat: "chat_id",
  owner: "owner_id",
  run: "run_id",
  toolCall: "tool_call_id",
  question: "question",
  schema: "schema",
  answer: "answer",
  answeredAt: "answered_at",
  createdAt: "created_at",
} as const;

const SOURCES = {
  chat: "chat_id",
  message: "message_id",
  source: "source_id",
  kind: "source_type",
  url: "url",
  title: "title",
  metadata: "provider_metadata",
} as const;

const FEEDBACK = {
  chat: "chat_id",
  message: "message_id",
  user: "user_id",
  rating: "rating",
  reason: "reason",
  comment: "comment",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const SHARES = {
  id: "id",
  chat: "chat_id",
  tokenHash: "token_hash",
  leaf: "leaf_id",
  createdBy: "created_by",
  createdAt: "created_at",
  revokedAt: "revoked_at",
} as const;

const MODELS = {
  id: "model_id",
  provider: "provider",
  name: "name",
  pricing: "pricing",
  capabilities: "capabilities",
  plans: "plans",
  enabled: "enabled",
  refreshedAt: "refreshed_at",
} as const;

const MODERATION = {
  id: "id",
  tenant: "tenant_id",
  chat: "chat_id",
  message: "message_id",
  user: "user_id",
  stage: "stage",
  category: "category",
  score: "score",
  action: "action",
  createdAt: "created_at",
} as const;

const STEPS = {
  id: "id",
  run: "run_id",
  chat: "chat_id",
  owner: "owner_id",
  key: "step_key",
  label: "label",
  status: "status",
  detail: "detail",
  startedAt: "started_at",
  endedAt: "ended_at",
} as const;

const SANDBOXES = {
  id: "id",
  tenant: "tenant_id",
  user: "user_id",
  chat: "chat_id",
  harness: "harness_id",
  provider: "provider",
  sandbox: "sandbox_id",
  container: "container_id",
  status: "status",
  metadata: "metadata",
  idleSeconds: "idle_seconds",
  error: "error",
  lastUsedAt: "last_used_at",
  expiresAt: "expires_at",
  stoppedAt: "stopped_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const HARNESS = {
  chat: "chat_id",
  harness: "harness_id",
  owner: "owner_id",
  resume: "resume_state",
  continue: "continue_state",
  status: "status",
  holder: "lock_holder",
  lockedUntil: "lock_expires_at",
  lastActiveAt: "last_active_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const PARTICIPANTS = {
  id: "id",
  chat: "chat_id",
  user: "user_id",
  kind: "kind",
  team: "team_id",
  customerUser: "customer_id",
  email: "email",
  contact: "contact_id",
  role: "role",
  addedBy: "added_by",
  createdAt: "created_at",
} as const;

const LINKS = {
  chat: "chat_id",
  salt: "salt",
  createdBy: "created_by",
  rotatedAt: "rotated_at",
} as const;

const EVENTS: BlockSqlEvents<AiChatEvents> = {
  "ai_chat_message.completed": {
    subject: "ai-chats",
    payload: [
      "chatId",
      "messageId",
      "organizationId",
      "ownerId",
      "model",
      "status",
    ],
    retries: true,
  },
  "ai_tool_approval.decided": {
    subject: "ai-chats",
    payload: ["organizationId", "chatId", "approvalId", "tool", "decision"],
  },
  "ai_tool_policy.updated": {
    subject: "organizations",
    payload: ["organizationId", "tool", "policy"],
  },
  "ai_chat.shared": {
    subject: "ai-chats",
    payload: ["chatId", "shareId", "organizationId", "ownerId", "leafId"],
  },
  "ai_chat.share_revoked": {
    subject: "ai-chats",
    payload: ["chatId", "shareId", "organizationId", "ownerId"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    ai_chat: { table: "chats", singular: "ai_chat", primary: true },
    ai_project: { table: "projects", singular: "ai_project" },
  },
  events: EVENTS,
  options: [
    "topic",
    "listTopic",
    "modes",
    "temporaryTtl",
    "staleAfter",
    "sandboxIdleAfter",
    "moderationRetention",
    "meterUsage",
    "inputMeter",
    "outputMeter",
    "costMeter",
    "tenant",
    "messages",
    "teamMembership",
    "approvals",
    "approvalSubject",
  ],
  tables: {
    projects: {
      app: {},
      optional: ["pinned", "archivedAt", "createdAt"],
      name: "ai_projects",
      columns: PROJECTS,
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    chats: {
      app: {},
      optional: [
        "agent",
        "subjectType",
        "subjectId",
        "mode",
        "pinned",
        "archivedAt",
        "createdAt",
      ],
      typed: ["visibility"],
      name: "ai_chats",
      columns: CHATS,
      lifecycle: { user: "owner", tenant: "tenant", omit: ["search"] },
    },
    participants: {
      app: {},
      optional: [
        "id",
        "kind",
        "team",
        "customerUser",
        "email",
        "contact",
        "addedBy",
        "createdAt",
      ],
      typed: ["role", "kind"],
      name: "ai_chat_participants",
      columns: PARTICIPANTS,
      lifecycle: { user: "user" },
    },
    links: {
      app: {},
      optional: ["rotatedAt"],
      name: "ai_chat_links",
      columns: LINKS,
      lifecycle: { user: "createdBy", omit: ["salt"] },
    },
    messages: {
      app: {},
      optional: ["parent", "author", "format", "native", "metadata", "model"],
      typed: ["role", "status"],
      name: "ai_messages",
      columns: MESSAGES,
      lifecycle: { user: "owner", omit: ["search"] },
    },
    runs: {
      app: {},
      optional: [
        "tenant",
        "generation",
        "provider",
        "responseModel",
        "finishReason",
        "inputTokens",
        "outputTokens",
        "cacheReadTokens",
        "cacheWriteTokens",
        "reasoningTokens",
        "cost",
        "error",
        "parent",
        "actorKind",
        "actor",
        "agent",
      ],
      typed: ["status"],
      name: "ai_runs",
      columns: RUNS,
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    approvals: {
      app: {},
      optional: [
        "tenant",
        "message",
        "input",
        "reason",
        "signature",
        "decidedBy",
        "request",
        "consumedAt",
      ],
      typed: ["decision"],
      name: "ai_tool_approvals",
      columns: APPROVALS,
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    policies: {
      app: {},
      optional: ["updatedAt"],
      typed: ["policy"],
      name: "ai_tool_policies",
      columns: POLICIES,
      lifecycle: { tenant: "tenant" },
    },
    inputs: {
      app: {},
      optional: ["toolCall", "schema", "createdAt"],
      name: "ai_pending_inputs",
      columns: INPUTS,
      lifecycle: { user: "owner" },
    },
    sources: {
      app: {},
      optional: ["title", "metadata"],
      typed: ["kind"],
      name: "ai_message_sources",
      columns: SOURCES,
    },
    feedback: {
      app: {},
      optional: ["reason", "comment", "createdAt", "updatedAt"],
      name: "ai_message_feedback",
      columns: FEEDBACK,
      lifecycle: { user: "user" },
    },
    notices: {
      app: {},
      optional: ["locale"],
      name: "ai_notice_receipts",
      columns: NOTICES,
      lifecycle: { user: "user" },
    },
    shares: {
      app: {},
      name: "ai_chat_shares",
      columns: SHARES,
      lifecycle: { user: "createdBy", omit: ["tokenHash"] },
    },
    models: {
      app: {},
      optional: ["pricing", "capabilities", "refreshedAt"],
      name: "ai_model_catalog",
      columns: MODELS,
    },
    moderation: {
      app: {},
      optional: ["message", "score"],
      typed: ["stage", "action"],
      name: "ai_moderation_events",
      columns: MODERATION,
      lifecycle: { user: "user", tenant: "tenant" },
    },
    steps: {
      app: {},
      optional: ["detail"],
      typed: ["status"],
      name: "ai_run_steps",
      columns: STEPS,
      lifecycle: { user: "owner" },
    },
    events: {
      app: {},
      optional: ["tenant", "chat", "key", "agent", "tool", "toolCall"],
      name: "ai_run_events",
      columns: RUN_EVENTS,
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    handoffs: {
      app: {},
      optional: ["tenant", "from", "reason", "metadata"],
      name: "ai_run_handoffs",
      columns: HANDOFFS,
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    sandboxes: {
      app: {},
      optional: ["container", "metadata", "error"],
      typed: ["status"],
      name: "ai_sandboxes",
      columns: SANDBOXES,
      lifecycle: { user: "user", tenant: "tenant" },
    },
    harness: {
      app: {},
      optional: ["continue", "createdAt"],
      typed: ["status"],
      name: "ai_harness_sessions",
      columns: HARNESS,
      lifecycle: { user: "owner" },
    },
  },
};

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
      "jsonb",
      "uuid",
    ]),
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
    fn("decide_ai_tool_approval", ["text", "boolean", "text"]),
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
  version: 8,
  names: NAMES,
  contract,
  upgrades: [
    {
      from: 7,
      description:
        'options.approvals: "block" files each waiting tool call as an approval request (subject type options.approvalSubject, default ai_tool_approval, subject id the approval id, action the tool name) under the tenant\'s approval rules, and set_ai_tool_policy keeps an ask rule per tool there. ai_tool_approvals gains request_id, the request it was filed as, and consumed_at: consume_ai_tool_approval uses an approved call once, against the fingerprint of the tool input, in either mode. ai_run_events and ai_run_handoffs record what a run did and its agent handoffs, and ai_runs gains parent_run_id, actor_kind, actor_id and agent_id (update_ai_run). ai_chats gains subject_type and subject_id for the record a chat is about (list_ai_chats_for_subject), and ai_chat_participants gains contact_id with the kind contact. set_ai_run_cost takes the run as a fourth argument (the upgrade drops the three-argument function) and, like release_ai_chat_stream, meters the cost on options.costMeter (ai.cost_micro_usd) once per run when the usage block is installed.',
      sql: (ctx) => aiChatUpgradeFrom7(ctx),
    },
    {
      from: 6,
      description:
        "ai_runs, ai_tool_approvals and ai_run_steps outlive their chat: chat_id takes nulls and its foreign key is on delete set null, so deleting a chat keeps the cost and approval evidence. ai_runs and ai_tool_approvals gain tenant_id (filled from the chat; the upgrade backfills it) and the data-lifecycle tenant purge deletes them. ai_runs gains provider, response_model, finish_reason and the bigint token columns input_tokens, output_tokens, cache_read_tokens, cache_write_tokens and reasoning_tokens (named after the OpenTelemetry gen_ai.usage attributes), which release_ai_chat_stream and set_ai_run_cost fill from the usage object; the upgrade backfills them from usage, reading the old cachedInputTokens key as cache_read_tokens. ai_usage_by_user returns cache_read_tokens instead of cached_input_tokens. ai_message_sources keeps only http and https URLs: the upgrade deletes the other rows and a check refuses them. purge_ai_moderation_events deletes moderation events older than options.moderationRetention (180 days by default).",
      sql: (ctx) => aiChatEvidenceUpgrade(ctx),
    },
  ],
  build,
  topics: (ctx) => [
    `${topicOption(ctx, "topic", "ai-chat")}:{chatId}`,
    `${topicOption(ctx, "listTopic", "ai-chats")}:{userId}`,
  ],
};

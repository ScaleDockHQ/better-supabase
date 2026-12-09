import type { InboxEvents } from "../../blocks/inbox/events.ts";
import type { OperationTable } from "../../core/operations.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlOperations } from "./permissions-model.ts";

import {
  OPERATION_PREFIXES,
  operationPermission,
} from "../../core/operations.ts";
import { sqlString } from "../../core/template.ts";
import { link } from "../links.ts";
import { recordGuard } from "../record-guard.ts";
import { fail, SERVICE_CALLER } from "../shared.ts";
import { messagingSql } from "./messaging-names.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The conversation columns `realtimeColumns` may list, by key. */
const REALTIME_COLUMNS: readonly string[] = [
  "status",
  "priority",
  "assignee",
  "team",
  "botMode",
  "snoozedUntil",
  "resolvedAt",
  "activeStreamId",
];

const OPTIONAL_REALTIME_COLUMNS: ReadonlySet<string> = new Set([
  "priority",
  "resolvedAt",
  "activeStreamId",
]);

const EVENTS: BlockSqlEvents<InboxEvents> = {
  "inbox_conversation.reopened": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "inboxId",
      "contactId",
      "assigneeId",
      "status",
    ],
  },
  "inbox_message.received": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "messageId",
      "inboxId",
      "contactId",
    ],
    retries: true,
  },
  "inbox_conversation.opened": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "inboxId",
      "contactId",
      "assigneeId",
      "status",
    ],
  },
  "inbox_conversation.assigned": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "inboxId",
      "contactId",
      "assigneeId",
      "status",
      "previousAssigneeId",
    ],
  },
  "inbox_conversation.resolved": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "inboxId",
      "contactId",
      "assigneeId",
      "status",
    ],
  },
  "inbox_conversation.unsnoozed": {
    subject: "conversations",
    payload: [
      "conversationId",
      "organizationId",
      "inboxId",
      "contactId",
      "assigneeId",
      "status",
    ],
  },
};

export const INBOX_NAMES: BlockSqlNames = {
  links: [
    link(
      "fromConversation",
      "conversion",
      "inbox",
      "tasks",
      "task",
      "tasks.from_conversation",
    ),
    link("contact", "reference", "inbox", "contacts", "person"),
  ],
  entities: {
    inbox: {
      table: "inboxes",
      singular: "inbox",
      plural: "inboxes",
      primary: true,
    },
  },
  events: EVENTS,
  hooks: [
    "before_inbox_conversation_start",
    "after_inbox_conversation_start",
    "before_inbox_message_send",
    "after_inbox_message_send",
    "before_inbox_conversation_assign",
    "after_inbox_conversation_assign",
    "before_inbox_conversation_status_change",
    "after_inbox_conversation_status_change",
  ],
  options: [
    "topic",
    "bucket",
    "maxBodyLength",
    "botQueue",
    "outboundQueue",
    "scheduleQueue",
    "notify",
    "realtimeColumns",
  ],
  tables: {
    inboxes: {
      name: "inboxes",
      app: {},
      optional: [
        "address",
        "installation",
        "settings",
        "createdAt",
        "archivedAt",
      ],
      typed: ["channel", "botMode"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        channel: "channel",
        address: "channel_address",
        installation: "installation_id",
        botMode: "bot_mode",
        settings: "settings",
        createdAt: "created_at",
        updatedAt: "updated_at",
        archivedAt: "archived_at",
      },
    },
    members: {
      name: "inbox_members",
      app: {},
      optional: ["createdAt"],
      typed: ["role"],
      lifecycle: { user: "user" },
      columns: {
        inbox: "inbox_id",
        user: "user_id",
        role: "role",
        createdAt: "created_at",
      },
    },
    teams: {
      name: "inbox_teams",
      app: {},
      optional: ["createdAt"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        createdAt: "created_at",
      },
    },
    teamMembers: {
      name: "inbox_team_members",
      app: {},
      optional: ["createdAt"],
      lifecycle: { user: "user" },
      columns: { team: "team_id", user: "user_id", createdAt: "created_at" },
    },
    conversations: {
      name: "inbox_conversations",
      app: {},
      optional: [
        "subject",
        "priority",
        "preview",
        "firstResponseAt",
        "resolvedAt",
        "metadata",
        "lastInboundAt",
        "activeStreamId",
      ],
      typed: ["status", "priority", "botMode"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        inbox: "inbox_id",
        contact: "contact_id",
        subject: "subject",
        status: "status",
        priority: "priority",
        assignee: "assignee_id",
        team: "team_id",
        botMode: "bot_mode",
        thread: "thread_id",
        snoozedUntil: "snooze_expires_at",
        lastMessageAt: "last_message_at",
        lastInboundAt: "last_inbound_at",
        activeStreamId: "active_stream_id",
        preview: "last_message_preview",
        firstResponseAt: "first_response_at",
        resolvedAt: "resolved_at",
        metadata: "metadata",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    events: {
      name: "inbox_conversation_events",
      app: {},
      optional: ["actor", "data"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        conversation: "conversation_id",
        type: "type",
        actor: "actor_id",
        data: "data",
        createdAt: "created_at",
      },
    },
    details: {
      name: "inbox_message_details",
      app: {},
      optional: ["format", "replyTo", "metadata"],
      typed: ["direction", "authorType", "format"],
      lifecycle: { tenant: "tenant" },
      columns: {
        message: "message_id",
        tenant: "tenant_id",
        conversation: "conversation_id",
        direction: "direction",
        authorType: "author_type",
        format: "format",
        externalId: "external_id",
        replyTo: "reply_to",
        metadata: "metadata",
      },
    },
    deliveries: {
      name: "inbox_message_deliveries",
      app: {},
      optional: ["error", "attempts", "deliveredAt", "readAt", "failedAt"],
      typed: ["status"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        message: "message_id",
        channel: "channel",
        status: "status",
        externalId: "external_id",
        error: "error",
        attempts: "attempts",
        deliveredAt: "delivered_at",
        readAt: "read_at",
        failedAt: "failed_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    inbound: {
      name: "inbox_inbound_events",
      app: {},
      optional: ["error", "processedAt", "availableAt", "lockedUntil"],
      typed: ["status"],
      lifecycle: { tenant: "tenant", omit: ["headers"] },
      columns: {
        id: "id",
        tenant: "tenant_id",
        adapter: "adapter",
        externalId: "external_id",
        inbox: "inbox_id",
        headers: "headers",
        body: "body",
        status: "status",
        error: "error",
        attempts: "attempts",
        availableAt: "available_at",
        lockedUntil: "lock_expires_at",
        receivedAt: "received_at",
        processedAt: "processed_at",
      },
    },
    templates: {
      name: "inbox_message_templates",
      app: {},
      optional: ["variables", "externalId"],
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        inbox: "inbox_id",
        name: "name",
        channel: "channel",
        language: "language",
        body: "body",
        variables: "variables",
        externalId: "external_id",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    scheduled: {
      name: "scheduled_inbox_messages",
      app: {},
      optional: ["createdAt"],
      lifecycle: { tenant: "tenant", user: "author" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        conversation: "conversation_id",
        author: "author_id",
        input: "input",
        scheduledFor: "scheduled_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    drafts: {
      name: "inbox_drafts",
      app: {},
      optional: ["metadata", "createdAt"],
      lifecycle: { tenant: "tenant", user: "author" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        conversation: "conversation_id",
        author: "author_id",
        source: "source",
        input: "input",
        status: "status",
        metadata: "metadata",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
  },
};

type Action = keyof BlockSqlOperations<"inbox">;

const NAME = /^[a-z][a-z0-9_-]{0,30}$/;

/** What a row's JSON holds for an optional column the app's table lacks. */
const JSON_FALLBACKS: Readonly<Record<string, string>> = {
  settings: "'{}'::jsonb",
  metadata: "'{}'::jsonb",
  data: "'{}'::jsonb",
  variables: "'[]'::jsonb",
  format: "'text'",
  priority: "'normal'",
  attempts: "0",
};

function rowJson(ctx: BlockSqlContext, table: string, alias: string): string {
  if (ctx.owns(table)) {
    return `to_jsonb(${alias})`;
  }

  const columns = INBOX_NAMES.tables[table]?.columns ?? {};

  return `jsonb_build_object(${Object.entries(columns)
    .map(
      ([logical, name]) =>
        `${sqlString(name)}, ${ctx.has(table, logical) ? `${alias}.${ctx.col(table, logical)}` : (JSON_FALLBACKS[logical] ?? "null")}`,
    )
    .join(", ")})`;
}

const QUEUE = /^[a-z][a-z0-9_]{0,40}$/;

/** The table, column and permission helpers the inbox SQL shares. */
export interface InboxSql {
  readonly ctx: BlockSqlContext;
  readonly id: string;
  readonly fn: (name: string) => string;
  readonly t: (table: string) => string;
  /** A column accessor for one table. */
  readonly cols: (table: string) => (column: string) => string;
  /** Whether a logical column exists (the app's table may lack it). */
  readonly has: (table: string, column: string) => boolean;
  /** `value`, a text expression, as the type of a typed column. */
  readonly cast: (table: string, column: string, value: string) => string;
  /**
   * `expr`, a typed column of `table`, as text: on the app's table it may be an
   * enum, which neither compares with text nor joins a text array.
   */
  readonly text: (table: string, expr: string) => string;
  /**
   * The row `alias` of `table` as JSON under the default column names: the
   * reads return it as it is on the module's table, and build it column by
   * column over the app's, which has other names and its own columns.
   */
  readonly json: (table: string, alias: string) => string;
  /** The permission key literal of an action. */
  readonly key: (action: Action) => string;
  /** `can()` for the caller on a tenant expression. */
  readonly can: (tenant: string, action: Action) => string;
  /**
   * `can()` for a staff command on a conversation: the provider's
   * `inbox.command.<name>` operation, else the key of `action`.
   */
  readonly command: (
    tenant: string,
    name: InboxCommand,
    action: Action,
  ) => string;
  /** The policy form: the tenant is one the caller holds the key in. */
  readonly staff: (tenant: string, action?: Action) => string;
  readonly service: string;
  readonly topic: string;
  /**
   * Conversation columns (keys) that `realtimeColumns` puts in the staff ping.
   * Empty pings on every change, with ids only.
   */
  readonly realtimeColumns: readonly string[];
  readonly bucket: string;
  readonly maxBody: number;
  readonly botQueue: string;
  readonly outboundQueue: string;
  readonly scheduleQueue: string;
  /** The messaging core, which holds the conversations and messages. */
  readonly core: {
    readonly ctx: BlockSqlContext;
    readonly t: (table: string) => string;
    readonly cols: (table: string) => (column: string) => string;
    readonly fn: (name: string) => string;
    /** `'<messaging topic>:' || id` as SQL. */
    readonly topic: (id: string) => string;
    /** The subject type literal of a core message. */
    readonly message: string;
    /** The subject type literal of a core conversation. */
    readonly conversation: string;
  };
  /** The contacts block's people: a conversation's contact is a person. */
  readonly people: {
    readonly ctx: BlockSqlContext;
    readonly t: string;
    readonly c: (column: string) => string;
    readonly has: (column: string) => boolean;
    /** `alias.column`, or `null` when the people table lacks the column. */
    readonly or: (alias: string, column: string) => string;
    /** `resolve_person(tenant, input)`: a person id from contact fields. */
    readonly resolve: string;
  };
}

/** The staff commands whose permission `inbox.command.<name>` can name. */
export type InboxCommand = "assign" | "set_status" | "set_bot_mode" | "reply";

export function inboxSql(
  ctx: BlockSqlContext,
  operations?: OperationTable,
): InboxSql {
  const permissions = moduleOperations("inbox");

  const key = (action: Action): string =>
    ctx.permission(action, permissions[action]);

  const commandKey = (name: InboxCommand, action: Action): string => {
    const fallback = ctx.permissionKey(action, permissions[action]);

    return sqlString(
      operationPermission(
        operations,
        `${OPERATION_PREFIXES.inboxCommand}${name}`,
        fallback,
      ) ?? fallback,
    );
  };

  const topic = ctx.text("topic", "inbox");

  if (!NAME.test(topic)) {
    throw new TypeError(
      "blocks.inbox.options.topic must be a lowercase name of at most 31 characters",
    );
  }

  const realtimeColumns = ctx.list("realtimeColumns", []);

  for (const column of realtimeColumns) {
    if (
      !REALTIME_COLUMNS.includes(column) ||
      (OPTIONAL_REALTIME_COLUMNS.has(column) &&
        !ctx.has("conversations", column))
    ) {
      throw new TypeError(
        `blocks.inbox.options.realtimeColumns: "${column}" is not a conversation column the inbox broadcasts (${REALTIME_COLUMNS.join(", ")})`,
      );
    }
  }

  const bucket = ctx.text("bucket", "inbox-files");

  if (!/^[a-z0-9][a-z0-9_-]{0,62}$/.test(bucket)) {
    throw new TypeError(
      "blocks.inbox.options.bucket must be a lowercase bucket id",
    );
  }

  const maxBody = ctx.number("maxBodyLength", 20_000);

  if (!Number.isInteger(maxBody) || maxBody < 1) {
    throw new TypeError(
      "blocks.inbox.options.maxBodyLength must be a whole number above zero",
    );
  }

  const queue = (name: string, fallback: string): string => {
    const value = ctx.text(name, fallback);

    if (!QUEUE.test(value)) {
      throw new TypeError(
        `blocks.inbox.options.${name} must be a lowercase queue name`,
      );
    }

    return value;
  };

  const core = ctx.of("messaging");
  const m = messagingSql(core);
  const contacts = ctx.of("contacts");
  const pc = (column: string): string => contacts.col("people", column);

  return {
    people: {
      ctx: contacts,
      t: contacts.table("people"),
      c: pc,
      has: (column) => contacts.has("people", column),
      or: (alias, column) =>
        contacts.has("people", column) ? `${alias}.${pc(column)}` : "null",
      resolve: contacts.fn("resolve_person"),
    },
    core: {
      ctx: core,
      t: (table) => core.table(table),
      cols: (table) => (column) => core.col(table, column),
      fn: (name) => core.fn(name),
      topic: (id) => `${sqlString(`${m.topic}:`)} || ${id}::text`,
      message: sqlString(m.e("message")),
      conversation: sqlString(m.e("conversation")),
    },
    ctx,
    id: ctx.idType,
    fn: (name) => ctx.fn(name),
    t: (table) => ctx.table(table),
    cols: (table) => (column) => ctx.col(table, column),
    has: (table, column) => ctx.has(table, column),
    cast: (table, column, value) => ctx.cast(table, column, value),
    text: (table, expr) => (ctx.owns(table) ? expr : `${expr}::text`),
    json: (table, alias) => rowJson(ctx, table, alias),
    key,
    can: (tenant, action) => ctx.can("tenant", tenant, key(action)),
    command: (tenant, name, action) =>
      ctx.can("tenant", tenant, commandKey(name, action)),
    staff: (tenant, action = "read") => ctx.scope.check(tenant, key(action)),
    service: SERVICE_CALLER,
    topic,
    realtimeColumns,
    bucket,
    maxBody,
    botQueue: queue("botQueue", "inbox_bot"),
    outboundQueue: queue("outboundQueue", "inbox_outbound"),
    scheduleQueue: queue("scheduleQueue", "inbox_schedule"),
  };
}

/** `'<topic>:org:' || expr` as SQL. */
export function topics(q: InboxSql): {
  readonly org: (tenant: string) => string;
} {
  return {
    org: (tenant) => `${sqlString(`${q.topic}:org:`)} || ${tenant}::text`,
  };
}

export const forbidden = (what: string): string =>
  fail("INBOX_FORBIDDEN", what);

export const missing = (what: string, hint: string): string =>
  fail(hint, `${what} not found`, "P0002");

/**
 * Answers `missing` unless the caller may read the record of organization
 * `tenant`: staff with the read key, or whoever `also` admits, as the select
 * policies decide. The action check comes after.
 */
export function hidden(
  q: InboxSql,
  tenant: string,
  missingSql: string,
  also?: string,
): string {
  return recordGuard({
    scope: q.ctx.scope,
    tenant,
    read: {
      test: (id) =>
        also === undefined
          ? q.can(id, "read")
          : `(${q.can(id, "read")} or ${also})`,
    },
    missing: missingSql,
    forbidden: missingSql,
    service: q.service,
  });
}

/**
 * The hide of a conversation loaded into `row`: staff read it, and so does the
 * signed-in contact it belongs to (`inbox_conversations`' select policy).
 */
export function conversationHidden(q: InboxSql, row = "v_conv"): string {
  const cv = q.cols("conversations");
  const { people } = q;

  return hidden(
    q,
    `${row}.${cv("tenant")}`,
    missing("conversation", "CONVERSATION_NOT_FOUND"),
    `exists (select 1 from ${people.t} p where p.${people.c("id")} = ${row}.${cv("contact")} and p.${people.c("user")} = (select auth.uid()))`,
  );
}

/**
 * Whether the caller sees the message loaded into `row`, a row of the messaging
 * core's messages: a note shows to staff only, a message also to the
 * conversation's contact, as the details' select policy decides.
 */
export function messageSeen(q: InboxSql, row = "v_msg"): string {
  const cm = q.core.cols("messages");

  return `(case when ${row}.${cm("kind")} = 'note' then ${q.fn("inbox_note_readable")}(${row}.${cm("conversation")}) else ${q.fn("inbox_conversation_allowed")}(${row}.${cm("conversation")}::text) end)`;
}

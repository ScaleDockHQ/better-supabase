import type { RequiredTenantOption } from "../../core/entity-list.ts";
import type {
  ContactInput,
  Inbox,
  InboxOptions,
  MessageInput,
  StartConversationInput,
} from "./contract.ts";
import type {
  BotMode,
  Conversation,
  ConversationStatus,
  InboxMessage,
  InboxRow,
  MessageTemplate,
} from "./types.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import { reactionsOf } from "../messaging/rows.ts";
import {
  applyTemporal,
  blockCall,
  DEFAULT_BLOCK_SCHEMA,
  instantArg,
  isRecord,
  pageOf,
  recordOf,
  seconds,
  textOf,
  toInstant,
} from "../shared.ts";
import { inboxDrafts } from "./drafts.ts";
import {
  conversationListSurface,
  inboxListSurface,
  templateListSurface,
} from "./lists.ts";
import {
  conversationOf,
  conversationsOf,
  countsOf,
  eventsOf,
  inboundOf,
  inboxOf,
  messageOf,
  messagesOf,
  pendingFilesOf,
  purgedOf,
  scheduledListOf,
  scheduledOf,
  storedEventsOf,
  templateOf,
  uploadOf,
} from "./rows.ts";

function contactArg(
  input: ContactInput & { readonly externalId?: string },
): Record<string, unknown> {
  return {
    id: input.id,
    user_id: input.userId,
    name: input.name,
    email: input.email,
    phone: input.phone,
    avatar_url: input.avatarUrl,
    metadata: input.metadata,
    external_id: input.externalId,
    identity: input.identity && {
      channel: input.identity.channel,
      external_id: input.identity.externalId,
    },
  };
}

function messageArg(input: Partial<MessageInput>): Record<string, unknown> {
  return {
    body: input.body,
    kind: input.kind,
    format: input.format,
    attachments: input.attachments,
    files: input.files?.map((file) => ({
      path: file.path,
      url: file.url,
      name: file.name,
      content_type: file.contentType,
      size: file.size,
    })),
    mentions: input.mentions,
    reply_to: input.replyTo,
    external_id: input.externalId,
    metadata: input.metadata,
    author_type: input.authorType,
    delivered_by_caller: input.deliveredByCaller,
  };
}

/** Drops `undefined` so the jsonb input only carries what the caller set. */
function conversationCursor(
  cursor: Pick<Conversation, "id" | "lastMessageAt"> | undefined,
): Record<string, unknown> | undefined {
  return (
    cursor && {
      id: cursor.id,
      last_message_at: cursor.lastMessageAt?.toString(),
    }
  );
}

function compact(value: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  for (const [key, item] of Object.entries(value)) {
    if (item === undefined) {
      continue;
    }

    out[key] =
      isRecord(item) && Object.getPrototypeOf(item) === Object.prototype
        ? compact(item)
        : item;
  }

  return out;
}

/**
 * The `inbox` SQL module as typed calls: inboxes, contacts, conversations,
 * messages and notes, assignment, bot hand-off, read state, deliveries and the
 * stored webhook events. The database checks every permission.
 */
export function createInbox(options: InboxOptions): Inbox {
  applyTemporal(options);

  const call = blockCall(
    options.transport,
    options.schema ?? DEFAULT_BLOCK_SCHEMA,
    options.mappers,
  );

  const startArg = (input: StartConversationInput): Record<string, unknown> =>
    compact({
      contact:
        typeof input.contact === "string"
          ? input.contact
          : input.contact && contactArg(input.contact),
      subject: input.subject,
      priority: input.priority,
      bot_mode: input.botMode,
      thread_id: input.threadId,
      assignee_id: input.assigneeId,
      metadata: input.metadata,
      message:
        typeof input.message === "string"
          ? input.message
          : input.message && messageArg(input.message),
    });

  const setStatus = (
    conversationId: string,
    status: ConversationStatus,
    snoozedUntil?: Temporal.Instant,
  ): AsyncResult<Conversation> =>
    call(
      "set_conversation_status",
      {
        conversation: conversationId,
        status,
        snooze_expires_at: instantArg(snoozedUntil),
      },
      conversationOf,
    );

  const setBotMode = ({
    conversationId,
    mode,
    reason,
  }: {
    conversationId: string;
    mode: BotMode;
    reason?: string | undefined;
  }): AsyncResult<Conversation> =>
    call(
      "set_bot_mode",
      { conversation: conversationId, mode, reason },
      conversationOf,
    );

  const setActiveStream = ({
    conversationId,
    streamId,
  }: {
    conversationId: string;
    streamId: string | null;
  }): AsyncResult<Conversation> =>
    call(
      "set_active_stream",
      { conversation: conversationId, stream_id: streamId },
      conversationOf,
    );

  const send = ({
    conversationId,
    input,
  }: {
    conversationId: string;
    input: MessageInput;
  }): AsyncResult<InboxMessage> =>
    call(
      "send_inbox_message",
      { conversation: conversationId, input: compact(messageArg(input)) },
      messageOf,
    );

  const confirm = (attachmentId: string): AsyncResult<void> =>
    call("confirm_attachment", { id: attachmentId }, () => undefined);

  const conversationPages = entityList<Conversation, RequiredTenantOption>({
    entity: "conversation",
    surface: conversationListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_inbox_conversations",
    rowOf: (row) => conversationOf(row),
  });

  const inboxPages = entityList<InboxRow, RequiredTenantOption>({
    entity: "inbox",
    surface: inboxListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_inboxes",
    rowOf: (row) => inboxOf(row),
  });

  const templatePages = entityList<MessageTemplate, RequiredTenantOption>({
    entity: "template",
    surface: templateListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_message_templates",
    rowOf: (row) => templateOf(row),
  });

  const client: Inbox = {
    inboxes: {
      page: inboxPages.page,
      facets: inboxPages.facets,
      count: inboxPages.count,
      getInbox: (inboxId) => call("get_inbox", { inbox: inboxId }, inboxOf),
      create: (input) =>
        call(
          "create_inbox",
          {
            tenant: input.tenant,
            name: input.name,
            channel: input.channel,
            settings: input.settings,
            bot_mode: input.botMode,
            address: input.address,
          },
          inboxOf,
        ),
      update: ({ id, patch }) =>
        call(
          "update_inbox",
          {
            inbox: id,
            patch: compact({
              name: patch.name,
              bot_mode: patch.botMode,
              settings: patch.settings,
              address: patch.address,
              installation_id: patch.installationId,
              archived: patch.archived,
            }),
          },
          inboxOf,
        ),
      setMember: ({ inboxId, userId, role }) =>
        call(
          "set_inbox_member",
          { inbox: inboxId, member: userId, role },
          (value) => value === true,
        ),
      setup: ({ members = [], team, ...create }) =>
        hooked.inboxes.create(create).andThen(async (inbox) => {
          for (const member of members) {
            const added = await hooked.inboxes.setMember({
              inboxId: inbox.id,
              ...member,
            });

            if (!added.ok) {
              return added;
            }
          }

          if (team === undefined) {
            return ok({ inbox });
          }

          const created = await hooked.inboxes.createTeam({
            tenant: create.tenant,
            name: team.name,
          });

          if (!created.ok) {
            return created;
          }

          for (const userId of team.userIds ?? []) {
            const added = await hooked.inboxes.setTeamMember({
              teamId: created.data.id,
              userId,
            });

            if (!added.ok) {
              return added;
            }
          }

          return ok({ inbox, team: created.data });
        }),
      createTeam: ({ tenant, name }) =>
        call("create_inbox_team", { tenant, name }, (value) => {
          const row = recordOf(value, "create_inbox_team");

          return { id: textOf(row["id"]), name: textOf(row["name"]) };
        }),
      setTeamMember: ({ teamId, userId, present = true }) =>
        call(
          "set_inbox_team_member",
          { team: teamId, member: userId, present },
          (value) => value === true,
        ),
    },
    conversations: {
      open: ({ inboxId, input = {} }) =>
        call(
          "start_conversation",
          { inbox: inboxId, input: startArg(input) },
          conversationOf,
        ),
      page: conversationPages.page,
      facets: conversationPages.facets,
      count: conversationPages.count,
      getConversation: (conversationId) =>
        call("get_conversation", { conversation: conversationId }, (value) =>
          value === null ? undefined : conversationOf(value),
        ).andThen((row) =>
          foundOrNotFound("conversation", row, conversationId),
        ),
      list: ({ tenant, filter = {} }) =>
        call(
          "list_inbox_conversations",
          {
            tenant,
            filter: compact({
              inbox_id: filter.inboxId,
              status: filter.status,
              assignee: filter.assignee,
              team_id: filter.teamId,
              contact_id: filter.contactId,
              search: filter.search,
              before: conversationCursor(pageOf(filter).cursor),
              limit: filter.limit,
            }),
          },
          conversationsOf,
        ),
      assign: ({ conversationId, to }) =>
        call(
          "assign_conversation",
          {
            conversation: conversationId,
            assignee: to.assigneeId,
            team: to.teamId ?? null,
          },
          conversationOf,
        ),
      setStatus: ({ conversationId, status, ...statusOptions }) =>
        setStatus(conversationId, status, statusOptions.snoozedUntil),
      snooze: ({ conversationId, until }) =>
        setStatus(conversationId, "snoozed", until),
      resolve: (conversationId) => setStatus(conversationId, "resolved"),
      reopen: (conversationId) => setStatus(conversationId, "open"),
      handoff: ({ conversationId, reason }) =>
        setBotMode({ conversationId, mode: "human", reason }),
      setBotMode,
      setActiveStream,
      markRead: (conversationId) =>
        call(
          "mark_conversation_read",
          { conversation: conversationId },
          (value) => {
            if (typeof value !== "string" && !(value instanceof Date)) {
              throw new TypeError("mark_conversation_read returned no time");
            }

            return toInstant(value);
          },
        ),
      typing: ({ conversationId, typing = true, actor }) =>
        call(
          "set_typing",
          { conversation: conversationId, typing, actor },
          (value) => value === true,
        ),
      events: (conversationId) =>
        call(
          "list_conversation_events",
          { conversation: conversationId },
          eventsOf,
        ),
      counts: (tenant) => call("inbox_counts", { tenant }, countsOf),
      reply: ({ conversationId, input, resolve }) =>
        AsyncResult.from(async () => {
          const sent = await hooked.messages.send({ conversationId, input });

          if (!sent.ok || resolve !== true) {
            return sent;
          }

          const resolved = await hooked.conversations.resolve(conversationId);

          return resolved.ok ? sent : resolved;
        }),
      takeOver: ({ conversationId, assigneeId, teamId, reason }) =>
        hooked.conversations
          .setBotMode({ conversationId, mode: "human", reason })
          .andThen(() =>
            hooked.conversations.assign({
              conversationId,
              to: { assigneeId, ...(teamId === undefined ? {} : { teamId }) },
            }),
          ),
    },
    messages: {
      send,
      note: ({ conversationId, body, input = {} }) =>
        send({ conversationId, input: { ...input, body, kind: "note" } }),
      list: ({ conversationId, ...page }) => {
        const cursor = instantArg(pageOf<Temporal.Instant>(page).cursor);
        const id = page.cursorId;

        return call(
          "list_inbox_messages",
          page.direction === "forward"
            ? {
                conversation: conversationId,
                max: page.limit,
                after: cursor ?? "-infinity",
                ...(id === undefined ? {} : { after_id: id }),
              }
            : {
                conversation: conversationId,
                before: cursor,
                ...(id === undefined ? {} : { before_id: id }),
                max: page.limit,
              },
          messagesOf,
        );
      },
      get: (messageId) =>
        call("get_inbox_message", { message: messageId }, (value) =>
          value === null ? null : messageOf(value),
        ),
      edit: ({ messageId, body }) =>
        call("edit_inbox_message", { message: messageId, body }, messageOf),
      remove: (messageId) =>
        call(
          "edit_inbox_message",
          { message: messageId, remove: true },
          messageOf,
        ),
      react: ({ messageId, emoji, ...reactOptions }) =>
        call(
          "react_to_inbox_message",
          {
            message: messageId,
            emoji,
            present: reactOptions.present ?? true,
            actor: reactOptions.actor,
          },
          reactionsOf,
        ),
      createUpload: ({ conversationId, file }) =>
        call(
          "create_inbox_attachment",
          {
            conversation: conversationId,
            name: file.name,
            mime_type: file.mimeType,
            size: file.size,
          },
          uploadOf,
        ),
      confirmUpload: (attachmentId) => confirm(attachmentId),
      schedule: ({ conversationId, input, at }) =>
        call(
          "schedule_inbox_message",
          {
            conversation: conversationId,
            input: compact(messageArg(input)),
            scheduled_at: instantArg(at),
          },
          scheduledOf,
        ),
      scheduled: (conversationId) =>
        call(
          "list_scheduled_inbox_messages",
          { conversation: conversationId ?? null },
          scheduledListOf,
        ),
      reschedule: ({ scheduledId, at }) =>
        call(
          "reschedule_inbox_message",
          { scheduled: scheduledId, scheduled_at: instantArg(at) },
          scheduledOf,
        ),
      cancelScheduled: (scheduledId) =>
        call(
          "cancel_inbox_message",
          { scheduled: scheduledId },
          () => undefined,
        ),
    },
    drafts: inboxDrafts(call, (input) => compact(messageArg(input))),
    files: {
      pending: (limit) =>
        call("pending_inbox_files", { max: limit }, pendingFilesOf),
      stored: (attachmentId) => confirm(attachmentId),
      failed: ({ attachmentId, detail }) =>
        call(
          "inbox_file_failed",
          { attachment: attachmentId, detail },
          (value) => value === true,
        ),
    },
    deliveries: {
      record: (input) =>
        call(
          "record_delivery",
          {
            message: input.messageId,
            channel: input.channel,
            external_id: input.externalId,
            status: input.status,
            error: input.error,
          },
          () => undefined,
        ),
      setStatus: (input) =>
        call(
          "set_delivery_status",
          {
            channel: input.channel,
            external_id: input.externalId,
            status: input.status,
            error: input.error,
          },
          Number,
        ),
    },
    templates: {
      page: templatePages.page,
      facets: templatePages.facets,
      count: templatePages.count,
      getTemplate: (templateId) =>
        call("get_message_template", { template: templateId }, templateOf),
      upsert: ({ tenant, input }) =>
        call(
          "upsert_message_template",
          {
            tenant,
            input: compact({
              name: input.name,
              channel: input.channel,
              body: input.body,
              language: input.language,
              inbox_id: input.inboxId,
              variables: input.variables,
              external_id: input.externalId,
            }),
          },
          templateOf,
        ),
      delete: (id) =>
        call(
          "delete_message_template",
          { template: id },
          (value) => value === true,
        ),
    },
    inbound: {
      record: (input) =>
        call(
          "record_inbound",
          {
            input: compact({
              inbox_id: input.inboxId,
              thread_id: input.threadId,
              contact: contactArg(input.contact),
              message: messageArg(input.message),
              subject: input.subject,
              direction: input.direction,
              metadata: input.metadata,
            }),
          },
          inboundOf,
        ),
      store: (input) =>
        call(
          "store_inbound_event",
          {
            adapter: input.adapter,
            body: input.body,
            external_id: input.externalId,
            headers: input.headers,
            inbox: input.inboxId,
            tenant: input.tenant,
          },
          (value) => {
            const row = recordOf(value, "store_inbound_event");

            return {
              id: textOf(row["id"]),
              duplicate: row["duplicate"] === true,
            };
          },
        ),
      setStatus: ({ id, status, error, retryIn, lease }) =>
        call(
          "set_inbound_event_status",
          {
            event: id,
            status,
            error,
            retry_in: retryIn === undefined ? undefined : seconds(retryIn),
            lease: lease === undefined ? undefined : seconds(lease),
          },
          (value) => value === true,
        ),
      pending: (pending = {}) =>
        call(
          "pending_inbound_events",
          { max: pending.limit, max_attempts: pending.maxAttempts },
          storedEventsOf,
        ),
      purge: (purge = {}) =>
        call(
          "purge_inbound_events",
          {
            older_than:
              purge.olderThan === undefined
                ? undefined
                : seconds(purge.olderThan),
            batch: purge.batch,
          },
          Number,
        ),
    },
    wakeSnoozed: () => call("wake_snoozed_conversations", {}, Number),
    publishDue: (maxRows) =>
      call("publish_due_inbox_messages", { max_rows: maxRows }, Number),
    purgeContact: (contactId) =>
      call("purge_contact", { contact: contactId }, purgedOf),
  };

  const {
    inboxes,
    conversations,
    messages,
    drafts,
    files,
    deliveries,
    templates,
    inbound,
    ...hooks
  } = options.hooks ?? {};

  const groups = {
    inboxes,
    conversations,
    messages,
    drafts,
    files,
    deliveries,
    templates,
    inbound,
  };

  const logger = options.logger ? { logger: options.logger } : {};

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Inbox = withBlockHooks(
    {
      ...client,
      inboxes: withBlockHooks(client.inboxes, groups.inboxes, {
        block: "inbox.inboxes",
        ...logger,
      }),
      conversations: withBlockHooks(
        client.conversations,
        groups.conversations,
        { block: "inbox.conversations", ...logger },
      ),
      messages: withBlockHooks(client.messages, groups.messages, {
        block: "inbox.messages",
        ...logger,
      }),
      drafts: withBlockHooks(client.drafts, groups.drafts, {
        block: "inbox.drafts",
        ...logger,
      }),
      files: withBlockHooks(client.files, groups.files, {
        block: "inbox.files",
        ...logger,
      }),
      deliveries: withBlockHooks(client.deliveries, groups.deliveries, {
        block: "inbox.deliveries",
        ...logger,
      }),
      templates: withBlockHooks(client.templates, groups.templates, {
        block: "inbox.templates",
        ...logger,
      }),
      inbound: withBlockHooks(client.inbound, groups.inbound, {
        block: "inbox.inbound",
        ...logger,
      }),
    },
    hooks,
    { block: "inbox", ...logger },
  );

  return hooked;
}

import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  EntityList,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { MessageReaction } from "../messaging/messaging.ts";
import type { BlockTemporalOptions, CursorPageOptions } from "../shared.ts";
import type { InboxDrafts } from "./drafts.ts";
import type {
  BotMode,
  Conversation,
  ConversationEvent,
  ConversationPriority,
  ConversationStatus,
  DeliveryStatus,
  InboundResult,
  InboxChannel,
  InboxCounts,
  InboxFileSource,
  InboxMessage,
  InboxRow,
  InboxUpload,
  MessageTemplate,
  PendingInboxFile,
  PurgedContact,
  ScheduledInboxMessage,
  StoredInboundEvent,
} from "./types.ts";

type ConversationList = EntityList<Conversation, RequiredTenantOption>;

type InboxList = EntityList<InboxRow, RequiredTenantOption>;

type TemplateList = EntityList<MessageTemplate, RequiredTenantOption>;

export interface InboxOptions extends BlockTemporalOptions {
  /**
   * `sqlTransport(postgres.asUser(claims))` or `rpcTransport(supabase)` for a
   * member or a contact; over the service role for webhooks and workers.
   */
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** `withBlockHooks` hooks around the methods (ADR 0015). */
  readonly hooks?: InboxHooks;
  /** Receives the errors `after` hooks throw. */
  readonly logger?: Logger;
}

export interface CreateInboxInput {
  readonly tenant: string;
  readonly name: string;
  readonly channel?: InboxChannel;
  /** The channel's address: a phone number, a Slack team id, an email. */
  readonly address?: string;
  readonly botMode?: BotMode;
  /**
   * `widget: true` lets signed-in visitors open conversations in an in-app
   * inbox.
   */
  readonly settings?: Readonly<Record<string, unknown>>;
}

/** What `inboxes.setup` creates beyond the inbox itself. */
export interface SetupInboxInput extends CreateInboxInput {
  /** Added to the inbox in order. */
  readonly members?: readonly {
    readonly userId: string;
    readonly role: "agent" | "lead";
  }[];
  /** A team to create in the same tenant, with the users to put on it. */
  readonly team?: {
    readonly name: string;
    readonly userIds?: readonly string[];
  };
}

/** What `inboxes.setup` created. */
export interface SetupInboxResult {
  readonly inbox: InboxRow;
  readonly team?: { readonly id: string; readonly name: string };
}

export interface InboxPatch {
  readonly name?: string;
  readonly botMode?: BotMode;
  readonly settings?: Readonly<Record<string, unknown>>;
  readonly address?: string | null;
  readonly installationId?: string | null;
  readonly archived?: boolean;
}

/** A conversation's contact: a person id, or the fields to find or create one. */
export interface ContactInput {
  /** A person of the contacts block. */
  readonly id?: string;
  readonly userId?: string;
  readonly name?: string;
  readonly email?: string;
  readonly phone?: string;
  readonly avatarUrl?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** The contact's id on a channel, such as a WhatsApp number. */
  readonly identity?: { readonly channel: string; readonly externalId: string };
}

export interface MessageInput {
  readonly body: string;
  /** `note` is an internal note only staff see. */
  readonly kind?: "message" | "note";
  readonly format?: "text" | "markdown";
  /** Ids from `messages.createUpload`, uploaded by the caller. */
  readonly attachments?: readonly string[];
  /**
   * For the service: files that arrived on a channel. Each becomes a pending
   * attachment for `files.pending()`.
   */
  readonly files?: readonly InboxFileSource[];
  /** User ids; those who cannot read the inbox are dropped. */
  readonly mentions?: readonly string[];
  readonly replyTo?: string;
  readonly externalId?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** For the service: who writes. Defaults to `bot`. */
  readonly authorType?: "contact" | "bot" | "system";
  /**
   * For the service: the caller posts to the channel itself, so no outbound job
   * is queued.
   */
  readonly deliveredByCaller?: boolean;
}

/** What a scheduled reply carries: a message without the service's fields. */
export type ScheduledMessageInput = Pick<
  MessageInput,
  "body" | "format" | "attachments" | "mentions" | "replyTo" | "metadata"
>;

export interface StartConversationInput {
  /**
   * A contact id or the fields to find or create one. Leave it out on a widget
   * inbox to open the conversation as the signed-in visitor, staff included.
   */
  readonly contact?: string | ContactInput;
  readonly subject?: string;
  readonly priority?: ConversationPriority;
  readonly botMode?: BotMode;
  /** The Chat SDK thread id. Defaults to `inbox:<conversation id>`. */
  readonly threadId?: string;
  readonly assigneeId?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  readonly message?: string | MessageInput;
}

export interface MessagePageOptions extends CursorPageOptions<Temporal.Instant> {
  readonly direction?: "backward" | "forward";
  /**
   * The id of the message at `cursor` (the first one of the page for
   * `backward`, the last one for `forward`), so messages sent at the same
   * instant are neither skipped nor repeated.
   */
  readonly cursorId?: string;
}

export interface InboundInput {
  readonly inboxId: string;
  readonly threadId: string;
  readonly contact: ContactInput & {
    /** Shorthand for `identity` on the inbox's channel. */
    readonly externalId?: string;
  };
  readonly message: Omit<MessageInput, "kind" | "authorType" | "attachments">;
  readonly subject?: string;
  /** `outbound` records a message sent from the platform by someone else. */
  readonly direction?: "inbound" | "outbound";
  readonly metadata?: Readonly<Record<string, unknown>>;
}

export interface ConversationFilter extends CursorPageOptions<
  Pick<Conversation, "id" | "lastMessageAt">
> {
  readonly inboxId?: string;
  /** Defaults to `open`. */
  readonly status?: ConversationStatus | "all";
  readonly assignee?: "me" | "unassigned" | (string & {});
  readonly teamId?: string;
  readonly contactId?: string;
  readonly search?: string;
  /** The last item of the previous page. */
  readonly cursor?: Pick<Conversation, "id" | "lastMessageAt">;
  /** Up to 200. Defaults to 50. */
  readonly limit?: number;
}

export interface TemplateInput {
  readonly name: string;
  readonly channel: string;
  readonly body: string;
  readonly language?: string;
  readonly inboxId?: string;
  readonly variables?: readonly string[];
  readonly externalId?: string;
}

/** The `inbox` SQL module as typed calls. */
/** Hooks for `Inbox`: the top-level methods, and each group's under its name. */
export type InboxHooks = BlockHooks<Inbox> & {
  readonly inboxes?: BlockHooks<Inbox["inboxes"]>;
  readonly conversations?: BlockHooks<Inbox["conversations"]>;
  readonly messages?: BlockHooks<Inbox["messages"]>;
  readonly drafts?: BlockHooks<Inbox["drafts"]>;
  readonly files?: BlockHooks<Inbox["files"]>;
  readonly deliveries?: BlockHooks<Inbox["deliveries"]>;
  readonly templates?: BlockHooks<Inbox["templates"]>;
  readonly inbound?: BlockHooks<Inbox["inbound"]>;
};

export interface Inbox {
  readonly inboxes: {
    /**
     * Keyset `page`, `facets` and `count` of the organization's inboxes (ADR
     * 1077), by name. Archived inboxes are hidden unless the `archived` filter
     * is `["true"]`.
     */
    readonly page: InboxList["page"];
    readonly facets: InboxList["facets"];
    readonly count: InboxList["count"];
    /** One inbox by id, or a `not_found` error. */
    getInbox(inboxId: string): AsyncResult<InboxRow>;
    create(input: CreateInboxInput): AsyncResult<InboxRow>;
    update(input: { id: string; patch: InboxPatch }): AsyncResult<InboxRow>;
    /** `null` removes the member. */
    setMember(input: {
      inboxId: string;
      userId: string;
      role: "agent" | "lead" | null;
    }): AsyncResult<boolean>;
    createTeam(input: {
      tenant: string;
      name: string;
    }): AsyncResult<{ readonly id: string; readonly name: string }>;
    /**
     * Creates the inbox, adds its `members` and, with `team`, creates the team
     * and puts its users on it, one step after the other. The first failing
     * step ends the setup and its error is returned; what the earlier steps
     * created stays, and calling `update` or `setMember` finishes it.
     */
    setup(input: SetupInboxInput): AsyncResult<SetupInboxResult>;
    setTeamMember(input: {
      teamId: string;
      userId: string;
      present?: boolean | undefined;
    }): AsyncResult<boolean>;
  };
  readonly conversations: {
    open(input: {
      inboxId: string;
      input?: StartConversationInput | undefined;
    }): AsyncResult<Conversation>;
    /**
     * Open conversations by default.
     *
     * A capped convenience; `page` pages by keyset (ADR 1077).
     */
    list(input: {
      tenant: string | null;
      filter?: ConversationFilter | undefined;
    }): AsyncResult<readonly Conversation[]>;
    /**
     * Keyset `page`, `facets` and `count` of conversations (ADR 1077). `status`
     * is open by default (`["all"]` for every status); the organization is
     * required.
     */
    readonly page: ConversationList["page"];
    readonly facets: ConversationList["facets"];
    readonly count: ConversationList["count"];
    /** One conversation by id, or a `not_found` error. */
    getConversation(conversationId: string): AsyncResult<Conversation>;
    assign(input: {
      conversationId: string;
      to: {
        readonly assigneeId: string | null;
        readonly teamId?: string | null;
      };
    }): AsyncResult<Conversation>;
    setStatus(
      input: { conversationId: string; status: ConversationStatus } & {
        readonly snoozedUntil?: Temporal.Instant;
      },
    ): AsyncResult<Conversation>;
    snooze(input: {
      conversationId: string;
      until: Temporal.Instant;
    }): AsyncResult<Conversation>;
    resolve(conversationId: string): AsyncResult<Conversation>;
    reopen(conversationId: string): AsyncResult<Conversation>;
    /** Hands a bot conversation to staff (`bot_mode = 'human'`) and tells them. */
    handoff(input: {
      conversationId: string;
      reason?: string | undefined;
    }): AsyncResult<Conversation>;
    setBotMode(input: {
      conversationId: string;
      mode: BotMode;
      reason?: string | undefined;
    }): AsyncResult<Conversation>;
    markRead(conversationId: string): AsyncResult<Temporal.Instant>;
    /**
     * Claims or releases the stream a bot is writing into the conversation,
     * like `runs.claim` and `runs.release` of ai-chat. A `streamId` marks it
     * active and broadcasts `stream` on the conversation's messaging topic; a
     * `null` releases it. A claim while another stream is active fails with
     * `INBOX_STREAM_ACTIVE`.
     */
    setActiveStream(input: {
      conversationId: string;
      streamId: string | null;
    }): AsyncResult<Conversation>;
    /**
     * A typing ping on the conversation's messaging topic; the service names
     * the bot in `actor`.
     */
    typing(input: {
      conversationId: string;
      typing?: boolean | undefined;
      actor?: string | undefined;
    }): AsyncResult<boolean>;
    events(conversationId: string): AsyncResult<readonly ConversationEvent[]>;
    counts(tenant: string): AsyncResult<InboxCounts>;
    /**
     * Sends a reply to the customer, then resolves the conversation when
     * `resolve` is set. A failed send leaves the conversation as it was.
     */
    reply(input: {
      conversationId: string;
      input: MessageInput;
      resolve?: boolean | undefined;
    }): AsyncResult<InboxMessage>;
    /**
     * Takes a conversation from the bot: switches it to human mode and assigns
     * it to `assigneeId`.
     */
    takeOver(input: {
      conversationId: string;
      assigneeId: string;
      teamId?: string | null | undefined;
      reason?: string | undefined;
    }): AsyncResult<Conversation>;
  };
  readonly messages: {
    send(input: {
      conversationId: string;
      input: MessageInput;
    }): AsyncResult<InboxMessage>;
    /** An internal note only staff see. */
    note(input: {
      conversationId: string;
      body: string;
      input?:
        | Pick<MessageInput, "mentions" | "attachments" | "format">
        | undefined;
    }): AsyncResult<InboxMessage>;
    /**
     * A page oldest first. `backward` (the default) reads the newest messages
     * sent before `cursor`; `forward` reads the oldest sent after it.
     */
    list(
      input: { conversationId: string } & MessagePageOptions,
    ): AsyncResult<readonly InboxMessage[]>;
    get(messageId: string): AsyncResult<InboxMessage | null>;
    edit(input: { messageId: string; body: string }): AsyncResult<InboxMessage>;
    /** Leaves a tombstone with an empty body and deletes its attachments. */
    remove(messageId: string): AsyncResult<InboxMessage>;
    /** Needs the `reactions` module; returns the message's reactions. */
    react(
      input: { messageId: string; emoji: string } & {
        readonly present?: boolean;
        readonly actor?: string;
      },
    ): AsyncResult<readonly MessageReaction[]>;
    /**
     * A pending attachment on the conversation to upload a file to. Upload it
     * to `bucket` at `path`, call `confirmUpload`, then pass its id in
     * `attachments`.
     */
    createUpload(input: {
      conversationId: string;
      file: {
        readonly name: string;
        readonly mimeType?: string;
        readonly size?: number;
      };
    }): AsyncResult<InboxUpload>;
    /** Marks the uploaded file as stored (the `attachments` module). */
    confirmUpload(attachmentId: string): AsyncResult<void>;
    /**
     * Schedules a staff reply for `at` (in the future). It is sent as the
     * caller when `publishDue` runs after that time; until then only the caller
     * sees it.
     */
    schedule(input: {
      conversationId: string;
      input: ScheduledMessageInput;
      at: Temporal.Instant;
    }): AsyncResult<ScheduledInboxMessage>;
    /**
     * The caller's scheduled replies, soonest first, on one conversation or
     * all.
     */
    scheduled(
      conversationId?: string,
    ): AsyncResult<readonly ScheduledInboxMessage[]>;
    /** Moves the caller's scheduled reply to another future time. */
    reschedule(input: {
      scheduledId: string;
      at: Temporal.Instant;
    }): AsyncResult<ScheduledInboxMessage>;
    /** Deletes the caller's scheduled reply before it is sent. */
    cancelScheduled(scheduledId: string): AsyncResult<void>;
  };
  /** Reply drafts: the caller's own and the ai drafts staff review. */
  readonly drafts: InboxDrafts;
  /** Service only: the files that arrived on channels. */
  readonly files: {
    /** The channel files to fetch and upload, oldest first. */
    pending(limit?: number): AsyncResult<readonly PendingInboxFile[]>;
    /** Confirms a fetched and uploaded file. */
    stored(attachmentId: string): AsyncResult<void>;
    /** Gives up on a file the channel no longer serves. */
    failed(input: {
      attachmentId: string;
      detail?: string | undefined;
    }): AsyncResult<boolean>;
  };
  readonly deliveries: {
    /** Service only: after posting a message on its channel. */
    record(input: {
      readonly messageId: string;
      readonly channel: string;
      readonly externalId?: string;
      readonly status?: DeliveryStatus;
      readonly error?: string;
    }): AsyncResult<void>;
    /** Service only: a status callback; returns how many deliveries moved. */
    setStatus(input: {
      readonly channel: string;
      readonly externalId: string;
      readonly status: DeliveryStatus;
      readonly error?: string;
    }): AsyncResult<number>;
  };
  readonly templates: {
    /**
     * Keyset `page`, `facets` and `count` of the organization's message
     * templates (ADR 1077), by name.
     */
    readonly page: TemplateList["page"];
    readonly facets: TemplateList["facets"];
    readonly count: TemplateList["count"];
    /** One template by id, or a `not_found` error. */
    getTemplate(templateId: string): AsyncResult<MessageTemplate>;
    upsert(input: {
      tenant: string;
      input: TemplateInput;
    }): AsyncResult<MessageTemplate>;
    delete(id: string): AsyncResult<boolean>;
  };
  /** Service only: channel messages, the webhook store and its sweeps. */
  readonly inbound: {
    /**
     * A message that arrived on a channel: finds or opens the thread's
     * conversation.
     */
    record(input: InboundInput): AsyncResult<InboundResult>;
    store(input: {
      readonly adapter: string;
      readonly body: string;
      readonly externalId?: string;
      readonly headers?: Readonly<Record<string, string>>;
      readonly inboxId?: string;
      readonly tenant?: string;
    }): AsyncResult<{ readonly id: string; readonly duplicate: boolean }>;
    /**
     * Moves a stored event along. `processing` counts one attempt and leases
     * the event for `lease` (seconds or an interval, default 5 minutes), so
     * `pending` offers it again once the lease ran out. `failed` waits
     * `retryIn` (seconds or an interval) before `pending` offers it again;
     * without it the wait doubles per attempt, up to an hour.
     */
    setStatus(input: {
      id: string;
      status: "processing" | "processed" | "ignored" | "failed";
      error?: string | undefined;
      retryIn?: number | string | undefined;
      lease?: number | string | undefined;
    }): AsyncResult<boolean>;
    pending(options?: {
      readonly limit?: number;
      readonly maxAttempts?: number;
    }): AsyncResult<readonly StoredInboundEvent[]>;
    purge(options?: {
      readonly olderThan?: number | string;
      readonly batch?: number;
    }): AsyncResult<number>;
  };
  /**
   * Service only: reopens snoozed conversations whose time came, with the
   * `inbox_conversation.unsnoozed` event and a notification. Returns the
   * count.
   */
  wakeSnoozed(): AsyncResult<number>;
  /**
   * Service only: sends the scheduled replies whose time came, as their
   * authors. Returns the number sent.
   */
  publishDue(maxRows?: number): AsyncResult<number>;
  /**
   * Erases a contact and its conversations for a data subject request
   * (`inbox.manage` or the service). Remove the returned Storage objects
   * afterwards.
   */
  purgeContact(contactId: string): AsyncResult<PurgedContact>;
}

import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { AiRuns } from "./durable.ts";
import type { AiMessage } from "./message.ts";
import type {
  AiChatMessageStorage,
  AiChatRecord,
  AiChatInput,
  AiChatPatch,
  AiChatQuery,
  AiChatPage,
  AiProject,
  AiProjectInput,
  AiStoredMessage,
  AiMessageSibling,
  AiAppendResult,
  AiAssistantMessageOptions,
  AiSaveResult,
  AiStreamClaim,
  AiTurnContinuation,
  AiApprovalDecisions,
  AiRunRelease,
  AiToolApproval,
  AiToolApprovalRequest,
  AiToolPolicy,
  AiPendingInput,
  AiPendingInputRequest,
  AiFeedback,
  AiNoticeReceipt,
  AiChatShare,
  AiShareLink,
  SharedAiChat,
  AiModel,
  AiModelInput,
  AiModerationEvent,
  AiModerationInput,
  AiChatLink,
  AiChatParticipantRole,
  AiChatParticipant,
  AiChatParty,
  AiChatShareSummary,
  AiChatSubject,
  AiUserMessageOptions,
} from "./records.ts";
import type { AiSandboxes } from "./sandboxes.ts";

import {
  allWithFields,
  blockFields,
  extraOf,
  withFields,
} from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  oneOf,
  pageOf,
  instantOf,
} from "../shared.ts";
import { aiRunLookups } from "./durable.ts";
import { chatListSurface, projectListSurface } from "./lists.ts";
import {
  approvalDecisionsOf,
  approvalOf,
  claimOf,
  continuationOf,
  record,
  chatOf,
  projectOf,
  ROLES,
  storedOf,
  savedOf,
  policyOf,
  inputOf,
  feedbackOf,
  noticeOf,
  shareOf,
  sharedOf,
  modelOf,
  moderationOf,
  chatFields,
  patchFields,
  projectFields,
  canonical,
  nativeMessage,
  participantOf,
  linkOf,
  shareSummaryOf,
} from "./rows.ts";
import { aiSandboxes } from "./sandboxes.ts";

export type {
  AiChatMessageStorage,
  AiChatVisibility,
  AiChatRecord,
  AiChatInput,
  AiChatPatch,
  AiChatQuery,
  AiChatPage,
  AiProject,
  AiProjectInput,
  AiStoredMessageStatus,
  AiStoredMessage,
  AiMessageSibling,
  AiUserMessageTrigger,
  AiAppendResult,
  AiAssistantMessageOptions,
  AiSaveResult,
  AiStreamClaim,
  AiDisplacedRun,
  AiTurnContinuation,
  AiApprovalDecisions,
  AiRunStatus,
  AiRunRelease,
  AiApprovalDecision,
  AiToolApproval,
  AiToolApprovalRequest,
  AiToolPolicy,
  AiPendingInput,
  AiPendingInputRequest,
  AiFeedback,
  AiNoticeReceipt,
  AiChatShare,
  AiShareLink,
  SharedAiChat,
  AiModel,
  AiModelInput,
  AiModerationStage,
  AiModerationAction,
  AiModerationEvent,
  AiModerationInput,
  AiChatLink,
  AiChatParticipantKind,
  AiChatParticipantRole,
  AiChatParticipant,
  AiChatParty,
  AiChatShareSummary,
  AiChatSubject,
  AiUserMessageOptions,
} from "./records.ts";

export interface AiChatOptions<
  S extends StandardSchemaV1 | undefined = undefined,
  M extends string = string,
> extends BlockTemporalOptions {
  /**
   * `blocks.ai-chat.options.modes`, which `defineBlocks` passes from
   * `blocks.generated.ts`. It types a chat's `mode` as the union of the names.
   */
  readonly modes?: readonly M[];
  /**
   * A Standard Schema for the chat columns the app adds (columns the app's
   * schema files add to the table), keyed by column name. It types and parses
   * them on the chat reads, and validates them on `chats.create` and
   * `chats.update`, which return a `validation` error for a bad value.
   */
  readonly fields?: S;
  /**
   * The message shape `blocks.ai-chat.options.messages` installs, which
   * `defineBlocks` passes from `blocks.generated.ts`. With `parts: "native"`
   * the client stores the SDK's own message (the `native` of `appendUser` and
   * `saveAssistant`) in place of the canonical one.
   */
  readonly messages?: AiChatMessageStorage;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<AiChat<FieldsOf<S>, M>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /**
   * Calls as the user: `rpcTransport(supabase)` or
   * `sqlTransport(postgres.asUser(claims))`.
   */
  readonly transport: BlockTransport;
  /**
   * Calls as the service role, for what only the server writes (assistant
   * messages, stream claims, approvals, the model catalog). Defaults to
   * `transport`, which then has to be a service transport.
   */
  readonly service?: BlockTransport;
  /** The module schema (`blocks["ai-chat"].schema`), default `better_supabase`. */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

/**
 * `F` is the extra chat fields `options.fields` describes and `M` the chat
 * modes `options.modes` lists.
 */
export interface AiChat<
  F extends object = Record<never, never>,
  M extends string = string,
> {
  readonly chats: {
    /**
     * Keys besides the input's own are the chat's extra columns. `null` makes a
     * chat outside a tenant, with `options.tenant: false`.
     */
    create(input: {
      organizationId: string | null;
      input?: (AiChatInput<M> & Partial<F>) | undefined;
    }): AsyncResult<AiChatRecord<M> & F>;
    get(chatId: string): AsyncResult<AiChatRecord<M> & F>;
    /**
     * The caller's chats and the ones they take part in, in a tenant, with `q`
     * over titles and message text. The default order is newest activity first;
     * `projectId`, `pinned` and `archived` filter.
     */
    page(
      options: PageOptions & RequiredTenantOption,
    ): AsyncResult<ListPage<AiChatRecord<M> & F>>;
    /** The values of each facet (`pinned`, `archived`) and their chat counts. */
    facets(
      options: FacetOptions & RequiredTenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many chats match the page's filters. */
    count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
    /** A capped convenience; `page` pages by keyset (ADR 1077). */
    list(query?: AiChatQuery): AsyncResult<AiChatPage<F>>;
    /**
     * The chats about one record that the caller reads, most recent first: at
     * most `limit` (50 by default, 200 at most). Temporary chats stay out.
     */
    listForSubject(input: {
      readonly organizationId: string;
      readonly subject: AiChatSubject;
      readonly limit?: number;
    }): AsyncResult<readonly (AiChatRecord<M> & F)[]>;
    update(input: {
      chatId: string;
      patch: AiChatPatch<M> & Partial<F>;
    }): AsyncResult<AiChatRecord<M> & F>;
    remove(chatId: string): AsyncResult<boolean>;
    /**
     * Who each chat is shared with: the users (owner first), the number of
     * teams and whether a live link exists. Chats you can't read are omitted.
     */
    shareSummaries(
      chatIds: readonly string[],
    ): AsyncResult<readonly AiChatShareSummary[]>;
    /** Deletes expired temporary chats (service role); returns how many. */
    purge(batch?: number): AsyncResult<number>;
  };
  readonly projects: {
    /**
     * `null` makes a project outside a tenant. Keys of `fields` are the project
     * table's extra columns.
     */
    create(input: {
      organizationId: string | null;
      input: AiProjectInput & { readonly name: string };
      fields?: Readonly<Record<string, unknown>> | undefined;
    }): AsyncResult<AiProject>;
    update(input: {
      projectId: string;
      input: AiProjectInput;
      fields?: Readonly<Record<string, unknown>> | undefined;
    }): AsyncResult<AiProject>;
    /** One of the caller's projects, or a `not_found` error. */
    get(projectId: string): AsyncResult<AiProject>;
    /** The caller's projects in a tenant, pinned first. */
    page(
      options: PageOptions & RequiredTenantOption,
    ): AsyncResult<ListPage<AiProject>>;
    /** The values of each facet (`pinned`, `archived`) and their counts. */
    facets(
      options: FacetOptions & RequiredTenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many projects match the page's filters. */
    count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
    /** A capped convenience; `page` pages by keyset (ADR 1077). */
    list(organizationId: string | null): AsyncResult<readonly AiProject[]>;
    remove(projectId: string): AsyncResult<boolean>;
  };
  /** The people besides the owner who take part in a chat. */
  readonly participants: {
    /** Adds someone, or changes their role (the owner, or the service role). */
    add(
      input: { chatId: string; userId: string } & {
        readonly role?: AiChatParticipantRole;
        readonly fields?: Readonly<Record<string, unknown>>;
      },
    ): AsyncResult<AiChatParticipant>;
    /** The owner removes anyone; a participant removes themselves. */
    remove(input: { chatId: string; userId: string }): AsyncResult<boolean>;
    /**
     * Shares the chat with a team, a customer or an external email, and makes
     * it shared. Adding a team needs the teams module or `teamMembership`.
     */
    addParty(input: {
      chatId: string;
      party: AiChatParty;
      role?: AiChatParticipantRole | undefined;
    }): AsyncResult<AiChatParticipant>;
    removeParty(input: {
      chatId: string;
      party: AiChatParty;
    }): AsyncResult<boolean>;
    /** The owner first (role `owner`), then everyone the chat is shared with. */
    list(chatId: string): AsyncResult<readonly AiChatParticipant[]>;
  };
  /**
   * The live link: one token per chat that always shows the active branch.
   * Rotating it invalidates the old token; a snapshot link stays in `shares`.
   */
  readonly links: {
    create(chatId: string): AsyncResult<AiChatLink>;
    rotate(chatId: string): AsyncResult<AiChatLink>;
    revoke(chatId: string): AsyncResult<boolean>;
    /** Reads the chat behind a token; anyone with the token may. */
    get(token: string): AsyncResult<SharedAiChat>;
  };
  readonly messages: {
    /**
     * Stores the user's message under the chat's leaf. A retry with the same id
     * is a no-op. In a tree the same id with other parts is an edit, stored as
     * a sibling with a fresh id; in a linear list it replaces the message and
     * deletes the ones after it.
     */
    appendUser(
      input: { chatId: string; message: AiMessage } & AiUserMessageOptions,
    ): AsyncResult<AiAppendResult>;
    /** Stores an answer (service role); a retry with the same id updates it. */
    saveAssistant(input: {
      chatId: string;
      message: AiMessage;
      options: AiAssistantMessageOptions;
    }): AsyncResult<AiSaveResult>;
    /** The messages from the root to `leafId`, default the chat's leaf. */
    path(
      input: { chatId: string } & {
        readonly leafId?: string;
        readonly native?: boolean;
      },
    ): AsyncResult<readonly AiStoredMessage[]>;
    siblings(input: {
      chatId: string;
      messageId: string;
    }): AsyncResult<readonly AiMessageSibling[]>;
    /**
     * Shows the branch through `messageId`; returns the new leaf. A linear list
     * has no branches and answers `AI_CHAT_LINEAR`.
     */
    switchBranch(input: {
      chatId: string;
      messageId: string;
    }): AsyncResult<string>;
  };
  /**
   * The sandboxes chats and harness sessions started, with one idle-stop claim
   * for both (service role, except `list`).
   */
  readonly sandboxes: AiSandboxes;
  /** Runs: the stream claim, lookups, steps and the approval inbox. */
  readonly runs: AiRuns & {
    /** Claims the chat's answer for one stream (service role). */
    claim(
      input: { chatId: string; streamId: string } & {
        readonly model?: string;
        readonly messageId?: string;
        readonly engine?: string;
        /** The durable engine's own run id, such as a Workflow SDK run. */
        readonly externalRunId?: string;
      },
    ): AsyncResult<AiStreamClaim>;
    /**
     * Claims the next segment of the durable turn an approval belongs to, once
     * none of the turn's approvals is pending (service role). For a decision
     * made outside `approvals.decideAll`.
     */
    continueTurn(input: {
      approvalId: string;
    }): AsyncResult<AiTurnContinuation>;
    release(
      input: { chatId: string; streamId: string } & AiRunRelease,
    ): AsyncResult<boolean>;
    /** Asks the running answer to stop; `undefined` when none runs. */
    stop(
      chatId: string,
    ): AsyncResult<
      { readonly streamId: string; readonly runId: string } | undefined
    >;
    /**
     * Writes the gateway's cost once it is known: on the run `runId`, or else
     * on the runs of `generationId`. With the usage block installed it also
     * meters the cost on `options.costMeter`, once per run.
     */
    setCost(
      input: (
        | { readonly generationId: string; readonly runId?: string }
        | { readonly runId: string; readonly generationId?: string }
      ) & {
        readonly costMicroUsd: number;
        readonly usage?: Readonly<Record<string, unknown>> | undefined;
      },
    ): AsyncResult<boolean>;
  };
  readonly approvals: {
    request(input: {
      chatId: string;
      request: AiToolApprovalRequest;
    }): AsyncResult<AiToolApproval>;
    decide(input: {
      approvalId: string;
      approved: boolean;
      reason?: string | undefined;
    }): AsyncResult<AiToolApproval>;
    /**
     * Decides several waiting tool calls of one chat in one transaction and,
     * when that settles a durable turn, claims its next segment in the same
     * call. One decision that fails undoes all of them.
     */
    decideAll(input: {
      chatId: string;
      decisions: readonly {
        readonly approvalId: string;
        readonly approved: boolean;
        readonly reason?: string | undefined;
      }[];
    }): AsyncResult<AiApprovalDecisions>;
    list(input: {
      chatId: string;
      approvalIds?: readonly string[] | undefined;
    }): AsyncResult<readonly AiToolApproval[]>;
    /**
     * Uses an approved call once, right before the tool runs (service role).
     * `input` is what the tool runs with; it must match the approved input,
     * else `AI_APPROVAL_INPUT_CHANGED`. A second use is
     * `AI_APPROVAL_CONSUMED`.
     */
    consume(input: {
      approvalId: string;
      input: unknown;
    }): AsyncResult<AiToolApproval>;
    /** Sets a tool's policy for a tenant (`ai_chat.manage`); `null` removes it. */
    setPolicy(input: {
      organizationId: string;
      tool: string;
      policy: AiToolPolicy | null;
    }): AsyncResult<AiToolPolicy | undefined>;
    policies(
      organizationId: string,
    ): AsyncResult<Readonly<Record<string, AiToolPolicy>>>;
  };
  readonly inputs: {
    open(input: {
      chatId: string;
      request: AiPendingInputRequest;
    }): AsyncResult<AiPendingInput>;
    answer(input: {
      inputId: string;
      answer: unknown;
    }): AsyncResult<AiPendingInput>;
  };
  readonly feedback: {
    rate(
      input: { chatId: string; messageId: string; rating: -1 | 0 | 1 } & {
        readonly reason?: string;
        readonly comment?: string;
      },
    ): AsyncResult<AiFeedback>;
  };
  /** Receipts of the notice that a person talks to an AI system. */
  readonly notices: {
    /**
     * Records that the signed-in user was shown `version` of the notice. Call
     * it when the notice renders, before the first message. A second call for
     * the same chat and version returns the first receipt.
     */
    record(input: {
      chatId: string;
      version: string;
      locale?: string | undefined;
    }): AsyncResult<AiNoticeReceipt>;
    /** The caller's receipts in a chat; everyone's for the service role. */
    list(chatId: string): AsyncResult<readonly AiNoticeReceipt[]>;
  };
  readonly shares: {
    create(input: {
      chatId: string;
      leafId?: string | undefined;
    }): AsyncResult<AiShareLink>;
    revoke(shareId: string): AsyncResult<boolean>;
    list(chatId: string): AsyncResult<readonly AiChatShare[]>;
    /** Reads a shared chat by its token; anyone with the token may. */
    get(token: string): AsyncResult<SharedAiChat>;
  };
  readonly models: {
    /** The enabled models the tenant's plans allow. */
    allowed(organizationId?: string | null): AsyncResult<readonly AiModel[]>;
    /** Upserts the catalog (service role); `prune` deletes the rest. */
    upsert(
      input: { models: readonly AiModelInput[] } & { readonly prune?: boolean },
    ): AsyncResult<number>;
  };
  readonly moderation: {
    /** Keys of `fields` are the moderation table's extra columns. */
    record(input: {
      event: AiModerationInput;
      fields?: Readonly<Record<string, unknown>> | undefined;
    }): AsyncResult<AiModerationEvent>;
    list(input: {
      organizationId: string;
      size?: number | undefined;
    }): AsyncResult<readonly AiModerationEvent[]>;
  };
}

/** The topic of one chat's events (`message.saved`, `stream.started`, ...). */
export function aiChatTopic(chatId: string, prefix = "ai-chat"): string {
  return `${prefix}:${chatId}`;
}

/** The topic that tells a user their chat list changed. */
export function aiChatListTopic(userId: string, prefix = "ai-chats"): string {
  return `${prefix}:${userId}`;
}

function partyValue(party: AiChatParty): string {
  if (party.kind === "team") {
    return party.teamId;
  }

  if (party.kind === "customer") {
    return party.userId;
  }

  if (party.kind === "contact") {
    return party.contactId;
  }

  return party.email;
}

const CHAT_INPUT: ReadonlySet<string> = new Set([
  "id",
  "title",
  "model",
  "projectId",
  "agentId",
  "subject",
  "visibility",
  "mode",
  "pinned",
  "temporary",
  "ownerId",
  "archived",
]);

export function createAiChat<
  S extends StandardSchemaV1 | undefined = undefined,
  const M extends string = string,
>(options: AiChatOptions<S, M>): AiChat<FieldsOf<S>, M> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const fields: BlockFields<F> = blockFields(options.fields, "chat fields");

  const typed = (value: unknown): AsyncResult<AiChatRecord<M> & F> =>
    AsyncResult.from(() =>
      // SAFETY: a check constraint from options.modes limits the stored mode
      // to M, so the row's text is one of the listed names.
      withFields(fields, value, chatOf(value) as AiChatRecord<M>),
    );

  const checked = (input: object): AsyncResult<Record<string, unknown>> =>
    AsyncResult.from(() => fields.write(extraOf(input, CHAT_INPUT)));

  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const isTrue = (value: unknown): boolean => value === true;

  const native = options.messages?.parts === "native";

  const messageOf = (
    message: AiMessage,
    raw: unknown,
    fields: Readonly<Record<string, unknown>> | undefined,
  ): Record<string, unknown> => ({
    ...(native && raw !== undefined ? nativeMessage(raw) : canonical(message)),
    ...(fields === undefined ? {} : { fields }),
  });

  const count = (value: unknown): number =>
    typeof value === "number" ? value : Number(value ?? 0);

  const chatPages = entityList<
    readonly [unknown, AiChatRecord],
    RequiredTenantOption
  >({
    entity: "ai_chat",
    surface: chatListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_ai_chats",
    rowOf: (row) => [row, chatOf(row)] as const,
  });

  const projectPages = entityList<AiProject, RequiredTenantOption>({
    entity: "ai_project",
    surface: projectListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_ai_projects",
    rowOf: (row) => projectOf(row),
  });

  const client: AiChat<F, M> = {
    chats: {
      create: ({ organizationId, input = {} }) =>
        checked(input).andThen((extra) =>
          (input.ownerId === undefined ? call : service)(
            "create_ai_chat",
            {
              tenant: organizationId,
              fields: { ...extra, ...chatFields(input) },
            },
            (value) => value,
          ).andThen(typed),
        ),
      get: (chatId) =>
        call("get_ai_chat", { chat: chatId }, (value) => value).andThen(typed),
      page: (pageOptions) =>
        chatPages.page(pageOptions).andThen((page) =>
          AsyncResult.from(() => allWithFields(fields, page.items)).map(
            (items) => ({
              ...page,
              // SAFETY: options.modes' check constraint limits the stored
              // mode to M.
              items: items as (AiChatRecord<M> & F)[],
            }),
          ),
        ),
      facets: chatPages.facets,
      count: chatPages.count,
      list: (query = {}) =>
        call(
          "list_ai_chats",
          {
            tenant: query.organizationId ?? null,
            search: query.search,
            project: query.projectId,
            pinned: query.pinned,
            archived: query.archived,
            after: pageOf(query).cursor,
            size: pageOf(query).limit,
          },
          (value) => {
            const row = recordOf(value, "list_ai_chats");

            return {
              items: recordsOf(row["items"], "list_ai_chats").map(
                (item) => [item, chatOf(item)] as const,
              ),
              next: optionalText(row["next"]),
            };
          },
        ).andThen(async ({ items, next }) => {
          const parsed = await allWithFields(fields, items);

          return parsed.ok ? ok({ items: parsed.data, next }) : parsed;
        }),
      listForSubject: ({ organizationId, subject, limit }) =>
        call(
          "list_ai_chats_for_subject",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            size: limit,
          },
          (value) =>
            recordsOf(value, "list_ai_chats_for_subject").map(
              (item) => [item, chatOf(item)] as const,
            ),
        ).andThen(async (items) => {
          const parsed = await allWithFields(fields, items);

          // SAFETY: options.modes' check constraint limits the stored mode
          // to M.
          return parsed.ok
            ? ok(parsed.data as (AiChatRecord<M> & F)[])
            : parsed;
        }),
      update: ({ chatId, patch }) =>
        checked(patch).andThen((extra) =>
          call(
            "update_ai_chat",
            { chat: chatId, fields: { ...extra, ...patchFields(patch) } },
            (value) => value,
          ).andThen(typed),
        ),
      remove: (chatId) => call("delete_ai_chat", { chat: chatId }, isTrue),
      shareSummaries: (chatIds) =>
        call("ai_chat_share_summaries", { chats: [...chatIds] }, (value) =>
          recordsOf(value, "ai_chat_share_summaries").map(shareSummaryOf),
        ),
      purge: (batch) => service("purge_ai_chats", { batch }, count),
    },
    projects: {
      create: ({ organizationId, input, fields: extra = {} }) =>
        call(
          "upsert_ai_project",
          {
            id: null,
            tenant: organizationId,
            fields: { ...extra, ...projectFields(input) },
          },
          projectOf,
        ),
      update: ({ projectId, input, fields: extra = {} }) =>
        call(
          "upsert_ai_project",
          {
            id: projectId,
            tenant: null,
            fields: { ...extra, ...projectFields(input) },
          },
          projectOf,
        ),
      get: (projectId) =>
        call("get_ai_project", { id: projectId }, (value) =>
          value === null || value === undefined ? undefined : projectOf(value),
        ).andThen((row) => foundOrNotFound("ai_project", row, projectId)),
      page: projectPages.page,
      facets: projectPages.facets,
      count: projectPages.count,
      list: (organizationId) =>
        call("list_ai_projects", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_ai_projects").map(projectOf),
        ),
      remove: (projectId) =>
        call("delete_ai_project", { id: projectId }, isTrue),
    },
    participants: {
      add: ({ chatId, userId, ...addOptions }) =>
        call(
          "create_ai_chat_participant",
          {
            chat: chatId,
            participant: userId,
            participant_role: addOptions.role,
            fields: addOptions.fields,
          },
          participantOf,
        ),
      remove: ({ chatId, userId }) =>
        call(
          "delete_ai_chat_participant",
          { chat: chatId, participant: userId },
          isTrue,
        ),
      addParty: ({ chatId, party, role }) =>
        call(
          "create_ai_chat_party",
          {
            chat: chatId,
            party_kind: party.kind,
            party: partyValue(party),
            participant_role: role,
          },
          participantOf,
        ),
      removeParty: ({ chatId, party }) =>
        call(
          "delete_ai_chat_party",
          { chat: chatId, party_kind: party.kind, party: partyValue(party) },
          isTrue,
        ),
      list: (chatId) =>
        call("list_ai_chat_participants", { chat: chatId }, (value) =>
          recordsOf(value, "list_ai_chat_participants").map(participantOf),
        ),
    },
    links: {
      create: (chatId) => call("create_ai_chat_link", { chat: chatId }, linkOf),
      rotate: (chatId) => call("rotate_ai_chat_link", { chat: chatId }, linkOf),
      revoke: (chatId) => call("revoke_ai_chat_link", { chat: chatId }, isTrue),
      get: (token) => call("get_ai_chat_by_link", { token }, sharedOf),
    },
    messages: {
      appendUser: ({ chatId, message, ...appendOptions }) =>
        call(
          "append_ai_user_message",
          {
            chat: chatId,
            message: messageOf(
              message,
              appendOptions.native,
              appendOptions.fields,
            ),
            trigger: appendOptions.trigger,
            message_id: appendOptions.messageId,
          },
          savedOf,
        ),
      saveAssistant: ({ chatId, message, options: saveOptions }) =>
        service(
          "upsert_ai_assistant_message",
          {
            chat: chatId,
            message: messageOf(message, saveOptions.native, saveOptions.fields),
            parent_id: saveOptions.parentId,
            status: saveOptions.status,
            model: saveOptions.model,
            ...(native && saveOptions.native !== undefined
              ? { format: "native" }
              : {
                  format: saveOptions.format,
                  native:
                    saveOptions.native === undefined
                      ? undefined
                      : { value: saveOptions.native },
                }),
            run: saveOptions.runId,
          },
          savedOf,
        ),
      path: ({ chatId, ...pathOptions }) =>
        call(
          "ai_message_path",
          {
            chat: chatId,
            leaf: pathOptions.leafId,
            include_native: pathOptions.native,
          },
          (value) =>
            recordsOf(value, "ai_message_path").map((row) => {
              const stored = storedOf(row);
              const native = stored.native;

              return isRecord(native) && "value" in native
                ? { ...stored, native: native["value"] }
                : stored;
            }),
        ),
      siblings: ({ chatId, messageId }) =>
        call(
          "ai_message_siblings",
          { chat: chatId, message_id: messageId },
          (value) =>
            recordsOf(value, "ai_message_siblings").map((row) => ({
              id: textOf(row["id"]),
              role: oneOf(row["role"], ROLES, "user"),
              createdAt: instantOf(row["created_at"]),
            })),
        ),
      switchBranch: ({ chatId, messageId }) =>
        call(
          "switch_ai_branch",
          { chat: chatId, message_id: messageId },
          (value) => textOf(recordOf(value, "switch_ai_branch")["leaf_id"]),
        ),
    },
    sandboxes: aiSandboxes(call, service),
    runs: {
      ...aiRunLookups(options),
      claim: ({ chatId, streamId, ...claimOptions }) =>
        service(
          "claim_ai_chat_stream",
          {
            chat: chatId,
            stream: streamId,
            model: claimOptions.model,
            message_id: claimOptions.messageId,
            engine: claimOptions.engine,
            external_run_id: claimOptions.externalRunId,
          },
          claimOf,
        ),
      continueTurn: ({ approvalId }) =>
        service(
          "continue_ai_chat_turn",
          { approval_id: approvalId },
          continuationOf,
        ),
      release: ({ chatId, streamId, ...release }) =>
        service(
          "release_ai_chat_stream",
          {
            chat: chatId,
            stream: streamId,
            status: release.status,
            usage: release.usage,
            generation_id: release.generationId,
            error: release.error,
            cost_micro_usd: release.costMicroUsd,
          },
          isTrue,
        ),
      stop: (chatId) =>
        call("request_ai_chat_stop", { chat: chatId }, (value) => {
          const row = record(value);
          const streamId = optionalText(row["stream_id"]);
          const runId = optionalText(row["run_id"]);

          return streamId && runId ? { streamId, runId } : undefined;
        }),
      setCost: ({ generationId, runId, costMicroUsd, usage }) =>
        service(
          "set_ai_run_cost",
          {
            generation_id: generationId ?? null,
            cost_micro_usd: costMicroUsd,
            usage,
            run: runId,
          },
          isTrue,
        ),
    },
    approvals: {
      request: ({ chatId, request }) =>
        service(
          "record_ai_tool_approval",
          {
            chat: chatId,
            approval: {
              approval_id: request.approvalId,
              tool: request.tool,
              tool_call_id: request.toolCallId,
              input: request.input ?? null,
              run_id: request.runId ?? null,
              message_id: request.messageId ?? null,
              signature: request.signature ?? null,
            },
          },
          approvalOf,
        ),
      decide: ({ approvalId, approved, reason }) =>
        call(
          "decide_ai_tool_approval",
          { approval_id: approvalId, approved, reason },
          approvalOf,
        ),
      decideAll: ({ chatId, decisions }) =>
        call(
          "decide_ai_tool_approvals",
          {
            chat: chatId,
            decisions: decisions.map((decision) => ({
              approval_id: decision.approvalId,
              approved: decision.approved,
              reason: decision.reason ?? null,
            })),
          },
          approvalDecisionsOf,
        ),
      list: ({ chatId, approvalIds }) =>
        call(
          "get_ai_tool_approvals",
          { chat: chatId, ids: approvalIds },
          (value) => recordsOf(value, "get_ai_tool_approvals").map(approvalOf),
        ),
      consume: ({ approvalId, input }) =>
        service(
          "consume_ai_tool_approval",
          { approval_id: approvalId, input: input ?? null },
          approvalOf,
        ),
      setPolicy: ({ organizationId, tool, policy }) =>
        call(
          "set_ai_tool_policy",
          { tenant: organizationId, tool, policy },
          (value) => policyOf(record(value)["policy"]),
        ),
      policies: (organizationId) =>
        call("ai_tool_policies_for", { tenant: organizationId }, (value) => {
          const policies: Record<string, AiToolPolicy> = {};

          for (const [tool, policy] of Object.entries(record(value))) {
            const known = policyOf(policy);

            if (known) {
              policies[tool] = known;
            }
          }

          return policies;
        }),
    },
    inputs: {
      open: ({ chatId, request }) =>
        service(
          "open_ai_pending_input",
          {
            chat: chatId,
            input: {
              question: request.question,
              schema: request.schema ?? null,
              run_id: request.runId ?? null,
              tool_call_id: request.toolCallId ?? null,
            },
          },
          inputOf,
        ),
      answer: ({ inputId, answer }) =>
        call(
          "answer_ai_pending_input",
          { id: inputId, answer: { value: answer } },
          inputOf,
        ),
    },
    feedback: {
      rate: ({ chatId, messageId, rating, ...rateOptions }) =>
        call(
          "rate_ai_message",
          {
            chat: chatId,
            message_id: messageId,
            rating: rating === 0 ? null : rating,
            reason: rateOptions.reason,
            comment: rateOptions.comment,
          },
          (value) =>
            value === null || value === undefined
              ? {
                  chatId,
                  messageId,
                  rating: 0,
                  reason: undefined,
                  comment: undefined,
                }
              : feedbackOf(value),
        ),
    },
    notices: {
      record: ({ chatId, version, locale }) =>
        call("record_ai_notice", { chat: chatId, version, locale }, noticeOf),
      list: (chatId) =>
        call("list_ai_notices", { chat: chatId }, (value) =>
          Array.isArray(value) ? value.map(noticeOf) : [],
        ),
    },
    shares: {
      create: ({ chatId, leafId }) =>
        call("share_ai_chat", { chat: chatId, leaf: leafId }, (value) => {
          const row = recordOf(value, "share_ai_chat");

          return {
            id: textOf(row["id"]),
            token: textOf(row["token"]),
            leafId: textOf(row["leaf_id"]),
            createdAt: instantOf(row["created_at"]),
          };
        }),
      revoke: (shareId) =>
        call("revoke_ai_chat_share", { id: shareId }, isTrue),
      list: (chatId) =>
        call("list_ai_chat_shares", { chat: chatId }, (value) =>
          recordsOf(value, "list_ai_chat_shares").map(shareOf),
        ),
      get: (token) => call("get_shared_ai_chat", { token }, sharedOf),
    },
    models: {
      allowed: (organizationId) =>
        call("allowed_ai_models", { tenant: organizationId ?? null }, (value) =>
          recordsOf(value, "allowed_ai_models").map(modelOf),
        ),
      upsert: ({ models, ...upsertOptions }) =>
        service(
          "upsert_ai_models",
          { models: { models }, prune: upsertOptions.prune },
          count,
        ),
    },
    moderation: {
      record: ({ event, fields: extra }) =>
        service(
          "record_ai_moderation_event",
          {
            event: {
              ...(extra === undefined ? {} : { fields: extra }),
              organization_id: event.organizationId ?? null,
              stage: event.stage,
              action: event.action,
              chat_id: event.chatId ?? null,
              message_id: event.messageId ?? null,
              user_id: event.userId ?? null,
              category: event.category,
              score: event.score ?? null,
            },
          },
          moderationOf,
        ),
      list: ({ organizationId, size }) =>
        call(
          "list_ai_moderation_events",
          { tenant: organizationId, size },
          (value) =>
            recordsOf(value, "list_ai_moderation_events").map(moderationOf),
        ),
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "ai-chat",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

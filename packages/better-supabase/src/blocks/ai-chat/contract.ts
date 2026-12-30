import type { FieldsOf } from "../../core/block-fields.ts";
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
import type { AsyncResult } from "../../core/result.ts";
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
     * Keeps the summary of the messages up to `throughMessageId` on the chat
     * (the service role only). Later turns send it in place of those messages,
     * so the prompt starts with the same bytes every time. `null` clears it.
     */
    setSummary(input: {
      readonly chatId: string;
      readonly summary: string | null;
      readonly throughMessageId?: string;
    }): AsyncResult<boolean>;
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
    /**
     * Records several waiting tool calls of one chat in one transaction
     * (service role). A retry returns the stored rows in the same order.
     */
    requestAll(input: {
      chatId: string;
      requests: readonly AiToolApprovalRequest[];
    }): AsyncResult<readonly AiToolApproval[]>;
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

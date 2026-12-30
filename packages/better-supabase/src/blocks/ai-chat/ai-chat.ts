import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type { RequiredTenantOption } from "../../core/entity-list.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { AiChat, AiChatOptions } from "./contract.ts";
import type { AiMessage } from "./message.ts";
import type {
  AiChatRecord,
  AiProject,
  AiToolPolicy,
  AiChatParty,
} from "./records.ts";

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
  AiChatSummary,
} from "./records.ts";

export type { AiChat, AiChatOptions } from "./contract.ts";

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
      setSummary: ({ chatId, summary, throughMessageId }) =>
        service(
          "set_ai_chat_summary",
          {
            chat: chatId,
            summary,
            through_message_id: throughMessageId ?? null,
          },
          isTrue,
        ),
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
      requestAll: ({ chatId, requests }) =>
        service(
          "record_ai_tool_approvals",
          {
            chat: chatId,
            approvals: requests.map((request) => ({
              approval_id: request.approvalId,
              tool: request.tool,
              tool_call_id: request.toolCallId,
              input: request.input ?? null,
              run_id: request.runId ?? null,
              message_id: request.messageId ?? null,
              signature: request.signature ?? null,
            })),
          },
          (value) =>
            recordsOf(value, "record_ai_tool_approvals").map(approvalOf),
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

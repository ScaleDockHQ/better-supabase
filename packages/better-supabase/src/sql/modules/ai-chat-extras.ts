import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout } from "../module-types.ts";
import type { AiChatNames } from "./ai-chat.ts";
import type { ApproverCheck } from "./approver.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  actorApprovalForbidden,
  CALLER_IS_PRINCIPAL,
  fail,
  insertExtraColumns,
  raise,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  pageSize,
} from "../shared.ts";
import { turnContinuation } from "./ai-chat-continuation.ts";
import {
  asText,
  assignments,
  columnOr,
  rowJson,
  variableConflict,
  writtenPairs,
} from "./ai-chat-tables.ts";
import {
  AI_TOOL_SUBJECT,
  approvalJson,
  askRules,
  blockFiling,
  consumeToolApproval,
  ruleSync,
  toolApprovalsBlock,
} from "./ai-chat-tool-approvals.ts";
import { linkedPolicy } from "./approvals.ts";
import { AI_TOOL_APPROVAL, approverCheck } from "./approver.ts";
import { READ_ONLY_GUARD } from "./drive-kit.ts";

function inputJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "inputs", row, [
    ["id", "id"],
    ["chat_id", "chat"],
    ["run_id", "run"],
    ["tool_call_id", "toolCall"],
    ["question", "question"],
    ["schema", "schema"],
    ["answer", "answer"],
    ["answered_at", "answeredAt"],
    ["created_at", "createdAt"],
  ]);
}

function modelJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "models", row, [
    ["model_id", "id"],
    ["provider", "provider"],
    ["name", "name"],
    ["pricing", "pricing", "'{}'::jsonb"],
    ["capabilities", "capabilities", "'{}'::jsonb"],
    ["plans", "plans"],
    ["enabled", "enabled"],
    ["refreshed_at", "refreshedAt"],
  ]).replace(
    `'plans', ${row}.${ctx.col("models", "plans")}`,
    `'plans', to_jsonb(${row}.${ctx.col("models", "plans")})`,
  );
}

function moderationJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "moderation", row, [
    ["id", "id"],
    ["organization_id", "tenant"],
    ["chat_id", "chat"],
    ["message_id", "message"],
    ["user_id", "user"],
    ["stage", "stage"],
    ["category", "category"],
    ["score", "score"],
    ["action", "action"],
    ["created_at", "createdAt"],
  ]);
}

/**
 * The provider's approver check for a waiting tool call, whose subject is the
 * tool name.
 */
function toolApprover(
  ctx: BlockSqlContext,
  names: AiChatNames,
  layout: BlockSqlLayout,
): ApproverCheck | undefined {
  const a = names.c.approvals;
  const ch = names.c.chats;

  return approverCheck(ctx, layout, {
    kind: AI_TOOL_APPROVAL,
    subject: `v_row.${a.tool}`,
    tenant: `(select c.${ch.tenant} from ${names.t.chats} c where c.${ch.id} = v_row.${a.chat})`,
    requester: `v_row.${a.owner}`,
  });
}

/**
 * Who may decide a waiting tool call besides the service role: a user the
 * provider's approver check allows (never the chat's owner when the check is
 * distinct), else the chat's owner. Either way the caller is the user, never an
 * agent or OAuth client holding their delegated token.
 */
function approver(
  names: AiChatNames,
  check: ApproverCheck | undefined,
): string {
  const a = names.c.approvals;

  if (check === undefined) {
    return `${CALLER_IS_PRINCIPAL} and v_row.${a.owner} = (select auth.uid())`;
  }

  const distinct = check.distinct
    ? `v_row.${a.owner} is distinct from (select auth.uid()) and `
    : "";

  return `${CALLER_IS_PRINCIPAL} and (select auth.uid()) is not null and ${distinct}coalesce((${check.sql}), false)`;
}

function approvals(
  ctx: BlockSqlContext,
  names: AiChatNames,
  layout: BlockSqlLayout,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t, perm } = names;
  const ch = names.c.chats;
  const a = names.c.approvals;
  const po = names.c.policies;
  const i = names.c.inputs;

  const can = (tenant: string, permission: string): string =>
    ctx.scope.can(tenant, permission);

  const provider = toolApprover(ctx, names, layout);

  const field = (key: string): string =>
    `record_ai_tool_approval.approval ->> '${key}'`;

  const [approvalColumns, approvalValues] = writtenPairs(ctx, "approvals", [
    ["id", `\n    ${field("approval_id")}`],
    ["chat", `v_chat.${ch.id}`],
    ["owner", `v_chat.${ch.owner}`],
    ["run", `\n    (${field("run_id")})::uuid`],
    ["message", names.messages.id(field("message_id"))],
    ["tool", `\n    ${field("tool")}`],
    ["toolCall", field("tool_call_id")],
    ["input", "\n    record_ai_tool_approval.approval -> 'input'"],
    ["signature", field("signature")],
  ]);

  const [inputColumns, inputValues] = writtenPairs(ctx, "inputs", [
    ["chat", `\n    v_chat.${ch.id}`],
    ["owner", `v_chat.${ch.owner}`],
    ["run", "(open_ai_pending_input.input ->> 'run_id')::uuid"],
    ["toolCall", "\n    open_ai_pending_input.input ->> 'tool_call_id'"],
    ["question", "open_ai_pending_input.input ->> 'question'"],
    ["schema", "\n    open_ai_pending_input.input -> 'schema'"],
  ]);

  const block = toolApprovalsBlock(ctx);

  const linked =
    block === undefined &&
    ctx.installed("approvals") &&
    ctx.of("approvals").mode !== "custom"
      ? ctx.of("approvals")
      : undefined;

  const serviceOnly = raise(
    "Only the server records this",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  const chatTenant = (chat: string): string =>
    `(select c.${ch.tenant} from ${t.chats} c where c.${ch.id} = ${chat})`;

  const policyEvent = ctx.record({
    type: "ai_tool_policy.updated",
    payload:
      "jsonb_build_object('organizationId', set_ai_tool_policy.tenant::text, 'tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy)",
    subject:
      "'organizations/' || set_ai_tool_policy.tenant::text || '/ai-tool-policies/' || set_ai_tool_policy.tool",
    tenant: "set_ai_tool_policy.tenant",
    audit: {
      category: "ai",
      targetType: "ai_tool_policy",
      recordId: "set_ai_tool_policy.tool",
    },
  });

  const decidedEvent = ctx.record({
    type: "ai_tool_approval.decided",
    payload: `jsonb_build_object('organizationId', ${chatTenant(`v_row.${a.chat}`)}::text, 'chatId', v_row.${a.chat}, 'approvalId', v_row.${a.id}, 'tool', v_row.${a.tool}, 'decision', v_decision)`,
    subject: `'ai-chats/' || v_row.${a.chat}::text`,
    tenant: chatTenant(`v_row.${a.chat}`),
    key: `'ai_tool_approval.decided:' || v_row.${a.id}`,
    audit: {
      category: "ai",
      targetType: "ai_tool_approval",
      recordId: `v_row.${a.id}`,
      targetLabel: `v_row.${a.tool}`,
    },
  });

  return `-- Records a tool call that waits for approval (the service role only).
-- approval holds approval_id, tool, tool_call_id and optionally input,
-- run_id, message_id and signature. A retry returns the stored row.
create or replace function ${fn("record_ai_tool_approval")}(chat uuid, approval jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
${variableConflict(ctx, "approvals")}
declare
  v_chat ${t.chats};
  v_row ${t.approvals};${
    block === undefined
      ? ""
      : `
  v_payload jsonb;
  v_policy jsonb;
  v_request jsonb;`
  }
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = record_ai_tool_approval.chat;`, raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "record_ai_tool_approval.chat"), "service caller")}
  insert into ${t.approvals} (${approvalColumns})
  values (${approvalValues}
  )
  on conflict (${a.id}) do nothing;
  select * into v_row from ${t.approvals} x where x.${a.id} = record_ai_tool_approval.approval ->> 'approval_id';
  if v_row.${a.chat} <> v_chat.${ch.id} then
    ${raise("Approval % belongs to another chat", "23505", "AI_APPROVAL_EXISTS", `v_row.${a.id}`)}
  end if;
  perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, null, 'approval.requested', jsonb_build_object('approvalId', v_row.${a.id}), false);${
    linked === undefined
      ? ""
      : `
  if v_row.${a.decision} is null and not exists (
    select 1 from ${linked.table("requests")} r
    where r.${linked.col("requests", "subjectType")} = ${sqlString(AI_TOOL_SUBJECT)} and r.${linked.col("requests", "subjectId")} = v_row.${a.id}
  ) then
    perform ${linked.fn("open_approval")}(
      v_chat.${ch.tenant}, ${sqlString(AI_TOOL_SUBJECT)}, v_row.${a.id}, 'run', ${linkedPolicy()}, null,
      jsonb_build_object('chatId', v_chat.${ch.id}, 'tool', v_row.${a.tool}, 'toolCallId', v_row.${a.toolCall}, 'input', ${columnOr(ctx, "approvals", "v_row", "input")})
    );
  end if;`
  }${block === undefined ? "" : blockFiling(ctx, names, block)}
  return ${approvalJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("record_ai_tool_approval")}(uuid, jsonb)`)}

-- Records the decision on a waiting tool call, once; ${linked === undefined ? "decide_ai_tool_approval calls it after its own checks" : "decide_ai_tool_approval and the approvals module call it after their own checks"}.
-- Repeating the same decision returns the row.
create or replace function ${fn("apply_ai_tool_approval")}(approval_id text, approved boolean, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t.approvals};
  v_decision text := case when apply_ai_tool_approval.approved then 'approved' else 'denied' end;
begin
  ${loadRecordUnguarded(`select * into v_row from ${t.approvals} x where x.${a.id} = apply_ai_tool_approval.approval_id for update;`, raise("No approval %", "P0002", "AI_APPROVAL_NOT_FOUND", "apply_ai_tool_approval.approval_id"), "internal function")}
  if apply_ai_tool_approval.approved is null then
    ${raise("Approve or deny", "22023", "AI_APPROVAL_INVALID")}
  end if;
  if v_row.${a.decision} is not null then
    if ${asText(ctx, "approvals", `v_row.${a.decision}`)} = v_decision then
      return ${approvalJson(ctx, "v_row")};
    end if;
    ${raise("Approval % was already %", "P0001", "AI_APPROVAL_DECIDED", `v_row.${a.id}`, `v_row.${a.decision}`)}
  end if;
  update ${t.approvals} x set
    ${a.decision} = ${ctx.cast("approvals", "decision", "v_decision")},${assignments(
      ctx,
      "approvals",
      [
        ["reason", () => "apply_ai_tool_approval.reason"],
        ["decidedBy", () => "auth.uid()"],
      ],
    )}
    ${a.decidedAt} = now()
  where x.${a.id} = v_row.${a.id}
  returning * into v_row;
  perform ${fn("ai_chat_notify")}(v_row.${a.chat}, null, 'approval.decided', jsonb_build_object('approvalId', v_row.${a.id}, 'decision', v_decision), false);
  ${decidedEvent}${
    linked === undefined
      ? ""
      : `
  perform ${linked.fn("approval_settle")}(${sqlString(AI_TOOL_SUBJECT)}, v_row.${a.id}, 'run',
    case when apply_ai_tool_approval.approved then 'approved' else 'rejected' end, auth.uid(), apply_ai_tool_approval.reason);`
  }
  return ${approvalJson(ctx, "v_row")};
end;
$$;
revoke execute on function ${fn("apply_ai_tool_approval")}(text, boolean, text) from public, anon, authenticated;

-- Whether the caller may decide the waiting tool call: ${provider === undefined ? "the chat's owner" : `a user the authorization provider's ${provider.template} allows${provider.distinct ? " other than the chat's owner" : ""}`}.
create or replace function ${fn("ai_tool_approval_approvable")}(approval_id text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t.approvals};
begin
  select * into v_row from ${t.approvals} x where x.${a.id} = ai_tool_approval_approvable.approval_id;
  return found and v_row.${a.decision} is null and coalesce(${approver(names, provider)}, false);
end;
$$;
revoke execute on function ${fn("ai_tool_approval_approvable")}(text) from public, anon, authenticated;

-- Approves or denies a waiting tool call, once; the service role or ${provider === undefined ? "the chat's owner" : `a user the authorization provider's ${provider.template} allows${provider.distinct ? " other than the chat's owner" : ""}`}.
-- Repeating the same decision returns the row. An agent or OAuth client acting
-- for the user may not decide (ACTOR_APPROVAL_FORBIDDEN).
create or replace function ${fn("decide_ai_tool_approval")}(approval_id text, approved boolean, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t.approvals};
begin
  ${READ_ONLY_GUARD}
  ${actorApprovalForbidden()}
  select * into v_row from ${t.approvals} x where x.${a.id} = decide_ai_tool_approval.approval_id for update;${
    block === undefined
      ? `
  if not found or not (${SERVICE_CALLER} or ${approver(names, provider)}) then
    ${raise("No approval %", "P0002", "AI_APPROVAL_NOT_FOUND", "decide_ai_tool_approval.approval_id")}
  end if;`
      : `
  if not found or not (${SERVICE_CALLER}
    or (v_row.${a.request} is not null and ${block.approvals.fn("approval_eligible")}(v_row.${a.request}))
    or (v_row.${a.request} is null and ${approver(names, provider)})) then
    ${raise("No approval %", "P0002", "AI_APPROVAL_NOT_FOUND", "decide_ai_tool_approval.approval_id")}
  end if;
  if v_row.${a.request} is not null then
    if decide_ai_tool_approval.approved is null then
      ${raise("Approve or deny", "22023", "AI_APPROVAL_INVALID")}
    end if;
    -- The approvals block decides; its final decision applies it here. The
    -- service role decides for the chat's owner, who filed the call.
    perform ${block.approvals.fn("decide_approval")}(v_row.${a.request}, case when decide_ai_tool_approval.approved then 'approved' else 'rejected' end, decide_ai_tool_approval.reason, case when ${SERVICE_CALLER} then v_row.${a.owner} end);
    select * into v_row from ${t.approvals} x where x.${a.id} = decide_ai_tool_approval.approval_id;
    return ${approvalJson(ctx, "v_row")};
  end if;`
  }
  return ${fn("apply_ai_tool_approval")}(decide_ai_tool_approval.approval_id, decide_ai_tool_approval.approved, decide_ai_tool_approval.reason);
end;
$$;
${userGrant(`${fn("decide_ai_tool_approval")}(text, boolean, text)`)}

${turnContinuation(ctx, names)}

-- A chat's approvals, oldest first; ids narrows them.
create or replace function ${fn("get_ai_tool_approvals")}(chat uuid, ids text[] default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${fn("ai_chat_can_read")}(get_ai_tool_approvals.chat) then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "get_ai_tool_approvals.chat")}
  end if;
  return (
    select coalesce(jsonb_agg(${approvalJson(ctx, "x")} order by x.${a.createdAt}), '[]'::jsonb)
    from ${t.approvals} x
    where x.${a.chat} = get_ai_tool_approvals.chat
      and (get_ai_tool_approvals.ids is null or x.${a.id} = any (get_ai_tool_approvals.ids))
  );
end;
$$;
${userGrant(`${fn("get_ai_tool_approvals")}(uuid, text[])`)}

${consumeToolApproval(ctx, names, block)}

-- Sets whether a tool runs (auto), asks (ask) or never runs (deny) in a
-- tenant (${perm.admin}); policy null removes the rule. Only the user sets it,
-- so an agent can't turn its own approvals off.
create or replace function ${fn("set_ai_tool_policy")}(tenant ${ctx.idType}, tool text, policy text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column${
    block === undefined
      ? ""
      : `
declare
  v_rule uuid;`
  }
begin
  ${actorApprovalForbidden()}
  if not (${SERVICE_CALLER} or ${can("set_ai_tool_policy.tenant", perm.admin)}) then
    ${raise("You may not change tool policies here", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
${block === undefined ? "" : ruleSync(block)}
  if set_ai_tool_policy.policy is null${block === undefined ? "" : " or set_ai_tool_policy.policy = 'ask'"} then
    delete from ${t.policies} x where x.${po.tenant} = set_ai_tool_policy.tenant and x.${po.tool} = set_ai_tool_policy.tool;
    ${policyEvent}
    return jsonb_build_object('tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy);
  end if;
  insert into ${t.policies} (${po.tenant}, ${po.tool}, ${po.policy})
  values (set_ai_tool_policy.tenant, set_ai_tool_policy.tool, ${ctx.cast("policies", "policy", "set_ai_tool_policy.policy")})
  on conflict (${po.tenant}, ${po.tool}) do update set ${po.policy} = excluded.${po.policy}${ctx.has("policies", "updatedAt") ? `, ${po.updatedAt} = now()` : ""};
  ${policyEvent}
  return jsonb_build_object('tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy);
end;
$$;
${userGrant(`${fn("set_ai_tool_policy")}(${ctx.idType}, text, text)`)}

-- A tenant's tool rules as { tool: policy }, for members (${perm.read}).
create or replace function ${fn("ai_tool_policies_for")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${can("ai_tool_policies_for.tenant", perm.read)}) then
    return '{}'::jsonb;
  end if;
  return ${block === undefined ? "" : `${askRules(block, "ai_tool_policies_for.tenant")} || `}(
    select coalesce(jsonb_object_agg(x.${po.tool}, x.${po.policy}), '{}'::jsonb)
    from ${t.policies} x where x.${po.tenant} = ai_tool_policies_for.tenant
  );
end;
$$;
${userGrant(`${fn("ai_tool_policies_for")}(${ctx.idType})`)}

-- Records a question for the user (the service role only): input holds
-- question and optionally schema (a JSON Schema), run_id and tool_call_id.
create or replace function ${fn("open_ai_pending_input")}(chat uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chat ${t.chats};
  v_row ${t.inputs};
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = open_ai_pending_input.chat;`, raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "open_ai_pending_input.chat"), "service caller")}
  insert into ${t.inputs} (${inputColumns})
  values (${inputValues}
  )
  returning * into v_row;
  perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, null, 'input.requested', jsonb_build_object('inputId', v_row.${i.id}), false);
  return ${inputJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("open_ai_pending_input")}(uuid, jsonb)`)}

-- Answers a question once; the chat's owner or the service role.
-- @bsb-human-only
create or replace function ${fn("answer_ai_pending_input")}(id uuid, answer jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t.inputs};
begin
  select * into v_row from ${t.inputs} x where x.${i.id} = answer_ai_pending_input.id for update;
  if not found or not (${SERVICE_CALLER} or coalesce(v_row.${i.owner} = (select auth.uid()), false)) then
    ${raise("No question %", "P0002", "AI_INPUT_NOT_FOUND", "answer_ai_pending_input.id")}
  end if;
  if v_row.${i.answeredAt} is not null then
    ${raise("Question % was answered", "P0001", "AI_INPUT_ANSWERED", "answer_ai_pending_input.id")}
  end if;
  update ${t.inputs} x set ${i.answer} = coalesce(answer_ai_pending_input.answer, 'null'::jsonb), ${i.answeredAt} = now()
  where x.${i.id} = v_row.${i.id}
  returning * into v_row;
  perform ${fn("ai_chat_notify")}(v_row.${i.chat}, null, 'input.answered', jsonb_build_object('inputId', v_row.${i.id}), false);
  return ${inputJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("answer_ai_pending_input")}(uuid, jsonb)`)}`;
}

function sharing(ctx: BlockSqlContext, names: AiChatNames): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t, perm } = names;
  const ch = names.c.chats;
  const m = names.c.messages;
  const f = names.c.feedback;
  const sh = names.c.shares;

  const can = (tenant: string, permission: string): string =>
    ctx.scope.can(tenant, permission);

  const shared = ctx.record({
    type: "ai_chat.shared",
    payload: `jsonb_build_object('chatId', v_chat.${ch.id}, 'shareId', v_id, 'organizationId', v_chat.${ch.tenant}::text, 'ownerId', v_chat.${ch.owner}, 'leafId', v_leaf)`,
    subject: `'ai-chats/' || v_chat.${ch.id}::text`,
    tenant: `v_chat.${ch.tenant}`,
    key: `'ai_chat.shared:' || v_id::text`,
    audit: {
      category: "ai",
      targetType: "ai_chat_share",
      recordId: "v_id::text",
    },
  });

  const revoked = ctx.record({
    type: "ai_chat.share_revoked",
    payload: `jsonb_build_object('chatId', v_chat.${ch.id}, 'shareId', revoke_ai_chat_share.id, 'organizationId', v_chat.${ch.tenant}::text, 'ownerId', v_chat.${ch.owner})`,
    subject: `'ai-chats/' || v_chat.${ch.id}::text`,
    tenant: `v_chat.${ch.tenant}`,
    audit: {
      category: "ai",
      targetType: "ai_chat_share",
      recordId: "revoke_ai_chat_share.id::text",
    },
  });

  const [ratingColumns, ratingValues] = writtenPairs(ctx, "feedback", [
    ["chat", "rate_ai_message.chat"],
    ["message", names.messages.id("rate_ai_message.message_id")],
    ["user", "auth.uid()"],
    ["rating", "rate_ai_message.rating"],
    ["reason", "rate_ai_message.reason"],
    ["comment", "rate_ai_message.comment"],
  ]);

  const rated = [
    `${f.rating} = excluded.${f.rating}`,
    ...(["reason", "comment"] as const)
      .filter((column) => ctx.has("feedback", column))
      .map((column) => `${f[column]} = excluded.${f[column]}`),
    ...(ctx.has("feedback", "updatedAt") ? [`${f.updatedAt} = now()`] : []),
  ].join(", ");

  const hash = (token: string): string =>
    `encode(sha256(convert_to(${token}, 'UTF8')), 'hex')`;

  const text = `-- Rates a reply: 1 or -1, with an optional reason and comment; rating null
-- removes the caller's rating. Anyone who can read the chat may rate.
create or replace function ${fn("rate_ai_message")}(chat uuid, message_id text, rating integer, reason text default null, comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if auth.uid() is null or not ${fn("ai_chat_can_read")}(rate_ai_message.chat) then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "rate_ai_message.chat")}
  end if;
  if not exists (select 1 from ${t.messages} x where x.${m.chat} = rate_ai_message.chat and x.${m.id} = ${names.messages.id("rate_ai_message.message_id")}) then
    ${raise("No message %", "P0002", "AI_MESSAGE_NOT_FOUND", "rate_ai_message.message_id")}
  end if;
  if rate_ai_message.rating is null then
    delete from ${t.feedback} x
    where x.${f.chat} = rate_ai_message.chat and x.${f.message} = ${names.messages.id("rate_ai_message.message_id")} and x.${f.user} = auth.uid();
    return null;
  end if;
  insert into ${t.feedback} (${ratingColumns})
  values (${ratingValues})
  on conflict (${f.chat}, ${f.message}, ${f.user}) do update set
    ${rated};
  return jsonb_build_object('chat_id', rate_ai_message.chat, 'message_id', rate_ai_message.message_id, 'rating', rate_ai_message.rating, 'reason', rate_ai_message.reason, 'comment', rate_ai_message.comment);
end;
$$;
${userGrant(`${fn("rate_ai_message")}(uuid, text, integer, text, text)`)}

-- Creates a read-only link to the branch ending at leaf (default: the one
-- the chat shows); the owner with ${perm.share}. The token is returned once
-- and only its SHA-256 is stored.
create or replace function ${fn("share_ai_chat")}(chat uuid, leaf text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chat ${t.chats};
  v_leaf ${names.messages.idType};
  v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  v_id uuid;
  v_created timestamptz;
begin
  select * into v_chat from ${t.chats} x where x.${ch.id} = share_ai_chat.chat;
  if not found or v_chat.${ch.owner} is distinct from auth.uid() then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "share_ai_chat.chat")}
  end if;
  if not ${names.tenantless ? `(v_chat.${ch.tenant} is null or ${can(`v_chat.${ch.tenant}`, perm.share)})` : can(`v_chat.${ch.tenant}`, perm.share)} then
    ${raise("You may not share chats here", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
  v_leaf := coalesce(${names.messages.id("share_ai_chat.leaf")}, v_chat.${ch.leaf});
  if v_leaf is null or not exists (select 1 from ${t.messages} x where x.${m.chat} = v_chat.${ch.id} and x.${m.id} = v_leaf) then
    ${raise("Nothing to share yet", "P0002", "AI_MESSAGE_NOT_FOUND")}
  end if;
  insert into ${t.shares} (${sh.chat}, ${sh.tokenHash}, ${sh.leaf}, ${sh.createdBy})
  values (v_chat.${ch.id}, ${hash("v_token")}, v_leaf, auth.uid())
  returning ${sh.id}, ${sh.createdAt} into v_id, v_created;
  ${shared}
  return jsonb_build_object('id', v_id, 'token', v_token, 'leaf_id', v_leaf, 'created_at', v_created);
end;
$$;
${userGrant(`${fn("share_ai_chat")}(uuid, text)`)}

-- Revokes a link; whoever made it, the chat's owner or the service role.
create or replace function ${fn("revoke_ai_chat_share")}(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chat_id uuid;
  v_chat ${t.chats};
begin
  update ${t.shares} x set ${sh.revokedAt} = now()
  where x.${sh.id} = revoke_ai_chat_share.id
    and x.${sh.revokedAt} is null
    and (
      ${SERVICE_CALLER}
      or x.${sh.createdBy} = (select auth.uid())
      or exists (select 1 from ${t.chats} c where c.${ch.id} = x.${sh.chat} and c.${ch.owner} = (select auth.uid()))
    )
  returning x.${sh.chat} into v_chat_id;
  if v_chat_id is null then
    return false;
  end if;
  select * into v_chat from ${t.chats} c where c.${ch.id} = v_chat_id;
  ${revoked}
  return true;
end;
$$;
${userGrant(`${fn("revoke_ai_chat_share")}(uuid)`)}

-- A chat's links, newest first, without their tokens.
create or replace function ${fn("list_ai_chat_shares")}(chat uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x.${sh.id}, 'leaf_id', x.${sh.leaf}, 'created_by', x.${sh.createdBy},
    'created_at', x.${sh.createdAt}, 'revoked_at', x.${sh.revokedAt}
  ) order by x.${sh.createdAt} desc), '[]'::jsonb)
  from ${t.shares} x
  join ${t.chats} c on c.${ch.id} = x.${sh.chat}
  where x.${sh.chat} = list_ai_chat_shares.chat
    and (${SERVICE_CALLER} or c.${ch.owner} = (select auth.uid()));
$$;
${userGrant(`${fn("list_ai_chat_shares")}(uuid)`)}

-- The shared branch for a link token, for anyone holding it: { chat,
-- leaf_id, messages }, or null when the link is unknown or revoked.
create or replace function ${fn("get_shared_ai_chat")}(token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_share ${t.shares};
  v_chat ${t.chats};
begin
  if get_shared_ai_chat.token is null or get_shared_ai_chat.token !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  ${loadRecordUnguarded(
    `select * into v_share from ${t.shares} x
  where x.${sh.tokenHash} = ${hash("get_shared_ai_chat.token")} and x.${sh.revokedAt} is null;`,
    "return null;",
    "claimed or matched by secret",
  )}
  select * into v_chat from ${t.chats} x where x.${ch.id} = v_share.${sh.chat};
  return jsonb_build_object(
    'chat', jsonb_build_object('id', v_chat.${ch.id}, 'title', v_chat.${ch.title}, 'model', v_chat.${ch.model}, 'created_at', ${columnOr(ctx, "chats", "v_chat", "createdAt")}),
    'leaf_id', v_share.${sh.leaf},
    'messages', ${fn("ai_message_path_of")}(v_chat.${ch.id}, v_share.${sh.leaf}${names.messages.uuid ? "::text" : ""}, false)
  );
end;
$$;
revoke execute on function ${fn("get_shared_ai_chat")}(text) from public;
grant execute on function ${fn("get_shared_ai_chat")}(text) to anon, authenticated, service_role;`;

  // With share-links installed, its file declares the four share functions on
  // share_links, so this module leaves them out.
  const links = ctx.installed("share-links")
    ? ctx.of("share-links").mode !== "custom"
    : false;

  return links ? text.slice(0, text.indexOf(SHARE_MARKER)).trimEnd() : text;
}

const SHARE_MARKER = "-- Creates a read-only link to the branch ending at leaf";

function catalog(ctx: BlockSqlContext, names: AiChatNames): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t, perm } = names;
  const ch = names.c.chats;
  const mo = names.c.models;
  const md = names.c.moderation;

  const can = (tenant: string, permission: string): string =>
    ctx.scope.can(tenant, permission);

  const entitled = ctx.entitlements("v_tenant");

  const planned = entitled
    ? `(v_tenant is not null and x.${mo.plans} && ${entitled})`
    : "false";

  const serviceOnly = raise(
    "Only the server records this",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  const [modelColumns, modelValues] = writtenPairs(ctx, "models", [
    ["id", "\n    e ->> 'id'"],
    [
      "provider",
      "\n    coalesce(e ->> 'provider', split_part(e ->> 'id', '/', 1))",
    ],
    ["name", "\n    coalesce(e ->> 'name', e ->> 'id')"],
    ["pricing", "\n    coalesce(e -> 'pricing', '{}'::jsonb)"],
    ["capabilities", "\n    coalesce(e -> 'capabilities', '{}'::jsonb)"],
    [
      "plans",
      "\n    coalesce(array(select jsonb_array_elements_text(e -> 'plans')), '{}'::text[])",
    ],
    ["enabled", "\n    coalesce((e ->> 'enabled')::boolean, true)"],
  ]);

  const [eventColumns, eventValues] = writtenPairs(ctx, "moderation", [
    [
      "tenant",
      `\n    (record_ai_moderation_event.event ->> 'organization_id')::${ctx.idType}`,
    ],
    ["chat", "\n    (record_ai_moderation_event.event ->> 'chat_id')::uuid"],
    [
      "message",
      `\n    ${names.messages.id("record_ai_moderation_event.event ->> 'message_id'")}`,
    ],
    ["user", "\n    (record_ai_moderation_event.event ->> 'user_id')::uuid"],
    [
      "stage",
      `\n    ${ctx.cast("moderation", "stage", "record_ai_moderation_event.event ->> 'stage'")}`,
    ],
    ["category", "\n    record_ai_moderation_event.event ->> 'category'"],
    ["score", "\n    (record_ai_moderation_event.event ->> 'score')::real"],
    [
      "action",
      `\n    ${ctx.cast("moderation", "action", "record_ai_moderation_event.event ->> 'action'")}`,
    ],
  ]);

  const eventExtras = insertExtraColumns(
    t.moderation,
    names.extras.moderation,
    "coalesce(record_ai_moderation_event.event -> 'fields', '{}'::jsonb)",
  );

  return `-- Upserts models from the gateway (the service role only): models is an
-- array, or an object whose models key holds one. Each element holds id, and optionally provider, name, pricing, capabilities, plans and
-- enabled. prune deletes the models missing from the list.
create or replace function ${fn("upsert_ai_models")}(models jsonb, prune boolean default false)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
  v_models jsonb := case jsonb_typeof(upsert_ai_models.models)
    when 'array' then upsert_ai_models.models
    when 'object' then coalesce(upsert_ai_models.models -> 'models', '[]'::jsonb)
    else '[]'::jsonb
  end;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  insert into ${t.models} (${modelColumns})
  select${modelValues.replaceAll(", \n", ",\n")}
  from jsonb_array_elements(v_models) e
  where nullif(e ->> 'id', '') is not null
  on conflict (${mo.id}) do update set
    ${mo.provider} = excluded.${mo.provider},
    ${mo.name} = excluded.${mo.name}${["pricing", "capabilities", "refreshedAt"]
      .filter((column) => ctx.has("models", column))
      .map(
        (column) =>
          `,\n    ${ctx.col("models", column)} = ${column === "refreshedAt" ? "now()" : `excluded.${ctx.col("models", column)}`}`,
      )
      .join("")};
  get diagnostics v_count = row_count;
  if upsert_ai_models.prune then
    delete from ${t.models} x
    where x.${mo.id} not in (select e ->> 'id' from jsonb_array_elements(v_models) e where e ->> 'id' is not null);
  end if;
  return v_count;
end;
$$;
${serviceGrant(`${fn("upsert_ai_models")}(jsonb, boolean)`)}

-- The models a tenant may pick: enabled ones with no plans, and, with the
-- entitlements module, those whose plans the tenant holds.
create or replace function ${fn("allowed_ai_models")}(tenant ${ctx.idType} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := allowed_ai_models.tenant;
begin
  if v_tenant is not null and not (${SERVICE_CALLER} or ${can("v_tenant", perm.read)}) then
    v_tenant := null;
  end if;
  return (
    select coalesce(jsonb_agg(${modelJson(ctx, "x")} order by x.${mo.provider}, x.${mo.name}), '[]'::jsonb)
    from ${t.models} x
    where x.${mo.enabled} and (cardinality(x.${mo.plans}) = 0 or ${planned})
  );
end;
$$;
${userGrant(`${fn("allowed_ai_models")}(${ctx.idType})`)}

-- Records a moderation decision (the service role only): event holds
-- organization_id, stage, category, action and optionally chat_id,
-- message_id, user_id and score.
create or replace function ${fn("record_ai_moderation_event")}(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t.moderation};
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  insert into ${t.moderation} (${eventColumns}${eventExtras.columns})
  values (${eventValues}${eventExtras.values}
  )
  returning * into v_row;
  return ${moderationJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("record_ai_moderation_event")}(jsonb)`)}

-- A tenant's moderation decisions, newest first (${perm.moderate}).
create or replace function ${fn("list_ai_moderation_events")}(tenant ${ctx.idType}, size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${can("list_ai_moderation_events.tenant", perm.moderate)}) then
    ${raise("You may not review moderation here", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
  return (
    select coalesce(jsonb_agg(${moderationJson(ctx, "page")} order by page.${md.createdAt} desc), '[]'::jsonb)
    from (
      select * from ${t.moderation} x
      where x.${md.tenant} = list_ai_moderation_events.tenant
      order by x.${md.createdAt} desc
      limit ${pageSize("list_ai_moderation_events.size", 100, 1000)}
    ) page
  );
end;
$$;
${userGrant(`${fn("list_ai_moderation_events")}(${ctx.idType}, integer)`)}

-- Deletes expired temporary chats, at most batch per call.
create or replace function ${fn("purge_ai_chats")}(batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  with doomed as (
    select x.${ch.id} from ${t.chats} x
    where x.${ch.temporary} and x.${ch.expiresAt} <= now()
      and not ${ctx.held("ai_chats", `x.${ch.tenant}`)}
    limit greatest(coalesce(purge_ai_chats.batch, 1000), 1)
  )
  delete from ${t.chats} c using doomed where c.${ch.id} = doomed.${ch.id};
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn("purge_ai_chats")}(integer)`)}`;
}

/** The receipts of the notice that a person talks to an AI system. */
function notices(ctx: BlockSqlContext, names: AiChatNames): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const no = names.c.notices;

  const json = (row: string): string =>
    rowJson(ctx, "notices", row, [
      ["chat_id", "chat"],
      ["user_id", "user"],
      ["version", "version"],
      ["locale", "locale"],
      ["shown_at", "shownAt"],
    ]);

  const [columns, values] = writtenPairs(ctx, "notices", [
    ["chat", "record_ai_notice.chat"],
    ["user", "auth.uid()"],
    ["version", "trim(record_ai_notice.version)"],
    ["locale", "nullif(trim(record_ai_notice.locale), '')"],
  ]);

  return `-- Records that the caller was shown a version of the AI notice in a chat they
-- can read. The first time stands: a second call returns the same receipt. Only
-- a person sees a notice, so an agent acting for them leaves no receipt.
-- @bsb-human-only
create or replace function ${fn("record_ai_notice")}(chat uuid, version text, locale text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t.notices};
begin
  if auth.uid() is null or not ${fn("ai_chat_can_read")}(record_ai_notice.chat) then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "record_ai_notice.chat")}
  end if;
  if coalesce(length(trim(record_ai_notice.version)), 0) not between 1 and 100 then
    ${fail("AI_NOTICE_INVALID", "a notice version has 1 to 100 characters", "22023")}
  end if;
  if length(nullif(trim(record_ai_notice.locale), '')) not between 2 and 35 then
    ${fail("AI_NOTICE_INVALID", "a notice locale is a language tag of 2 to 35 characters", "22023")}
  end if;
  insert into ${t.notices} (${columns})
  values (${values})
  on conflict (${no.chat}, ${no.user}, ${no.version}) do nothing;
  select * into v_row from ${t.notices} x
  where x.${no.chat} = record_ai_notice.chat and x.${no.user} = auth.uid() and x.${no.version} = trim(record_ai_notice.version);
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("record_ai_notice")}(uuid, text, text)`)}

-- The receipts of a chat, oldest first: the caller's own, or everyone's for
-- the service role.
create or replace function ${fn("list_ai_notices")}(chat uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${json("x")} order by x.${no.shownAt}, x.${no.user}, x.${no.version}), '[]'::jsonb)
  from ${t.notices} x
  where x.${no.chat} = list_ai_notices.chat and (${SERVICE_CALLER} or x.${no.user} = auth.uid());
$$;
${userGrant(`${fn("list_ai_notices")}(uuid)`)}`;
}

/**
 * Approvals, policies, questions, feedback, notice receipts, links, models and
 * moderation.
 */
export function aiChatExtras(
  ctx: BlockSqlContext,
  names: AiChatNames,
  layout: BlockSqlLayout,
): string {
  return `${approvals(ctx, names, layout)}

${sharing(ctx, names)}

${notices(ctx, names)}

${catalog(ctx, names)}`;
}

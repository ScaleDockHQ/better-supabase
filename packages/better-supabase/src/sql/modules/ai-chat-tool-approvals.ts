import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { SUBJECT_TYPE_PATTERN } from "../../core/subject-type.ts";
import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { conflict, raise, SERVICE_CALLER, serviceGrant } from "../shared.ts";
import { asText, columnOr, rowJson } from "./ai-chat-tables.ts";
import { tenantPoliciesOn } from "./approvals-tenant.ts";

/**
 * Tool calls the ai-chat block files with approvals; their subject is its
 * approval row, action `run`.
 */
export const AI_TOOL_SUBJECT = "ai_tool_approval";

/** What `options.approvals: "block"` files tool calls on. */
export interface ToolApprovalsBlock {
  /** The approvals module. */
  readonly approvals: BlockSqlContext;
  /** The subject type of the requests, `options.approvalSubject`. */
  readonly subject: string;
}

const BLOCK_REQUEST_COLUMNS = [
  "policy",
  "payload",
  "fingerprint",
  "consumedAt",
] as const;

/**
 * `options.approvals`: `"table"` (the default) keeps decisions on
 * `ai_tool_approvals` and, with the approvals block installed, mirrors each
 * waiting call there for its inbox. `"block"` files each call as an approval
 * request whose decision `ai_tool_approvals` follows, under the tenant's
 * approval rules, and consumes it once against the tool input's fingerprint.
 */
export function toolApprovalsBlock(
  ctx: BlockSqlContext,
): ToolApprovalsBlock | undefined {
  const at = "blocks.ai-chat.options";
  const mode: unknown = ctx.option("approvals") ?? "table";

  if (mode !== "table" && mode !== "block") {
    throw new TypeError(`${at}.approvals must be "table" or "block"`);
  }

  if (mode === "table") {
    return undefined;
  }

  if (!ctx.installed("approvals") || ctx.of("approvals").mode === "custom") {
    throw new TypeError(
      `${at}.approvals: "block" needs the approvals block installed in managed mode`,
    );
  }

  const approvals = ctx.of("approvals");

  for (const column of BLOCK_REQUEST_COLUMNS) {
    if (!approvals.has("requests", column)) {
      throw new TypeError(
        `${at}.approvals: "block" needs the ${column} column on the approval requests table`,
      );
    }
  }

  if (!tenantPoliciesOn(approvals)) {
    throw new TypeError(
      `${at}.approvals: "block" needs blocks.approvals.options.tenantPolicies, since tool policies become approval rules`,
    );
  }

  if (!ctx.has("approvals", "request") || !ctx.has("approvals", "consumedAt")) {
    throw new TypeError(
      `${at}.approvals: "block" needs the request and consumedAt columns of ai_tool_approvals`,
    );
  }

  const subject = ctx.text("approvalSubject", AI_TOOL_SUBJECT);

  if (!SUBJECT_TYPE_PATTERN.test(subject)) {
    throw new TypeError(
      `${at}.approvalSubject must be lowercase letters, digits, hyphens and underscores`,
    );
  }

  return { approvals, subject };
}

/**
 * The hex SHA-256 a tool call's approval is consumed against: of the tool's
 * name and its input as canonical jsonb text, so the same input in another key
 * order or spacing has the same fingerprint.
 */
function toolInputFingerprint(tool: string, input: string): string {
  return `encode(sha256(convert_to(jsonb_build_object('tool', ${tool}, 'input', coalesce(${input}, 'null'::jsonb))::text, 'utf8')), 'hex')`;
}

/** `jsonb_build_object` of an approval row, with stable keys. */
export function approvalJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "approvals", row, [
    ["approval_id", "id"],
    ["chat_id", "chat"],
    ["run_id", "run"],
    ["message_id", "message"],
    ["tool", "tool"],
    ["tool_call_id", "toolCall"],
    ["input", "input"],
    ["decision", "decision"],
    ["reason", "reason"],
    ["signature", "signature"],
    ["decided_by", "decidedBy"],
    ["decided_at", "decidedAt"],
    ["request_id", "request"],
    ["consumed_at", "consumedAt"],
    ["created_at", "createdAt"],
  ]);
}

/**
 * The statements of `record_ai_tool_approval` that file a waiting call on the
 * approvals block: under the tenant's approval rules for the tool (subject type
 * `options.approvalSubject`, action the tool's name), else a confirmation by
 * the chat's owner, with the tool input's fingerprint.
 */
export function blockFiling(
  ctx: BlockSqlContext,
  names: AiChatNames,
  block: ToolApprovalsBlock,
): string {
  const a = names.c.approvals;
  const ch = names.c.chats;
  const { approvals, subject } = block;
  const r = (column: string): string => approvals.col("requests", column);
  const input = columnOr(ctx, "approvals", "v_row", "input");

  return `
  if v_row.${a.decision} is null and v_row.${a.request} is null then
    v_payload := jsonb_build_object('chatId', v_chat.${ch.id}, 'tool', v_row.${a.tool}, 'toolCallId', v_row.${a.toolCall}, 'runId', v_row.${a.run}, 'input', ${input});
    v_policy := ${approvals.fn("approval_effective_policy")}(v_chat.${ch.tenant}, ${sqlString(subject)}, v_row.${a.tool}, v_payload);
    if v_policy is null or not (coalesce(v_policy ->> 'mode', 'authorize') = 'confirm' or jsonb_array_length(coalesce(v_policy -> 'steps', '[]'::jsonb)) > 0) then
      v_policy := '{"steps": [], "mode": "confirm", "selfApproval": true, "expiresIn": null, "run": null}'::jsonb;
    end if;
    v_request := ${approvals.fn("open_approval")}(v_chat.${ch.tenant}, ${sqlString(subject)}, v_row.${a.id}, v_row.${a.tool}, v_policy, null, v_payload, v_chat.${ch.owner});
    update ${approvals.table("requests")} x set ${r("fingerprint")} = ${toolInputFingerprint(`v_row.${a.tool}`, input)}
    where x.${r("id")} = (v_request ->> 'id')::uuid;
    update ${names.t.approvals} x set ${a.request} = (v_request ->> 'id')::uuid
    where x.${a.id} = v_row.${a.id}
    returning * into v_row;
  end if;`;
}

/**
 * The statements of `set_ai_tool_policy` that keep the tenant's approval rule
 * for the tool in step: `ask` adds a rule (a confirmation by the requester,
 * which an approvals manager can tighten) when there is none, any other policy
 * deletes the tool's rules. Both go through the approvals block, so the caller
 * also needs its manage permission.
 */
export function ruleSync(block: ToolApprovalsBlock): string {
  const { approvals, subject } = block;
  const p = (column: string): string => approvals.col("policies", column);
  const rules = approvals.table("policies");

  return `  if set_ai_tool_policy.policy = 'ask' then
    if not exists (
      select 1 from ${rules} x
      where x.${p("tenant")} = set_ai_tool_policy.tenant and x.${p("subjectType")} = ${sqlString(subject)} and x.${p("action")} = set_ai_tool_policy.tool
    ) then
      perform ${approvals.fn("upsert_approval_policy")}(set_ai_tool_policy.tenant, jsonb_build_object(
        'subjectType', ${sqlString(subject)}, 'action', set_ai_tool_policy.tool, 'name', 'AI tool ' || set_ai_tool_policy.tool,
        'mode', 'confirm', 'steps', '[]'::jsonb));
    end if;
  else
    for v_rule in
      select x.${p("id")} from ${rules} x
      where x.${p("tenant")} = set_ai_tool_policy.tenant and x.${p("subjectType")} = ${sqlString(subject)} and x.${p("action")} = set_ai_tool_policy.tool
    loop
      perform ${approvals.fn("delete_approval_policy")}(v_rule);
    end loop;
  end if;
  if set_ai_tool_policy.policy is not null and set_ai_tool_policy.policy not in ('auto', 'ask', 'deny') then
    ${raise("A tool policy is auto, ask or deny, not %", "22023", "AI_CHAT_INVALID", "set_ai_tool_policy.policy")}
  end if;`;
}

/** The tools a tenant's enabled approval rules ask about, as { tool: "ask" }. */
export function askRules(block: ToolApprovalsBlock, tenant: string): string {
  const { approvals, subject } = block;
  const p = (column: string): string => approvals.col("policies", column);

  return `(
    select coalesce(jsonb_object_agg(x.${p("action")}, 'ask'), '{}'::jsonb)
    from (
      select distinct r.${p("action")} from ${approvals.table("policies")} r
      where r.${p("tenant")} = ${tenant} and r.${p("subjectType")} = ${sqlString(subject)} and r.${p("enabled")}
    ) x
  )`;
}

/**
 * `consume_ai_tool_approval`: uses an approved call once against the
 * fingerprint of the input the tool runs with, and with `block` the approval
 * request too.
 */
export function consumeToolApproval(
  ctx: BlockSqlContext,
  names: AiChatNames,
  block: ToolApprovalsBlock | undefined,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const a = names.c.approvals;

  const fingerprint = (row: string, input: string): string =>
    toolInputFingerprint(`${row}.${a.tool}`, input);

  const storedInput = columnOr(ctx, "approvals", "v_row", "input");

  const serviceOnly = raise(
    "Only the server records this",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  return `-- Uses an approved tool call once, right before the tool runs (the service
-- role only). input is the input the tool is about to run with: its
-- fingerprint must match the approved one, so an approval never covers a call
-- whose input changed.${block === undefined ? "" : " The approval request is consumed with it."}
create or replace function ${fn("consume_ai_tool_approval")}(approval_id text, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t.approvals};
  v_fingerprint text;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;${
    ctx.has("approvals", "consumedAt") && ctx.has("approvals", "input")
      ? `
  ${loadRecordUnguarded(`select * into v_row from ${t.approvals} x where x.${a.id} = consume_ai_tool_approval.approval_id for update;`, raise("No approval %", "P0002", "AI_APPROVAL_NOT_FOUND", "consume_ai_tool_approval.approval_id"), "service caller")}
  if ${asText(ctx, "approvals", `v_row.${a.decision}`)} is distinct from 'approved' then
    ${raise("Approval % is not approved", "22023", "AI_APPROVAL_NOT_APPROVED", `v_row.${a.id}`)}
  end if;
  if v_row.${a.consumedAt} is not null then
    ${conflict("AI_APPROVAL_CONSUMED", "This approval was already used")}
  end if;
  v_fingerprint := ${fingerprint("v_row", "consume_ai_tool_approval.input")};
  if v_fingerprint is distinct from ${fingerprint("v_row", storedInput)} then
    ${raise("The tool input changed after it was approved; ask for approval again", "22023", "AI_APPROVAL_INPUT_CHANGED")}
  end if;${
    block === undefined
      ? ""
      : `
  if v_row.${a.request} is not null then
    perform ${block.approvals.fn("consume_approval")}(v_row.${a.request}, v_fingerprint);
  end if;`
  }
  update ${t.approvals} x set ${a.consumedAt} = now() where x.${a.id} = v_row.${a.id}
  returning * into v_row;
  return ${approvalJson(ctx, "v_row")};`
      : `
  ${raise("This approvals table has no consumed_at or input column", "22023", "AI_APPROVAL_CONSUME_UNSUPPORTED")}`
  }
end;
$$;
${serviceGrant(`${fn("consume_ai_tool_approval")}(text, jsonb)`)}`;
}

import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { ApprovalSqlKit } from "./approvals-steps.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  conflict,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  sha256HexSql,
  userGrant,
} from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/** The default lifetime of an approval link. */
const DEFAULT_EXPIRES_IN = "3 days";

/**
 * Where the confirm step asks for a recent sign-in or MFA: one entry per
 * `<subject type>.<action>` kind. `blocks.approvals.options.emailLinks`.
 */
export interface ApprovalLinkStepUp {
  /** The `payload` key that holds the amount, such as `amount`. */
  readonly amountKey: string;
  /** Amounts at or above this need the step-up. A missing amount needs it too. */
  readonly threshold: number;
  /**
   * How recent the sign-in has to be, as a Postgres interval. Default `10
   * minutes`.
   */
  readonly within?: string;
  /**
   * Also needs a second factor (`aal2`, or `mfa_satisfied()` with the mfa
   * block).
   */
  readonly mfa?: boolean;
}

/** `blocks.approvals.options.emailLinks`. */
export interface ApprovalLinkOptions {
  /** How long a link works, as a Postgres interval. Default `3 days`. */
  readonly expiresIn?: string;
  /** Step-up rules by `<subject type>.<action>`. */
  readonly stepUp?: Readonly<Record<string, ApprovalLinkStepUp>>;
}

/** The `approval_links` table: one row per link sent. */
export const LINK_TABLES = {
  links: {
    name: "approval_links",
    app: { writes: false },
    lifecycle: {
      tenant: "tenant",
      user: "approver",
      export: false,
      omit: ["tokenHash"],
    },
    columns: {
      id: "id",
      request: "request_id",
      tenant: "tenant_id",
      approver: "approver",
      decision: "decision",
      tokenHash: "token_hash",
      version: "version",
      expiresAt: "expires_at",
      usedAt: "used_at",
      createdAt: "created_at",
    },
  },
} as const;

/** The link functions the module exposes. */
export function approvalLinksContract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "issue_approval_link",
      args: ["uuid", "uuid", "text", "text"],
      returns: "jsonb",
    },
    { name: "open_approval_link", args: ["text"], returns: "jsonb" },
    { name: "confirm_approval_link", args: ["text", "text"], returns: "jsonb" },
  ];
}

/**
 * Reads and validates `options.emailLinks`; throws a `TypeError` on a bad
 * value.
 */
function approvalLinkOptions(ctx: BlockSqlContext): {
  readonly expiresIn: string;
  readonly stepUp: Readonly<Record<string, ApprovalLinkStepUp>>;
} {
  // SAFETY: validated below, field by field.
  const raw = ctx.option("emailLinks") as
    | ApprovalLinkOptions
    | undefined
    | null;

  const where = "blocks.approvals.options.emailLinks";
  const interval = /^\d+ (seconds?|minutes?|hours?|days?)$/u;

  if (raw === undefined || raw === null) {
    return { expiresIn: DEFAULT_EXPIRES_IN, stepUp: {} };
  }

  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new TypeError(`${where} must be an object`);
  }

  const expiresIn = raw.expiresIn ?? DEFAULT_EXPIRES_IN;

  if (!interval.test(expiresIn)) {
    throw new TypeError(`${where}.expiresIn must look like "3 days"`);
  }

  const stepUp = raw.stepUp ?? {};

  for (const [kind, rule] of Object.entries(stepUp)) {
    if (!/^[a-z0-9_]+\.[a-z0-9_.]+$/u.test(kind)) {
      throw new TypeError(
        `${where}.stepUp.${kind}: the key is "<subject type>.<action>"`,
      );
    }

    if (
      typeof rule.amountKey !== "string" ||
      !/^[A-Za-z0-9_]+$/u.test(rule.amountKey) ||
      typeof rule.threshold !== "number" ||
      !Number.isFinite(rule.threshold) ||
      rule.threshold < 0
    ) {
      throw new TypeError(
        `${where}.stepUp.${kind} needs an amountKey and a threshold of 0 or more`,
      );
    }

    if (rule.within !== undefined && !interval.test(rule.within)) {
      throw new TypeError(
        `${where}.stepUp.${kind}.within must look like "10 minutes"`,
      );
    }
  }

  return { expiresIn, stepUp };
}

/** The `approval_links` table. Nobody reads it: the functions do. */
export function linksTableSql(
  ctx: BlockSqlContext,
  k: ApprovalSqlKit,
  tenantless: boolean,
): string {
  const links = ctx.table("links");
  const l = (column: string): string => ctx.col("links", column);

  return `create table if not exists ${links} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("request")} uuid not null references ${k.requests} (${k.c("id")}) on delete cascade,
  ${l("tenant")} ${ctx.idType}${tenantless ? "" : " not null"},
  ${l("approver")} uuid not null,
  ${l("decision")} text not null check (${l("decision")} in ('approved', 'rejected')),
  ${l("tokenHash")} text not null unique check (${l("tokenHash")} ~ '^[0-9a-f]{64}$'),
  ${l("version")} text not null,
  ${l("expiresAt")} timestamptz not null,
  ${l("usedAt")} timestamptz,
  ${l("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${ctx.tableName("links").name}_request_idx`)} on ${links} (${l("request")}, ${l("approver")});
${lockModuleTable(ctx, "links")}
`;
}

/**
 * Issue_approval_link, open_approval_link and confirm_approval_link: a link in
 * an email that opens one request for one approver, never decides by itself.
 */
export function linksSql(ctx: BlockSqlContext, k: ApprovalSqlKit): string {
  const { requests, decisions, c, d, has, fn, stepOf, json } = k;
  const { notFound } = k;
  const links = ctx.table("links");
  const l = (column: string): string => ctx.col("links", column);
  const options = approvalLinkOptions(ctx);

  // What the request looks like when the link is sent. A change to any part
  // of it, a decision included, makes the link stale.
  const version = (row: string): string =>
    sha256HexSql(
      `convert_to(jsonb_build_object('status', ${row}.${c("status")}::text, 'step', ${stepOf(row)}, 'policy', ${has("policy") ? `${row}.${c("policy")}` : "null::jsonb"}, 'reason', ${has("reason") ? `${row}.${c("reason")}` : "null::text"}, 'payload', ${has("payload") ? `${row}.${c("payload")}` : "null::jsonb"}, 'expiresAt', ${has("expiresAt") ? `${row}.${c("expiresAt")}` : "null::timestamptz"}, 'fingerprint', ${has("fingerprint") ? `${row}.${c("fingerprint")}` : "null::text"}, 'decisions', (select count(*) from ${decisions} x where x.${d("request")} = ${row}.${c("id")}))::text, 'utf8')`,
    );

  const rules = Object.entries(options.stepUp);

  const stepUpCase = (
    pick: (rule: ApprovalLinkStepUp) => string,
    otherwise: string,
  ): string =>
    rules.length === 0
      ? otherwise
      : `(case v_req.${c("subjectType")} || '.' || v_req.${c("action")} ${rules
          .map(([kind, rule]) => `when ${sqlString(kind)} then ${pick(rule)}`)
          .join(" ")} else ${otherwise} end)`;

  const amount = (rule: ApprovalLinkStepUp): string =>
    has("payload")
      ? `v_req.${c("payload")} ->> ${sqlString(rule.amountKey)}`
      : "null::text";

  // Whether the request's amount is at or above its kind's threshold. An
  // amount that is missing or not a number asks for the step-up too.
  const needsStepUp = stepUpCase(
    (rule) =>
      `(case when ${amount(rule)} ~ '^-?[0-9]+(\\.[0-9]+)?$' then (${amount(rule)})::numeric >= ${rule.threshold} else true end)`,
    "false",
  );

  const within = stepUpCase(
    (rule) => `interval ${sqlString(rule.within ?? "10 minutes")}`,
    "interval '10 minutes'",
  );

  const wantsMfa = stepUpCase(
    (rule) => (rule.mfa === true ? "true" : "false"),
    "false",
  );

  const mfaOk = ctx.installed("mfa")
    ? "better_supabase.mfa_satisfied()"
    : "coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'";

  // When the caller last signed in: the newest amr timestamp of the access
  // token, else when the token was issued.
  const signedInAt = `coalesce(
    (select to_timestamp(max((a.entry ->> 'timestamp')::double precision))
       from jsonb_array_elements(case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end) a(entry)
       where a.entry ->> 'timestamp' ~ '^[0-9]+$'),
    to_timestamp(nullif(auth.jwt() ->> 'iat', '')::double precision))`;

  // The link a token names, locked when `lock`, checked for who may use it.
  const load = (lock: boolean, name: string): string => `
  if auth.uid() is null then
    ${fail("APPROVAL_LINK_SIGNIN_REQUIRED", "sign in to open this approval link", "28000")}
  end if;
  select * into v_link from ${links} x
    where x.${l("tokenHash")} = ${sha256HexSql(`convert_to(${name}.token, 'utf8')`)}${lock ? " for update" : ""};
  if not found then
    ${fail("APPROVAL_LINK_NOT_FOUND", "this approval link is not valid", "P0002")}
  end if;
  if v_link.${l("approver")} is distinct from auth.uid() then
    ${fail("APPROVAL_LINK_FORBIDDEN", "this approval link was sent to someone else")}
  end if;
  if v_link.${l("usedAt")} is not null then
    ${conflict("APPROVAL_LINK_USED", "this approval link was already used")}
  end if;
  if v_link.${l("expiresAt")} <= now() then
    ${fail("APPROVAL_LINK_EXPIRED", "this approval link has expired", "22023")}
  end if;
  select * into v_req from ${requests} r where r.${c("id")} = v_link.${l("request")}${lock ? " for update" : ""};
  if not found then
    ${notFound}
  end if;
  if v_req.${c("status")} <> 'pending' or v_link.${l("version")} <> ${version("v_req")} then
    ${conflict("APPROVAL_LINK_STALE", "this approval request changed after the link was sent")}
  end if;`;

  const stepUpState = `jsonb_build_object('required', ${needsStepUp}, 'mfa', ${wantsMfa}, 'within', (${within})::text)`;

  const stepUpGuard = `
  if ${needsStepUp} then
    if ${signedInAt} is null or ${signedInAt} < now() - ${within} then
      ${fail("APPROVAL_STEP_UP_REQUIRED", "sign in again to confirm this approval", "28000")}
    end if;
    if ${wantsMfa} and not ${mfaOk} then
      ${fail("APPROVAL_STEP_UP_REQUIRED", "confirm with your second factor to finish this approval", "28000")}
    end if;
  end if;`;

  return `-- Issues a link for one approver on one pending request, for the service role
-- (the app's email job). The token is returned once; only its sha256 is kept,
-- bound to the approver, the request and the request as it is now. The link
-- opens the request in a signed-in session and proposes the decision; it
-- decides nothing. decision is approved or rejected, expires_in an interval
-- such as '3 days' (default ${DEFAULT_EXPIRES_IN}).
create or replace function ${fn("issue_approval_link")}(request_id uuid, approver uuid, decision text default 'approved', expires_in text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_req ${requests}%rowtype;
  v_token text := encode(extensions.gen_random_bytes(24), 'hex');
  v_expires timestamptz;
  v_id uuid;
begin
  if not ${SERVICE_CALLER} then
    ${fail("APPROVAL_FORBIDDEN", "only the service role issues approval links")}
  end if;
  if issue_approval_link.approver is null or issue_approval_link.decision not in ('approved', 'rejected') then
    ${fail("APPROVAL_LINK_INVALID", "a link needs an approver and a decision of approved or rejected", "22023")}
  end if;
  if issue_approval_link.expires_in is not null and issue_approval_link.expires_in !~ '^[0-9]+ (seconds?|minutes?|hours?|days?)$' then
    ${fail("APPROVAL_LINK_INVALID", "expires_in looks like 3 days", "22023")}
  end if;
  select * into v_req from ${requests} r where r.${c("id")} = issue_approval_link.request_id for update;
  if not found then
    ${notFound}
  end if;
  if v_req.${c("status")} <> 'pending' then
    ${fail("APPROVAL_CLOSED", "this request is no longer pending", "22023")}
  end if;
  if exists (select 1 from ${ctx.table("items")} x where x.${ctx.col("items", "request")} = v_req.${c("id")}) then
    ${fail("APPROVAL_LINK_INVALID", "a request with items is decided in the app, not from a link", "22023")}
  end if;
  v_expires := now() + coalesce(issue_approval_link.expires_in, ${sqlString(options.expiresIn)})::interval${
    has("expiresAt")
      ? `;
  if v_req.${c("expiresAt")} is not null then
    v_expires := least(v_expires, v_req.${c("expiresAt")});
  end if`
      : ""
  };
  insert into ${links} (${l("request")}, ${l("tenant")}, ${l("approver")}, ${l("decision")}, ${l("tokenHash")}, ${l("version")}, ${l("expiresAt")})
  values (v_req.${c("id")}, v_req.${c("tenant")}, issue_approval_link.approver, issue_approval_link.decision, ${sha256HexSql("convert_to(v_token, 'utf8')")}, ${version("v_req")}, v_expires)
  returning ${l("id")} into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token, 'requestId', v_req.${c("id")}, 'decision', issue_approval_link.decision, 'expiresAt', v_expires);
end;
$$;
${serviceGrant(`${fn("issue_approval_link")}(uuid, uuid, text, text)`)}

-- Resolves a link for the signed-in caller without using it: the request, the
-- decision the link proposes and whether the confirm step needs a recent
-- sign-in or a second factor. It is refused for any user but the approver the
-- link was issued to, once the link was used or expired, and when the request
-- changed after the link was sent.
create or replace function ${fn("open_approval_link")}(token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_link ${links}%rowtype;
  v_req ${requests}%rowtype;
begin${load(false, "open_approval_link")}
  return jsonb_build_object('request', ${json("v_req")}, 'decision', v_link.${l("decision")}, 'expiresAt', v_link.${l("expiresAt")}, 'stepUp', ${stepUpState});
end;
$$;
${userGrant(`${fn("open_approval_link")}(text)`)}

-- Confirms a link: the one place a link decides, and only for its approver
-- in a signed-in session. It uses the link once, then decides through
-- decide_approval, so the approver check, the steps and the events are the
-- same as in the app. Above the step-up threshold of the request's kind the
-- caller must have signed in recently (and passed MFA when the kind asks).
create or replace function ${fn("confirm_approval_link")}(token text, comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_link ${links}%rowtype;
  v_req ${requests}%rowtype;
begin${load(true, "confirm_approval_link")}${stepUpGuard}
  update ${links} x set ${l("usedAt")} = now() where x.${l("id")} = v_link.${l("id")};
  return ${fn("decide_approval")}(v_req.${c("id")}, v_link.${l("decision")}, confirm_approval_link.comment, null);
end;
$$;
${userGrant(`${fn("confirm_approval_link")}(text, text)`)}
`;
}

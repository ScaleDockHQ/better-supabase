import type { BlockSqlContext } from "../context.ts";
import type { ProofKit } from "./signatures-proof.ts";

import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";

/** How many qualifications one request can require. */
const MAX_REQUIRED = 20;

/**
 * The qualifications block's context when `options.qualifications` lets a
 * request require qualifications of its signers, or `undefined` when it is
 * off.
 */
export function signerQualifications(
  ctx: BlockSqlContext,
): BlockSqlContext | undefined {
  if (!ctx.flag("qualifications", false)) {
    return undefined;
  }

  if (!ctx.installed("qualifications")) {
    throw new TypeError(
      "blocks.signatures.options.qualifications needs the qualifications block",
    );
  }

  if (!ctx.has("requests", "requiredQualifications")) {
    throw new TypeError(
      "blocks.signatures.options.qualifications needs the requests table's requiredQualifications column",
    );
  }

  return ctx.of("qualifications");
}

/** The request column that holds the required qualification type keys. */
export function qualificationColumn(ctx: BlockSqlContext): string {
  return signerQualifications(ctx) === undefined
    ? ""
    : `-- The qualification type keys every signer must hold on the day they sign.
alter table ${ctx.table("requests")} add column if not exists ${ctx.col("requests", "requiredQualifications")} text[];
`;
}

/**
 * The plpgsql step of `sign_signature` that refuses a signer (`v_me`) without a
 * required qualification on the day they sign (`v_at`).
 */
export function qualifiedSigner(
  ctx: BlockSqlContext,
  r: (column: string) => string,
): string {
  const qualifications = signerQualifications(ctx);

  return qualifications === undefined
    ? ""
    : `
  if exists (
    select 1 from unnest(v_req.${r("requiredQualifications")}) k
    where not coalesce(${qualifications.fn("qualified_holders")}(v_req.${r("tenant")}, k, 'member', v_at::date) ? v_me::text, false)
  ) then
    ${fail("SIGNATURE_UNQUALIFIED", "you don't hold a qualification this signature requires")}
  end if;`;
}

/** `require_signature_qualifications`. */
export function qualificationFunctions(kit: ProofKit): string {
  const { ctx, requests, r, fn } = kit;
  const qualifications = signerQualifications(ctx);

  if (qualifications === undefined) {
    return "";
  }

  const signed = ctx.table("signatures");
  const t = (column: string): string => qualifications.col("types", column);
  const keys = "require_signature_qualifications.type_keys";

  return `
-- Requires qualifications (qualification type keys) of every signer of a
-- pending request nobody signed yet. sign_signature checks them on the day of
-- the signature. The requester, a manager or the service role may ask.
create or replace function ${fn("require_signature_qualifications")}(request_id uuid, type_keys text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  select * into v_req from ${requests} x where x.${r("id")} = require_signature_qualifications.request_id for update;
  if not found or not ${kit.seenRequest("v_req")} then
    ${kit.notFound}
  end if;
  if not (${SERVICE_CALLER} or coalesce(v_req.${r("requestedBy")} = auth.uid(), false) or ${ctx.can("tenant", `v_req.${r("tenant")}`, kit.manage)}) then
    ${kit.forbidden("not allowed to require qualifications on this request")}
  end if;
  if v_req.${r("status")} <> 'pending' or exists (select 1 from ${signed} g where g.${ctx.col("signatures", "request")} = v_req.${r("id")}) then
    ${fail("SIGNATURE_REQUEST_CLOSED", "qualifications can be required only of a pending request nobody signed yet", "22023")}
  end if;
  if coalesce(cardinality(${keys}), 0) not between 1 and ${String(MAX_REQUIRED)} or exists (
    select 1 from unnest(${keys}) k
    where not exists (
      select 1 from ${qualifications.table("types")} o
      where o.${t("tenant")} = v_req.${r("tenant")} and o.${t("key")} = k and o.${t("archivedAt")} is null
    )
  ) then
    ${fail("SIGNATURE_QUALIFICATION_INVALID", `name between 1 and ${String(MAX_REQUIRED)} qualification type keys of this organization`, "22023")}
  end if;
  update ${requests} x set ${r("requiredQualifications")} = array(select distinct k from unnest(${keys}) k order by k)
    where x.${r("id")} = v_req.${r("id")}
    returning * into v_req;
  return ${kit.requestJson("v_req")};
end;
$$;
${userGrant(`${fn("require_signature_qualifications")}(uuid, text[])`)}
`;
}

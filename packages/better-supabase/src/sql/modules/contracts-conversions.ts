import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { documentType } from "../document-type.ts";
import { flowLink, flowStore } from "../links.ts";
import { SERVICE_CALLER, fail, userGrant } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { quoteParty, quotePartyType } from "./quotes-kit.ts";

/** The quotes a contract can be made from, with `document-links` installed. */
function quotesOf(ctx: BlockSqlContext): BlockSqlContext | undefined {
  if (flowStore(ctx) === undefined || !ctx.installed("quotes")) {
    return undefined;
  }

  const quotes = ctx.of("quotes");

  return quotes.mode === "custom" ? undefined : quotes;
}

/** The contract entry of `contract_from_quote`, when it renders. */
export function contractConversions(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return quotesOf(ctx) === undefined
    ? []
    : [
        {
          name: "contract_from_quote",
          args: ["uuid", "jsonb"],
          returns: "jsonb",
        },
      ];
}

/** `contract_from_quote`: the draft contract of an accepted quote, made once. */
export function contractConversionsSql(ctx: BlockSqlContext): string {
  const quotes = quotesOf(ctx);
  const store = flowStore(ctx);

  if (quotes === undefined || store === undefined) {
    return "";
  }

  const c = (column: string): string => ctx.col("contracts", column);
  const q = (column: string): string => quotes.col("quotes", column);
  const l = (column: string): string => store.col("links", column);
  const name = "contract_from_quote";

  const can = (permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", `v_quote.${q("tenant")}`, permission)})`;

  const party = (["company", "contact"] as const).filter(
    (each) => quoteParty(quotes, each) !== undefined,
  );

  const counterparty =
    party.length === 0
      ? []
      : [
          `'counterpartyType', coalesce(${party.map((each) => quotePartyType(quotes, each, "v_quote.")).join(", ")})`,
          `'counterpartyId', coalesce(${party.map((each) => `v_quote.${q(`${each}Id`)}::text`).join(", ")})`,
        ];

  const defaults = [
    `'title', v_quote.${q("title")}`,
    ...(ctx.has("contracts", "counterpartyType") &&
    ctx.has("contracts", "counterpartyId")
      ? counterparty
      : []),
    ...(ctx.has("contracts", "value") && ctx.has("contracts", "currency")
      ? [
          `'value', v_quote.${q("total")}::text`,
          `'currency', v_quote.${q("currency")}`,
        ]
      : []),
  ].join(", ");

  const contractType = sqlString(documentType(ctx, "contracts", "contract"));
  const quoteType = sqlString(documentType(quotes, "quotes", "quote"));

  return `
-- The draft contract of an accepted quote: its title, counterparty and total.
-- attrs overrides any of them and takes the rest of create_contract's keys.
-- Calling it again returns the contract that exists, unless it was
-- terminated. Needs the contracts write and the quotes read permission.
create or replace function ${ctx.fn(name)}(quote uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quote ${quotes.table("quotes")};
  v_contract jsonb;
  v_id text;
begin
  select * into v_quote from ${quotes.table("quotes")} x where x.${q("id")} = ${name}.quote for update;
  if not found or not ${can(quotes.permission("read", moduleOperations("quotes").read))} or not ${can(ctx.permission("write", moduleOperations("contracts").write))} then
    ${fail("CONTRACT_ORIGIN_NOT_FOUND", "no such quote you can make a contract from", "P0002")}
  end if;
  if ${quotes.is("quotes", "status", `v_quote.${q("status")}`, ["accepted"], true)} then
    ${fail("CONTRACT_QUOTE_NOT_ACCEPTED", "only an accepted quote becomes a contract", "55000")}
  end if;
  select y.${l("targetId")} into v_id
  from ${store.table("links")} y
  join ${ctx.table("contracts")} x on x.${c("id")} = ${tryColumnType(ctx.table("contracts"), ctx.colName("contracts", "id"), `y.${l("targetId")}`)}
  where y.${l("tenant")} = v_quote.${q("tenant")} and y.${l("sourceType")} = ${quoteType} and y.${l("sourceId")} = v_quote.${q("id")}::text
    and y.${l("targetType")} = ${contractType} and y.${l("releasedAt")} is null and x.${c("status")} <> 'terminated'
  limit 1;
  if v_id is not null then
    return ${ctx.fn("get_contract")}(v_id::uuid);
  end if;
  v_contract := ${ctx.fn("create_contract")}(v_quote.${q("tenant")}, jsonb_strip_nulls(jsonb_build_object(${defaults})) || coalesce(${name}.attrs, '{}'::jsonb));
  ${flowLink(ctx, {
    tenant: `v_quote.${q("tenant")}`,
    from: { type: quoteType, id: `v_quote.${q("id")}::text` },
    to: { type: contractType, id: "v_contract ->> 'id'" },
    kind: "copy",
    amount: `v_quote.${q("total")}`,
  })}
  return v_contract;
end;
$$;
${userGrant(`${ctx.fn(name)}(uuid, jsonb)`)}
`;
}

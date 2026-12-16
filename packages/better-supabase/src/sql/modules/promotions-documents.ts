import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import { ensureCheck, fail, userGrant } from "../shared.ts";
import { amountOf, columns } from "./orders-shared.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { quoteOpenStatuses } from "./quotes-status.ts";

/** The line-items documents a promotion or a document discount applies to. */
export const DOCUMENT_TYPES = ["quote", "invoice"] as const;

export type DocumentType = (typeof DOCUMENT_TYPES)[number];

/** The block, record table and line setter of each document type. */
const SOURCES: Readonly<
  Record<
    DocumentType,
    {
      readonly block: "quotes" | "invoices";
      readonly table: string;
      readonly setter: string;
    }
  >
> = {
  quote: { block: "quotes", table: "quotes", setter: "set_quote_lines" },
  invoice: {
    block: "invoices",
    table: "invoices",
    setter: "set_invoice_lines",
  },
};

/** Document discounts one document holds at most. */
const MAX_DOCUMENT_DISCOUNTS = 20;

/** The record columns a document needs for its discounts. */
const DOCUMENT_COLUMNS = [
  "tenant",
  "currency",
  "status",
  "subtotal",
  "discountTotal",
] as const;

const isDocumentType = (type: string): type is DocumentType =>
  DOCUMENT_TYPES.some((each) => each === type);

/**
 * `blocks.promotions.options.documents`: the document types that take document
 * discounts. Unset, none does. Each type needs its block installed and managed,
 * with totals the block keeps.
 */
export function documentTypes(ctx: BlockSqlContext): readonly DocumentType[] {
  if (ctx.mode === "custom") {
    return [];
  }

  return [...new Set(ctx.list("documents", []))].map((type) => {
    const where = `blocks.${ctx.instance}.options.documents`;

    if (!isDocumentType(type)) {
      throw new TypeError(
        `${where}: "${type}" is not a document type; use ${DOCUMENT_TYPES.join(" or ")}`,
      );
    }

    const source = SOURCES[type];

    if (!ctx.installed(source.block)) {
      throw new TypeError(
        `${where}: "${type}" needs the ${source.block} block`,
      );
    }

    const document = ctx.of(source.block);

    if (
      document.mode === "custom" ||
      document.text("totals", "block") === "app"
    ) {
      throw new TypeError(
        `${where}: "${type}" needs the ${source.block} block to keep its totals (managed, options.totals "block")`,
      );
    }

    const missing = DOCUMENT_COLUMNS.filter(
      (column) => !document.has(source.table, column),
    );

    if (missing.length > 0) {
      throw new TypeError(
        `${where}: "${type}" needs the ${source.table} columns ${missing.join(", ")}`,
      );
    }

    return type;
  });
}

/**
 * The `documentDiscounts` of `lineItemsSql` for document `type`, from the
 * module that renders it: `undefined` unless the promotions block attaches to
 * the type.
 */
function documentDiscountsOf(
  ctx: BlockSqlContext,
  type: DocumentType,
): ((parent: string) => string) | undefined {
  if (!ctx.installed("promotions")) {
    return undefined;
  }

  const promotions = ctx.of("promotions");

  if (!documentTypes(promotions).includes(type)) {
    return undefined;
  }

  const d = columns(promotions, "documentDiscounts");

  return (parent) =>
    `select x.${d("kind")} as kind, coalesce(x.${d("discountBps")}, 0) as bps, coalesce(x.${d("amount")}, 0) as amount
    from ${promotions.table("documentDiscounts")} x
    where x.${d("subjectId")} = ${parent} and x.${d("subjectType")} = ${sqlString(type)}
    order by x.${d("sequence")}, x.${d("createdAt")}, x.${d("id")}`;
}

/** `documentDiscountsOf` as a field to spread into `LineItems`. */
export function documentDiscountsField(
  ctx: BlockSqlContext,
  type: DocumentType,
): { readonly documentDiscounts?: (parent: string) => string } {
  const discounts = documentDiscountsOf(ctx, type);

  return discounts === undefined ? {} : { documentDiscounts: discounts };
}

/**
 * The read keys, by document type, of the blocks the promotions block attaches
 * to.
 */
function readKeys(
  ctx: BlockSqlContext,
  types: readonly DocumentType[],
): readonly (readonly [DocumentType, string])[] {
  return types.map((type) => {
    const block = SOURCES[type].block;

    return [
      type,
      ctx.of(block).permission("read", OPERATIONS[`${block}.read`]),
    ] as const;
  });
}

/** The table of document discounts and the redemption columns of a document. */
export function documentTables(ctx: BlockSqlContext, read: string): string {
  const types = documentTypes(ctx);

  if (types.length === 0) {
    return "";
  }

  const t = ctx.table("documentDiscounts");
  const d = columns(ctx, "documentDiscounts");
  const r = columns(ctx, "redemptions");
  const p = columns(ctx, "promotions");
  const k = columns(ctx, "codes");
  const redemptions = ctx.table("redemptions");

  const label = ctx.has("documentDiscounts", "label")
    ? `\n  ${d("label")} text check (length(${d("label")}) between 1 and 200),`
    : "";

  const readers = [
    `${d("tenant")} in (select ${ctx.scope.ids(read)})`,
    ...readKeys(ctx, types).map(
      ([type, key]) =>
        `(${d("subjectType")} = ${sqlString(type)} and ${d("tenant")} in (select ${ctx.scope.ids(key)}))`,
    ),
  ].join("\n  or ");

  // An order's redemption or a document's: the redemptions table names one.
  const target = `(${r("order")} is not null and ${r("documentType")} is null and ${r("documentId")} is null)
    or (${r("order")} is null and ${r("documentType")} is not null and ${r("documentId")} is not null)`;

  const redemptionColumns = ctx.owns("redemptions")
    ? `
alter table ${redemptions} alter column ${r("order")} drop not null;
alter table ${redemptions} add column if not exists ${r("documentType")} text;
alter table ${redemptions} add column if not exists ${r("documentId")} uuid;
${ensureCheck(redemptions, "bsb_promotions_redemption_target", target)}
create unique index if not exists ${ctx.naming.rename("promotion_redemptions_document_key")} on ${redemptions} (${r("documentId")}, ${r("documentType")}, ${r("promotion")});`
    : "";

  return `${redemptionColumns}

-- Discounts on a whole document (a quote or an invoice): a percentage in
-- basis points or a fixed amount, by hand or from a promotion code. They apply
-- in sequence after the document's own discount, before tax.
create table if not exists ${t} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("subjectType")} text not null check (${d("subjectType")} in (${types.map(sqlString).join(", ")})),
  ${d("subjectId")} uuid not null,
  ${d("kind")} text not null check (${d("kind")} in ('percentage', 'fixed')),
  ${d("discountBps")} integer check (${d("discountBps")} > 0 and ${d("discountBps")} <= 10000),
  ${d("currency")} text check (${d("currency")} ~ '^[A-Z]{3}$'),
  ${d("amount")} bigint check (${d("amount")} > 0),${label}
  ${d("promotion")} uuid references ${ctx.table("promotions")} (${p("id")}) on delete no action,
  ${d("code")} uuid references ${ctx.table("codes")} (${k("id")}) on delete set null,
  ${d("sequence")} integer not null check (${d("sequence")} > 0),
  ${d("createdAt")} timestamptz not null default now(),
  check ((${d("kind")} = 'percentage') = (${d("discountBps")} is not null)),
  check ((${d("kind")} = 'fixed') = (${d("amount")} is not null and ${d("currency")} is not null)),
  unique (${d("subjectId")}, ${d("subjectType")}, ${d("promotion")})
);${appUniqueIndex(ctx, "documentDiscounts", ["subjectId", "subjectType", "promotion"])}
create index if not exists ${ctx.naming.rename("document_discounts_tenant_idx")} on ${t} (${d("tenant")}, ${d("subjectType")});
create index if not exists ${ctx.naming.rename("document_discounts_promotion_idx")} on ${t} (${d("promotion")});
create index if not exists ${ctx.naming.rename("document_discounts_code_idx")} on ${t} (${d("code")});
${lockModuleTable(ctx, "documentDiscounts", { read: true })}
${renderPolicy(
  makePolicy({
    table: t,
    name: `${ctx.tableName("documentDiscounts").name}_read`,
    command: "select",
    roles: ["authenticated"],
    using: readers,
  }),
  { target: t },
)}
`;
}

/** What the document functions need of one document type. */
interface DocumentSql {
  readonly type: DocumentType;
  /** PL/pgSQL that selects the document `subject_id` into `v_doc`, locked. */
  readonly load: string;
  /** PL/pgSQL that recounts the document's totals. */
  readonly recount: string;
  /** PL/pgSQL after a change: a quote's working copy has unpublished changes. */
  readonly touched: string;
}

const SERVICE = "coalesce(auth.role(), '') = 'service_role'";

function documentSql(
  ctx: BlockSqlContext,
  type: DocumentType,
  fnName: string,
): DocumentSql {
  const source = SOURCES[type];
  const document = ctx.of(source.block);
  const c = (column: string): string => document.col(source.table, column);
  const keys = OPERATIONS;

  const read = document.permission("read", keys[`${source.block}.read`]);

  // A quote's write key edits its lines; an invoice's update key (or write).
  const write =
    type === "quote"
      ? document.permission("write", keys["quotes.write"])
      : sqlString(
          document.namedKey("update") ??
            document.permissionKey("write", keys["invoices.write"]),
        );

  const open =
    type === "quote"
      ? document.is(
          source.table,
          "status",
          `x.${c("status")}`,
          quoteOpenStatuses(document),
        )
      : document.is(source.table, "status", `x.${c("status")}`, ["draft"]);

  const touched =
    type === "quote" &&
    document.flag("workingCopy", false) &&
    document.has("quotes", "unpublishedChanges")
      ? `
    update ${document.table(source.table)} x set ${c("unpublishedChanges")} = true where x.${c("id")} = ${fnName}.subject_id;`
      : "";

  return {
    type,
    load: `select x.${c("tenant")} as tenant, x.${c("currency")}::text as currency,
      x.${c("subtotal")} as subtotal, x.${c("discountTotal")} as discount_total, ${open} as open,
      (${SERVICE} or ${document.scope.can(`x.${c("tenant")}`, read)}) as readable,
      (${SERVICE} or ${document.scope.can(`x.${c("tenant")}`, write)}) as writable
    into v_doc from ${document.table(source.table)} x where x.${c("id")} = ${fnName}.subject_id for update;`,
    recount: `perform ${document.fn(`${source.setter}_recount`)}(${fnName}.subject_id);`,
    touched,
  };
}

/**
 * PL/pgSQL that loads document `subject_type`/`subject_id` of function `fnName`
 * into `v_doc` and refuses a caller who can't change its discounts, or a
 * document whose lines are locked.
 */
function loadDocument(docs: readonly DocumentSql[], fnName: string): string {
  const branches = docs
    .map(
      (doc, index) =>
        `  ${index === 0 ? "if" : "elsif"} ${fnName}.subject_type = ${sqlString(doc.type)} then
    ${doc.load}`,
    )
    .join("\n");

  return `${branches}
  else
    ${fail("PROMOTIONS_DOCUMENT_TYPE", "subject_type is a document type that blocks.promotions.options.documents names", "22023")}
  end if;
  if not found or not v_doc.readable then
    ${fail("PROMOTIONS_DOCUMENT_NOT_FOUND", "no such document you can read", "P0002")}
  end if;
  if not v_doc.writable then
    ${fail("PROMOTIONS_DOCUMENT_FORBIDDEN", "you may not change the discounts of this document", "42501")}
  end if;
  if not v_doc.open then
    ${fail("PROMOTIONS_DOCUMENT_LOCKED", "the document is locked: only a draft or open document changes its discounts", "55000")}
  end if;`;
}

/** PL/pgSQL that recounts the document and marks a quote's working copy. */
function recountDocument(docs: readonly DocumentSql[], fnName: string): string {
  return `${docs
    .map(
      (doc, index) =>
        `  ${index === 0 ? "if" : "elsif"} ${fnName}.subject_type = ${sqlString(doc.type)} then
    ${doc.recount}${doc.touched}`,
    )
    .join("\n")}
  end if;`;
}

/** Normalizes a typed code: trimmed and upper case. */
const normalized = (code: string): string => `upper(btrim(${code}))`;

/**
 * `set_document_discounts`, `apply_document_promotion`,
 * `remove_document_promotion` and `list_document_discounts`.
 */
export function documentFunctions(ctx: BlockSqlContext): string {
  const types = documentTypes(ctx);

  if (types.length === 0) {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("documentDiscounts");
  const d = columns(ctx, "documentDiscounts");
  const p = columns(ctx, "promotions");
  const k = columns(ctx, "codes");
  const r = columns(ctx, "redemptions");
  const promotions = ctx.table("promotions");
  const codes = ctx.table("codes");
  const redemptions = ctx.table("redemptions");
  const hasLabel = ctx.has("documentDiscounts", "label");

  const docsOf = (name: string): readonly DocumentSql[] =>
    types.map((type) => documentSql(ctx, type, name));

  const labelColumn = hasLabel ? `, ${d("label")}` : "";

  const discountJson = (alias: string): string =>
    `jsonb_build_object('id', ${alias}.${d("id")}, 'kind', ${alias}.${d("kind")}, 'discountBps', ${alias}.${d("discountBps")},
      'amount', ${alias}.${d("amount")}::text, 'currency', ${alias}.${d("currency")}, 'label', ${hasLabel ? `${alias}.${d("label")}` : "null"},
      'promotionId', ${alias}.${d("promotion")}, 'codeId', ${alias}.${d("code")}, 'sequence', ${alias}.${d("sequence")})`;

  const listOf = (type: string, id: string): string =>
    `(select coalesce(jsonb_agg(${discountJson("x")} order by x.${d("sequence")}, x.${d("createdAt")}, x.${d("id")}), '[]'::jsonb)
    from ${t} x where x.${d("subjectId")} = ${id} and x.${d("subjectType")} = ${type})`;

  return `
-- The document's discounts in the order they apply, under the table's read
-- policy: promotions.read, or the document's own read permission.
create or replace function ${fn("list_document_discounts")}(subject_type text, subject_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${listOf("list_document_discounts.subject_type", "list_document_discounts.subject_id")}
$$;
${userGrant(`${fn("list_document_discounts")}(text, uuid)`)}

-- Replaces a document's own discounts, the ones no promotion gave:
-- discounts is a list of { kind (percentage or fixed), discountBps or amount
-- (minor units as text, in the document's currency), label }. They apply
-- first, in list order; the promotions' discounts follow. Only a document
-- whose lines can change takes it, as a caller who may edit the document.
create or replace function ${fn("set_document_discounts")}(subject_type text, subject_id uuid, discounts jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc record;
  v_count integer;
begin
${loadDocument(docsOf("set_document_discounts"), "set_document_discounts")}
  if jsonb_typeof(set_document_discounts.discounts) is distinct from 'array' then
    ${fail("PROMOTIONS_DISCOUNT_INVALID", "discounts is a list", "22023")}
  end if;
  v_count := jsonb_array_length(set_document_discounts.discounts);
  if v_count > ${MAX_DOCUMENT_DISCOUNTS} then
    ${fail("PROMOTIONS_DISCOUNT_INVALID", `a document holds up to ${MAX_DOCUMENT_DISCOUNTS} discounts`, "22023")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(set_document_discounts.discounts) e
    where jsonb_typeof(e) is distinct from 'object'
      or coalesce(e ->> 'kind', '') not in ('percentage', 'fixed')
      or (e ->> 'kind' = 'percentage' and (coalesce(e ->> 'discountBps', '') !~ '^[0-9]{1,5}$'
        or (e ->> 'discountBps')::integer <= 0 or (e ->> 'discountBps')::integer > 10000))
      or (e ->> 'kind' = 'fixed' and coalesce(${amountOf("(e ->> 'amount')")}, 0) <= 0)
      or (e ->> 'kind' = 'fixed' and e ? 'currency' and e ->> 'currency' is distinct from v_doc.currency)
      or (e ->> 'label' is not null and length(e ->> 'label') not between 1 and 200)
  ) then
    ${fail("PROMOTIONS_DISCOUNT_INVALID", "a discount is a percentage of 1 to 10000 basis points or a fixed amount above zero in the document's currency, with a label of up to 200 characters", "22023")}
  end if;
  delete from ${t} x
  where x.${d("subjectId")} = set_document_discounts.subject_id and x.${d("subjectType")} = set_document_discounts.subject_type
    and x.${d("promotion")} is null;
  insert into ${t} (${d("tenant")}, ${d("subjectType")}, ${d("subjectId")}, ${d("kind")}, ${d("discountBps")}, ${d("currency")}, ${d("amount")}${labelColumn}, ${d("sequence")})
  select v_doc.tenant, set_document_discounts.subject_type, set_document_discounts.subject_id, e ->> 'kind',
    case when e ->> 'kind' = 'percentage' then (e ->> 'discountBps')::integer end,
    case when e ->> 'kind' = 'fixed' then v_doc.currency end,
    case when e ->> 'kind' = 'fixed' then ${amountOf("(e ->> 'amount')")} end${hasLabel ? ",\n    nullif(e ->> 'label', '')" : ""}, n::integer
  from jsonb_array_elements(set_document_discounts.discounts) with ordinality as l(e, n);
  update ${t} x set ${d("sequence")} = v_count + o.n
  from (
    select y.${d("id")} as id, row_number() over (order by y.${d("sequence")}, y.${d("createdAt")}, y.${d("id")}) as n
    from ${t} y
    where y.${d("subjectId")} = set_document_discounts.subject_id and y.${d("subjectType")} = set_document_discounts.subject_type
      and y.${d("promotion")} is not null
  ) o
  where x.${d("id")} = o.id;
${recountDocument(docsOf("set_document_discounts"), "set_document_discounts")}
  return ${listOf("set_document_discounts.subject_type", "set_document_discounts.subject_id")};
end;
$$;
${userGrant(`${fn("set_document_discounts")}(text, uuid, jsonb)`)}

-- Applies a promotion code to a document as a discount after the document's
-- other discounts, and redeems it for the document. A document takes an
-- order-wide percentage or fixed promotion that is active, inside its dates,
-- under its usage limits, in the document's currency and at or above its
-- minimum subtotal (the document's subtotal before the promotion); a
-- promotion that isn't stackable never combines with another one. Applying
-- the same promotion again returns its discount and changes nothing.
create or replace function ${fn("apply_document_promotion")}(subject_type text, subject_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc record;
  v_code record;
  v_existing record;
  v_discount uuid;
  v_redemption uuid;
  v_amount bigint;
begin
${loadDocument(docsOf("apply_document_promotion"), "apply_document_promotion")}
  ${loadRecordUnguarded(
    `select k.${k("id")} as id, k.${k("code")} as code, k.${k("promotion")} as promotion,
    k.${k("usageLimit")} as code_limit, k.${k("redemptions")} as code_used
  into v_code
  from ${codes} k join ${promotions} x on x.${p("id")} = k.${k("promotion")}
  where k.${k("tenant")} = v_doc.tenant and k.${k("code")} = ${normalized("apply_document_promotion.code")}
    and x.${p("active")} and (x.${p("startsAt")} is null or x.${p("startsAt")} <= now())
    and (x.${p("endsAt")} is null or x.${p("endsAt")} > now());`,
    fail(
      "PROMOTIONS_CODE_INVALID",
      "this code is unknown or no longer valid",
      "P0002",
    ),
    "parent record",
  )}
  select x.${d("id")} as id, x.${d("code")} as code into v_existing from ${t} x
  where x.${d("subjectId")} = apply_document_promotion.subject_id and x.${d("subjectType")} = apply_document_promotion.subject_type
    and x.${d("promotion")} = v_code.promotion;
  if found then
    return jsonb_build_object('discountId', v_existing.id, 'promotionId', v_code.promotion, 'codeId', v_existing.code,
      'code', v_code.code, 'applied', false,
      'amount', (select y.${r("amount")}::text from ${redemptions} y where y.${r("documentId")} = apply_document_promotion.subject_id
        and y.${r("documentType")} = apply_document_promotion.subject_type and y.${r("promotion")} = v_code.promotion));
  end if;
  -- The promotion row lock keeps its usage limit under concurrent redemptions.
  perform 1 from ${promotions} x where x.${p("id")} = v_code.promotion for update;
  if exists (select 1 from ${promotions} x where x.${p("id")} = v_code.promotion
      and x.${p("usageLimit")} is not null and x.${p("redemptions")} >= x.${p("usageLimit")})
    or exists (select 1 from ${codes} x where x.${k("id")} = v_code.id
      and x.${k("usageLimit")} is not null and x.${k("redemptions")} >= x.${k("usageLimit")}) then
    ${fail("PROMOTIONS_LIMIT_REACHED", "this code was used up", "55000")}
  end if;
  if exists (select 1 from ${promotions} x where x.${p("id")} = v_code.promotion
      and (x.${p("kind")} not in ('percentage', 'fixed') or x.${p("scope")} <> 'order')) then
    ${fail("PROMOTIONS_NOT_APPLICABLE", "a document takes an order-wide percentage or fixed promotion", "22023")}
  end if;
  if exists (select 1 from ${promotions} x where x.${p("id")} = v_code.promotion and x.${p("perCustomerLimit")} is not null) then
    ${fail("PROMOTIONS_NOT_APPLICABLE", "a promotion with a per-customer limit applies to carts only", "22023")}
  end if;
  if exists (select 1 from ${promotions} x where x.${p("id")} = v_code.promotion
      and x.${p("currency")} is not null and x.${p("currency")}::text <> v_doc.currency) then
    ${fail("PROMOTIONS_NOT_APPLICABLE", "the promotion is in another currency than the document", "22023")}
  end if;
  if exists (select 1 from ${promotions} x where x.${p("id")} = v_code.promotion
      and x.${p("minSubtotal")} is not null and v_doc.subtotal < x.${p("minSubtotal")}) then
    ${fail("PROMOTIONS_NOT_APPLICABLE", "the subtotal of the document is below the minimum of the promotion", "22023")}
  end if;
  if exists (
    select 1 from ${t} y join ${promotions} x on x.${p("id")} = y.${d("promotion")}
    where y.${d("subjectId")} = apply_document_promotion.subject_id and y.${d("subjectType")} = apply_document_promotion.subject_type
      and not (x.${p("stackable")} and (select z.${p("stackable")} from ${promotions} z where z.${p("id")} = v_code.promotion))
  ) then
    ${fail("PROMOTIONS_NOT_APPLICABLE", "the promotion does not combine with the other promotion on the document", "22023")}
  end if;
  insert into ${t} (${d("tenant")}, ${d("subjectType")}, ${d("subjectId")}, ${d("kind")}, ${d("discountBps")}, ${d("currency")}, ${d("amount")}${labelColumn}, ${d("promotion")}, ${d("code")}, ${d("sequence")})
  select v_doc.tenant, apply_document_promotion.subject_type, apply_document_promotion.subject_id, x.${p("kind")},
    x.${p("discountBps")}, case when x.${p("kind")} = 'fixed' then x.${p("currency")} end, x.${p("amount")}${hasLabel ? `, left(x.${p("name")}, 200)` : ""}, x.${p("id")}, v_code.id,
    coalesce((select max(y.${d("sequence")}) from ${t} y where y.${d("subjectId")} = apply_document_promotion.subject_id
      and y.${d("subjectType")} = apply_document_promotion.subject_type), 0) + 1
  from ${promotions} x where x.${p("id")} = v_code.promotion
  returning ${d("id")} into v_discount;
${recountDocument(docsOf("apply_document_promotion"), "apply_document_promotion")}
  v_amount := ${types
    .map(
      (type) =>
        `coalesce(case when apply_document_promotion.subject_type = ${sqlString(type)} then (select x.${ctx.of(SOURCES[type].block).col(SOURCES[type].table, "discountTotal")} from ${ctx.of(SOURCES[type].block).table(SOURCES[type].table)} x where x.${ctx.of(SOURCES[type].block).col(SOURCES[type].table, "id")} = apply_document_promotion.subject_id) end, 0)`,
    )
    .join("\n    + ")} - v_doc.discount_total;
  v_amount := greatest(coalesce(v_amount, 0), 0);
  update ${codes} x set ${k("redemptions")} = x.${k("redemptions")} + 1 where x.${k("id")} = v_code.id;
  update ${promotions} x set ${p("redemptions")} = x.${p("redemptions")} + 1 where x.${p("id")} = v_code.promotion;
  update ${redemptions} x set ${r("status")} = 'redeemed', ${r("code")} = v_code.id, ${r("amount")} = v_amount,
    ${r("currency")} = v_doc.currency${ctx.has("redemptions", "releasedAt") ? `, ${r("releasedAt")} = null` : ""}
  where x.${r("documentId")} = apply_document_promotion.subject_id and x.${r("documentType")} = apply_document_promotion.subject_type
    and x.${r("promotion")} = v_code.promotion
  returning x.${r("id")} into v_redemption;
  if v_redemption is null then
    insert into ${redemptions} (${r("tenant")}, ${r("promotion")}, ${r("code")}, ${r("documentType")}, ${r("documentId")}, ${r("currency")}, ${r("amount")})
    values (v_doc.tenant, v_code.promotion, v_code.id, apply_document_promotion.subject_type, apply_document_promotion.subject_id, v_doc.currency, v_amount)
    returning ${r("id")} into v_redemption;
  end if;
  ${ctx.record({
    type: "promotion.redeemed",
    payload: `jsonb_strip_nulls(jsonb_build_object('organizationId', v_doc.tenant, 'id', v_redemption, 'promotionId', v_code.promotion, 'code', v_code.code, 'orderId', null, 'documentType', apply_document_promotion.subject_type, 'documentId', apply_document_promotion.subject_id::text, 'currency', v_doc.currency, 'amount', v_amount::text))`,
    subject: "'promotion-redemptions/' || v_redemption::text",
    tenant: "v_doc.tenant",
    audit: false,
  })}
  return jsonb_build_object('discountId', v_discount, 'promotionId', v_code.promotion, 'codeId', v_code.id,
    'code', v_code.code, 'applied', true, 'amount', v_amount::text);
end;
$$;
${userGrant(`${fn("apply_document_promotion")}(text, uuid, text)`)}

-- Takes a promotion code's discount off a document and releases its
-- redemption, so the code and the promotion count one use less. Resolves to
-- false when the document didn't hold the code.
create or replace function ${fn("remove_document_promotion")}(subject_type text, subject_id uuid, code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc record;
  v_removed record;
begin
${loadDocument(docsOf("remove_document_promotion"), "remove_document_promotion")}
  ${requireTouched(
    `delete from ${t} x
  where x.${d("subjectId")} = remove_document_promotion.subject_id and x.${d("subjectType")} = remove_document_promotion.subject_type
    and x.${d("code")} in (select k.${k("id")} from ${codes} k
      where k.${k("tenant")} = v_doc.tenant and k.${k("code")} = ${normalized("remove_document_promotion.code")})
  returning x.${d("promotion")} as promotion, x.${d("code")} as code into v_removed;`,
    "return false;",
  )}
  update ${redemptions} x set ${r("status")} = 'released'${ctx.has("redemptions", "releasedAt") ? `, ${r("releasedAt")} = now()` : ""}
  where x.${r("documentId")} = remove_document_promotion.subject_id and x.${r("documentType")} = remove_document_promotion.subject_type
    and x.${r("promotion")} = v_removed.promotion and x.${r("status")} = 'redeemed';
  if found then
    update ${promotions} x set ${p("redemptions")} = greatest(x.${p("redemptions")} - 1, 0) where x.${p("id")} = v_removed.promotion;
    update ${codes} x set ${k("redemptions")} = greatest(x.${k("redemptions")} - 1, 0) where x.${k("id")} = v_removed.code;
  end if;
${recountDocument(docsOf("remove_document_promotion"), "remove_document_promotion")}
  return true;
end;
$$;
${userGrant(`${fn("remove_document_promotion")}(text, uuid, text)`)}
`;
}

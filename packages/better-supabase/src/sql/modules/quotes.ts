import type { QuotesEvents } from "../../blocks/quotes/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { DecisionField, QuoteNames } from "./quotes-functions.ts";

import {
  DEAL_TO_QUOTE,
  QUOTE_TO_ORDER,
} from "../../blocks/quotes/automations.ts";
import { sqlString } from "../../core/template.ts";
import { billingPartyReportSql } from "../billing-party-sql.ts";
import { guestOr } from "../guest-sql.ts";
import {
  lineExtraColumns,
  lineTableSpec,
  TOTAL_COLUMNS,
  totalColumnsSql,
} from "../line-items-sql.ts";
import { link } from "../links.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, schemaPreamble, triggerGrant } from "../shared.ts";
import { templateRowPoliciesSql } from "../template-row-policies.ts";
import {
  sourceTemplateColumnSql,
  templateColumnSql,
  templateGuardSql,
} from "../template-rows-sql.ts";
import { shippedAutomation } from "./automation-defaults.ts";
import { quoteDocuments } from "./document-contributions.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";
import {
  alternativeFunctions,
  alternativesOn,
  alternativeTables,
} from "./quotes-alternatives.ts";
import {
  quoteFunctions,
  quoteGuest,
  quoteOrigin,
  quoteParty,
} from "./quotes-functions.ts";
import { quoteHolds } from "./quotes-holds.ts";
import { quoteImportFunctions, quoteImportTargets } from "./quotes-import.ts";
import { quoteKit, quoteTemplatesOn, versionLinesOn } from "./quotes-kit.ts";
import {
  lineTermFunctions,
  lineTermsOn,
  lineTermTables,
} from "./quotes-line-terms.ts";
import { QUOTE_MACHINES } from "./quotes-machines.ts";
import { hasVariants, quoteVariantFunctions } from "./quotes-variants.ts";

const QUOTE = [
  "organizationId",
  "quoteId",
  "subjectType",
  "subjectId",
  "identifier",
] as const;

const EVENTS: BlockSqlEvents<QuotesEvents> = {
  "quote.created": { subject: "quotes", payload: [...QUOTE] },
  "quote.updated": { subject: "quotes", payload: [...QUOTE] },
  "quote.sent": { subject: "quotes", payload: [...QUOTE, "revision"] },
  "quote.viewed": { subject: "quotes", payload: [...QUOTE] },
  "quote.accepted": {
    subject: "quotes",
    payload: [
      ...QUOTE,
      "total",
      "currency",
      "byName",
      "revision",
      "depositDue",
    ],
  },
  "quote.rejected": { subject: "quotes", payload: [...QUOTE, "note"] },
  "quote.changes_requested": { subject: "quotes", payload: [...QUOTE, "note"] },
  "quote.expired": { subject: "quotes", payload: [...QUOTE] },
  "quote.revised": { subject: "quotes", payload: [...QUOTE, "revision"] },
  "quote.withdrawn": { subject: "quotes", payload: [...QUOTE, "revision"] },
  "quote.status_changed": statusEvent("quotes"),
};

const NAMES: BlockSqlNames = {
  links: [
    link("fromDeal", "conversion", "quote", "deals", "deal", "quote_from_deal"),
  ],
  entities: {
    quote: {
      table: "quotes",
      singular: "quote",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "write" },
        search: { title: "title", body: [] },
        template: "template",
      },
    },
  },
  events: EVENTS,
  hooks: [
    "before_quote_send",
    "after_quote_send",
    "before_quote_accept",
    "after_quote_accept",
    "before_quote_clone",
    "after_quote_clone",
  ],
  options: [
    "titleTemplate",
    "company",
    "contact",
    "prefix",
    "validDays",
    "lineRates",
    "lineDiscountRates",
    "workingCopy",
    "versionLines",
    "totals",
    "resend",
    "notifications",
    "holds",
    "discountMatrix",
    "templates",
    "requireParty",
    "decisionFields",
  ],
  tables: {
    alternativeSets: {
      name: "quote_alternative_sets",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        deal: "deal_id",
        acceptedQuote: "accepted_quote_id",
        createdAt: "created_at",
      },
    },
    alternatives: {
      name: "quote_alternatives",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        quote: "quote_id",
        tenant: "tenant_id",
        set: "set_id",
        label: "label",
      },
    },
    lineGroups: {
      name: "quote_line_groups",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        quote: "quote_id",
        key: "key",
        title: "title",
        hideDetail: "hide_detail",
        position: "position",
      },
    },
    lineTerms: {
      name: "quote_line_terms",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        line: "line_id",
        tenant: "tenant_id",
        groupKey: "group_key",
        billingMethod: "billing_method",
        pricing: "pricing",
        continues: "continues",
      },
    },
    quotes: {
      name: "quotes",
      app: {},
      lifecycle: { tenant: "tenant", user: "owner", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        number: "number",
        identifier: "identifier",
        revision: "revision",
        title: "title",
        companyType: "company_type",
        companyId: "company_id",
        contactType: "contact_type",
        contactId: "contact_id",
        owner: "owner_id",
        currency: "currency",
        status: "status",
        validUntil: "valid_until",
        terms: "terms",
        note: "note",
        originType: "origin_type",
        originId: "origin_id",
        tokenHash: "token_hash",
        sentAt: "sent_at",
        viewedAt: "viewed_at",
        decidedAt: "decided_at",
        decidedBy: "decided_by",
        decisionNote: "decision_note",
        decidedUser: "decider_id",
        decidedIp: "decided_ip",
        decidedUserAgent: "decided_user_agent",
        pricesIncludeTax: "prices_include_tax",
        discountBps: "discount_bps",
        discountAmount: "discount_amount",
        depositBps: "deposit_bps",
        depositAmount: "deposit_amount",
        depositRequired: "deposit_required",
        depositDue: "deposit_due",
        unpublishedChanges: "unpublished_changes",
        buyer: "buyer",
        variantOf: "variant_of",
        variantLabel: "variant_label",
        isSelected: "is_selected",
        template: "template_id",
        sourceTemplate: "source_template_id",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
        ...TOTAL_COLUMNS,
      },
      optional: [
        "companyType",
        "companyId",
        "contactType",
        "contactId",
        "terms",
        "note",
        "originType",
        "originId",
        "viewedAt",
        "decisionNote",
        "decidedUser",
        "decidedIp",
        "decidedUserAgent",
        "pricesIncludeTax",
        "discountBps",
        "discountAmount",
        "depositBps",
        "depositAmount",
        "depositRequired",
        "depositDue",
        "unpublishedChanges",
        "buyer",
        "variantOf",
        "variantLabel",
        "isSelected",
        "createdBy",
        "template",
        "sourceTemplate",
        "listTotal",
        "discountTotal",
      ],
      typed: ["status"],
    },
    lines: lineTableSpec("quote_lines", {
      document: true,
      tax: true,
      sales: true,
    }),
    versions: {
      name: "quote_versions",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        quote: "quote_id",
        revision: "revision",
        snapshot: "snapshot",
        total: "total",
        currency: "currency",
        publishedBy: "published_by",
        publishedAt: "published_at",
      },
      optional: ["publishedBy"],
    },
    versionLines: {
      name: "quote_version_lines",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        version: "version_id",
        position: "position",
        description: "description",
        quantity: "quantity",
        unitAmount: "unit_amount",
        periods: "periods",
        unit: "unit",
        discountKind: "discount_kind",
        discountBps: "discount_bps",
        discountAmount: "discount_amount",
        taxRateBps: "tax_rate_bps",
        taxCode: "tax_code",
        section: "section",
        optional: "optional",
        selected: "selected",
        productType: "product_type",
        productId: "product_id",
      },
      optional: [
        "periods",
        "unit",
        "discountKind",
        "discountBps",
        "discountAmount",
        "taxRateBps",
        "taxCode",
        "section",
        "optional",
        "selected",
        "productType",
        "productId",
      ],
      typed: ["productType", "discountKind"],
    },
    taxLines: {
      name: "quote_tax_lines",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        parent: "parent_id",
        taxRateBps: "tax_rate_bps",
        taxCode: "tax_code",
        net: "net",
        tax: "tax",
        gross: "gross",
        discount: "discount",
      },
      optional: ["taxCode", "discount"],
    },
  },
};

function tables(ctx: BlockSqlContext, n: QuoteNames): string {
  if (!ctx.manages) {
    return "";
  }

  const { t, c } = n;
  const q = (column: string): string => c("quotes", column);
  const company = quoteParty(ctx, "company");
  const origin = quoteOrigin(ctx);

  // A column definition, left out when the app maps the column to null.
  const column = (
    logical: string,
    definition: string | ((name: string) => string),
  ): string =>
    ctx.has("quotes", logical)
      ? `\n  ${q(logical)} ${typeof definition === "string" ? definition : definition(q(logical))},`
      : "";

  // Columns a later version added, for quotes tables made before it.
  const later: readonly (readonly [string, (name: string) => string])[] = [
    ["depositAmount", (name) => `bigint check (${name} > 0)`],
    ["depositRequired", () => "boolean not null default false"],
    ["unpublishedChanges", () => "boolean not null default false"],
    ["buyer", () => "jsonb"],
    ["variantOf", () => "uuid"],
    [
      "variantLabel",
      (name) => `text check (length(${name}) between 1 and 100)`,
    ],
    ["isSelected", () => "boolean not null default false"],
  ];

  const added = later
    .filter(([logical]) => ctx.has("quotes", logical))
    .map(
      ([logical, type]) =>
        `alter table ${t("quotes")} add column if not exists ${q(logical)} ${type(q(logical))};\n`,
    )
    .join("");

  const legalEntityScoped =
    ctx.installed("legal-entities") &&
    ctx.of("legal-entities").list("on", []).includes("quotes");

  const constraints = [
    ...(legalEntityScoped
      ? []
      : [`unique (${q("tenant")}, ${q("number")}, ${q("revision")})`]),
    ...(company === "pair"
      ? [`check ((${q("companyType")} is null) = (${q("companyId")} is null))`]
      : []),
    ...(origin
      ? [`check ((${q("originType")} is null) = (${q("originId")} is null))`]
      : []),
    ...(quoteTemplatesOn(ctx) &&
    ctx.flag("requireParty", false) &&
    ctx.has("quotes", "companyId")
      ? [
          `check (${q("template")} is not null or ${q("companyId")} is not null)`,
        ]
      : []),
  ];

  return `
create table if not exists ${t("quotes")} (
  ${q("id")} uuid primary key default gen_random_uuid(),
  ${q("tenant")} ${ctx.idType} not null,${quoteTemplatesOn(ctx) ? `\n  ${templateColumnSql(ctx.colName("quotes", "template"), ctx.of("templates").table("templates"), true)},${ctx.has("quotes", "sourceTemplate") ? `\n  ${sourceTemplateColumnSql(ctx.colName("quotes", "sourceTemplate"), ctx.of("templates").table("templates"))},` : ""}` : ""}
  ${q("number")} bigint${quoteTemplatesOn(ctx) ? "" : " not null"},
  ${q("identifier")} text${quoteTemplatesOn(ctx) ? "" : " not null"},
  ${q("revision")} integer not null default 1,
  ${q("title")} text not null check (length(${q("title")}) between 1 and 300),${column("companyType", "text")}${column("companyId", "text")}${column("contactType", "text")}${column("contactId", "text")}
  ${q("owner")} uuid,
  ${q("currency")} char(3) not null check (${q("currency")} ~ '^[A-Z]{3}$'),
  ${q("status")} text not null default 'draft' check (${statesCheck(ctx, QUOTE_MACHINES, "quotes")}),
  ${q("validUntil")} date,${column("terms", "text")}${column("note", "text")}${column("originType", "text")}${column("originId", "text")}
  ${q("tokenHash")} text unique,
  ${q("sentAt")} timestamptz,${column("viewedAt", "timestamptz")}
  ${q("decidedAt")} timestamptz,
  ${q("decidedBy")} text,${column("decisionNote", "text")}${column("decidedUser", "uuid")}${column("decidedIp", "text")}${column("decidedUserAgent", "text")}${column("pricesIncludeTax", "boolean not null default false")}${column("discountBps", (bps) => `integer not null default 0 check (${bps} >= 0 and ${bps} <= 10000)`)}${column("discountAmount", (amount) => `bigint not null default 0 check (${amount} >= 0)`)}${column("depositBps", (bps) => `integer check (${bps} > 0 and ${bps} < 10000)`)}${column("depositAmount", (amount) => `bigint check (${amount} > 0)`)}${column("depositRequired", "boolean not null default false")}${column("depositDue", "bigint not null default 0")}${column("unpublishedChanges", "boolean not null default false")}${column("buyer", "jsonb")}${column("variantOf", "uuid")}${column("variantLabel", (label) => `text check (length(${label}) between 1 and 100)`)}${column("isSelected", "boolean not null default false")}${column("createdBy", "uuid")}
  ${q("createdAt")} timestamptz not null default now(),
  ${q("updatedAt")} timestamptz not null default now(),
  ${totalColumnsSql(ctx, "quotes")},
  ${constraints.join(",\n  ")}
);
${added}create index if not exists ${ctx.naming.rename("quotes_tenant_status_idx")} on ${t("quotes")} (${q("tenant")}, ${q("status")}, ${q("createdAt")} desc);${ctx.has("quotes", "variantOf") ? `\ncreate index if not exists ${ctx.naming.rename("quotes_variant_idx")} on ${t("quotes")} (${q("variantOf")}) where ${q("variantOf")} is not null;` : ""}${origin ? `\ncreate index if not exists ${ctx.naming.rename("quotes_origin_idx")} on ${t("quotes")} (${q("originType")}, ${q("originId")});` : ""}
${appUniqueIndex(ctx, "quotes", ["tokenHash"])}
${lockModuleTable(ctx, "quotes", { read: true })}${quoteTemplatesOn(ctx) ? `\n${templateGuardSql({ fn: ctx.fn("quote_template_guard"), trigger: ctx.trigger("quote_template"), table: t("quotes"), column: ctx.colName("quotes", "template"), hint: "QUOTE_TEMPLATE_IMMUTABLE" })}\n${triggerGrant(`${ctx.fn("quote_template_guard")}()`)}\n${templateRowPoliciesSql(ctx, "quotes", { tenant: "tenant", template: "template" })}` : ""}
${renderPolicy(makePolicy({ table: t("quotes"), name: ctx.naming.rename("quotes_read"), command: "select", roles: ["authenticated"], using: guestOr(ctx.scope.check(q("tenant"), n.read), [quoteGuest(ctx, n, "")]) }), { target: t("quotes") })}
${childTables(ctx, n)}`;
}

// The versions and tax lines of a quote, read through the quote's own policy.
// A version never changes once published.
function childTables(ctx: BlockSqlContext, n: QuoteNames): string {
  const { t, c } = n;
  const v = (column: string): string => c("versions", column);
  const x = (column: string): string => c("taxLines", column);

  const readable = (table: string, parent: string): string =>
    renderPolicy(
      makePolicy({
        table: t(table),
        name: ctx.naming.rename(`${ctx.tableName(table).name}_read`),
        command: "select",
        roles: ["authenticated"],
        using: `exists (select 1 from ${t("quotes")} q where q.${c("quotes", "id")} = ${parent})`,
      }),
      { target: t(table) },
    );

  const frozen = ctx.trigger("quote_versions_frozen");
  const frozenFn = `better_supabase.${frozen.replaceAll('"', "")}()`;
  const vl = (column: string): string => c("versionLines", column);

  const vlColumn = (logical: string, definition: string): string =>
    ctx.has("versionLines", logical) ? `\n  ${vl(logical)} ${definition},` : "";

  const versionLines = versionLinesOn(ctx)
    ? `
create table if not exists ${t("versionLines")} (
  ${vl("id")} uuid primary key default gen_random_uuid(),
  ${vl("tenant")} ${ctx.idType} not null,
  ${vl("version")} uuid not null references ${t("versions")} (${v("id")}) on delete cascade,
  ${vl("position")} integer not null,
  ${vl("description")} text not null,
  ${vl("quantity")} numeric(18, 4) not null,
  ${vl("unitAmount")} bigint not null,${vlColumn("periods", `integer default 1 check (${vl("periods")} > 0)`)}${vlColumn("unit", "text")}${vlColumn("discountKind", "text")}${vlColumn("discountBps", "integer not null default 0")}${vlColumn("discountAmount", "bigint not null default 0")}${vlColumn("taxRateBps", "integer not null default 0")}${vlColumn("taxCode", "text")}${vlColumn("section", "text")}${vlColumn("optional", "boolean not null default false")}${vlColumn("selected", "boolean not null default true")}${vlColumn("productType", "text")}${vlColumn("productId", "text")}
  unique (${vl("version")}, ${vl("position")})
);
${lockModuleTable(ctx, "versionLines", { read: true })}
${renderPolicy(
  makePolicy({
    table: t("versionLines"),
    name: ctx.naming.rename(`${ctx.tableName("versionLines").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: `exists (select 1 from ${t("versions")} v where v.${v("id")} = ${vl("version")})`,
  }),
  { target: t("versionLines") },
)}
drop trigger if exists ${frozen} on ${t("versionLines")};
create trigger ${frozen} before update on ${t("versionLines")}
for each row execute function ${frozenFn};
`
    : "";

  const taxLines = ctx.hasTable("taxLines")
    ? `
create table if not exists ${t("taxLines")} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("tenant")} ${ctx.idType} not null,
  ${x("parent")} uuid not null references ${t("quotes")} (${c("quotes", "id")}) on delete cascade,
  ${x("taxRateBps")} integer not null,${ctx.has("taxLines", "taxCode") ? `\n  ${x("taxCode")} text,` : ""}
  ${x("net")} bigint not null,
  ${x("tax")} bigint not null,
  ${x("gross")} bigint not null${ctx.has("taxLines", "discount") ? `,\n  ${x("discount")} bigint not null default 0` : ""}
);
create index if not exists ${ctx.naming.rename("quote_tax_lines_parent_idx")} on ${t("taxLines")} (${x("parent")});
${lockModuleTable(ctx, "taxLines", { read: true })}
${readable("taxLines", x("parent"))}
`
    : "";

  return `
create table if not exists ${t("versions")} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("tenant")} ${ctx.idType} not null,
  ${v("quote")} uuid not null references ${t("quotes")} (${c("quotes", "id")}) on delete cascade,
  ${v("revision")} integer not null,
  ${v("snapshot")} jsonb not null,
  ${v("total")} bigint not null,
  ${v("currency")} char(3) not null,${ctx.has("versions", "publishedBy") ? `\n  ${v("publishedBy")} uuid,` : ""}
  ${v("publishedAt")} timestamptz not null default now(),
  unique (${v("quote")}, ${v("revision")})
);
${lockModuleTable(ctx, "versions", { read: true })}
${readable("versions", v("quote"))}
create or replace function better_supabase.${frozen.replaceAll('"', "")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  ${fail("QUOTE_VERSION_FROZEN", "a published quote version never changes", "55000")}
end;
$$;
${triggerGrant(`better_supabase.${frozen.replaceAll('"', "")}()`)}
drop trigger if exists ${frozen} on ${t("versions")};
create trigger ${frozen} before update on ${t("versions")}
for each row execute function better_supabase.${frozen.replaceAll('"', "")}();
${versionLines}${taxLines}`;
}

/** `options.totals`: who keeps a quote's totals. */
function quoteTotals(ctx: BlockSqlContext): "block" | "app" {
  const totals = ctx.text("totals", "block");

  if (totals !== "block" && totals !== "app") {
    throw new TypeError(
      'blocks.quotes.options.totals must be "block" or "app"',
    );
  }

  return totals;
}

/**
 * A client writes a quote row directly only through the Data API grants an app
 * gives it. The public link token and the customer's decision come from
 * send_quote and the decision functions, so an insert outside an import or the
 * service role clears them, and `variantOf` must name a quote of the same
 * tenant that the writer can read (the trigger runs as the invoker).
 */
function clientGuard(ctx: BlockSqlContext, n: QuoteNames): string {
  const { t, c } = n;
  const q = (column: string): string => c("quotes", column);
  const fn = ctx.fn("quote_client_guard");
  const trigger = ctx.trigger("quote_client_guard");

  const cleared = [
    "tokenHash",
    "decidedAt",
    "decidedBy",
    "decisionNote",
    "decidedUser",
    "decidedIp",
    "decidedUserAgent",
  ]
    .filter((column) => ctx.has("quotes", column))
    .map((column) => `new.${q(column)} := null;`)
    .join("\n      ");

  const variant = ctx.has("quotes", "variantOf")
    ? `
  if new.${q("variantOf")} is not null and (tg_op = 'INSERT' or new.${q("variantOf")} is distinct from old.${q("variantOf")})
    and not exists (select 1 from ${t("quotes")} s where s.${q("id")} = new.${q("variantOf")} and s.${q("tenant")} = new.${q("tenant")}) then
    ${fail("QUOTE_VARIANT_TENANT", "a variant belongs to a quote of the same organization", "22023")}
  end if;`
    : "";

  return `
create or replace function ${fn}()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and not (${ctx.importing()}) and not ${n.service} then
      ${cleared}
  end if;${variant}
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${t("quotes")};
create trigger ${trigger} before insert${ctx.has("quotes", "variantOf") ? ` or update of ${q("variantOf")}` : ""} on ${t("quotes")}
for each row execute function ${fn}();
`;
}

const COLUMN_CLAUSE =
  /^(?:not\s+null|null|check|references|unique|primary\s+key|constraint|generated|collate)\b/iu;

/** The default expression of a column definition's type text, if it has one. */
function columnDefault(type: string): string | undefined {
  let depth = 0;
  let start: number | undefined;

  for (let at = 0; at < type.length; at += 1) {
    const char = type[at]!;

    if (char === "'") {
      const close = type.indexOf("'", at + 1);
      at = close === -1 ? type.length : close;
    } else if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;
    } else if (depth === 0 && /\s/u.test(char)) {
      const rest = type.slice(at + 1);

      if (start === undefined) {
        const word = /^default\s+/iu.exec(rest);

        if (word !== null) {
          start = at + 1 + word[0].length;
        }
      } else if (COLUMN_CLAUSE.test(rest)) {
        return type.slice(start, at).trim();
      }
    }
  }

  return start === undefined
    ? undefined
    : type.slice(start).trim() || undefined;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const keys = moduleOperations("quotes");

  const finer = (action: string): string =>
    sqlString(ctx.namedKey(action) ?? ctx.permissionKey("write", keys.write));

  const decide = finer("decide");

  const answer = (action: string): string => {
    const key = ctx.namedKey(action);

    return key === undefined ? decide : sqlString(key);
  };

  const validDays = ctx.number("validDays", 30);

  if (!Number.isInteger(validDays) || validDays < 1) {
    throw new TypeError(
      "blocks.quotes.options.validDays must be a positive integer",
    );
  }

  const extras = ctx.extraColumns("quotes", ["lines", "token", "fields"]);

  const decisionFields = ctx
    .list("decisionFields", [])
    .map((name): DecisionField => {
      const extra = extras.find((column) => column.name === name);

      if (extra === undefined) {
        throw new TypeError(
          `blocks.quotes.options.decisionFields: "${name}" is not a column your schema files add to the quotes table; for a quotes table your app creates, list the column in the table's \`@bsb fields\` comment`,
        );
      }

      if (/\bprimary\s+key\b/iu.test(extra.type)) {
        throw new TypeError(
          `blocks.quotes.options.decisionFields: "${name}" is a primary key, which a decision can't write`,
        );
      }

      if (!/\bnot\s+null\b/iu.test(extra.type)) {
        return extra;
      }

      const fallback = columnDefault(extra.type);

      if (fallback === undefined) {
        throw new TypeError(
          `blocks.quotes.options.decisionFields: "${name}" is declared not null without a default, but a decision that leaves it out clears it; make the column nullable or give it a default`,
        );
      }

      return { ...extra, default: fallback };
    });

  const decided = new Set(decisionFields.map((extra) => extra.name));

  const n: QuoteNames = {
    fn: (name) => ctx.fn(name),
    t: (table) => ctx.table(table),
    c: (table, column) => ctx.col(table, column),
    read: ctx.permission("read", keys.read),
    write: ctx.permission("write", keys.write),
    manage: ctx.permission("manage", keys.manage),
    send: finer("send"),
    decide,
    answers: {
      accepted: answer("accept"),
      rejected: answer("reject"),
      changes_requested: answer("requestChanges"),
    },
    withdraw: finer("withdraw"),
    company: ctx.text("company", "company"),
    contact: ctx.text("contact", "person"),
    prefix: ctx.text("prefix", "Q-"),
    validDays,
    service: "(auth.role() = 'service_role')",
    // The keys a quote read returns next to its columns.
    extras,
    decisionFields,
    writableExtras: extras.filter((extra) => !decided.has(extra.name)),
    lineExtras: lineExtraColumns(ctx),
    versionLineExtras: versionLinesOn(ctx)
      ? ctx.extraColumns("versionLines", [])
      : [],
    appTotals: quoteTotals(ctx) === "app",
    resend: ctx.flag("resend", false),
  };

  return `${schemaPreamble(ctx)}
-- Quotes: line items, sections, optional lines, discounts and tax per rate,
-- published versions, sending with a public link or to the signed-in portal
-- the customer accepts, rejects or asks changes through, and expiry.
${tables(ctx, n)}${clientGuard(ctx, n)}${quoteFunctions(ctx, n)}${lineTermTables(ctx, n)}${lineTermFunctions(ctx, n, quoteKit(ctx, n))}${alternativeTables(ctx, n)}${alternativeFunctions(ctx, n, quoteKit(ctx, n))}${quoteVariantFunctions(ctx, n)}${quoteImportFunctions(ctx, n)}${billingPartyReportSql(ctx, { name: n.fn("quote_totals_by_billing_party"), argument: "quote", lines: "lines" })}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "create_quote",
      args: ["{id}", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    { name: "clone_quote", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "update_quote", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "set_quote_lines", args: ["uuid", "jsonb"], returns: "jsonb" },
    ...(alternativesOn(ctx)
      ? [
          {
            name: "create_quote_alternatives",
            args: ["{id}", "uuid", "jsonb"],
            returns: "jsonb",
          },
          {
            name: "get_quote_alternatives",
            args: ["{id}", "uuid"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(lineTermsOn(ctx)
      ? [
          {
            name: "set_quote_line_groups",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
          {
            name: "set_quote_line_terms",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
          { name: "get_quote_line_terms", args: ["uuid"], returns: "jsonb" },
          {
            name: "choose_quote_continuation",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
          { name: "quote_continuing_lines", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
    { name: "send_quote", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "decide_quote",
      args: ["uuid", "text", "text", "text", "jsonb", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    { name: "revise_quote", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "withdraw_quote",
      args: ["uuid", "jsonb", "text"],
      returns: "jsonb",
    },
    { name: "quote_versions", args: ["uuid"], returns: "jsonb" },
    { name: "quote_version", args: ["uuid", "integer"], returns: "jsonb" },
    { name: "portal_quote", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "respond_to_portal_quote",
      args: ["uuid", "text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    { name: "public_quote", args: ["text"], returns: "jsonb" },
    {
      name: "respond_to_quote",
      args: ["text", "text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    { name: "expire_quotes", args: [], returns: "integer" },
    { name: "page_quotes", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "get_quote", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_quotes_for_subject",
      args: ["{id}", "text", "text", "integer"],
      returns: "jsonb",
    },
    { name: "quote_totals_by_billing_party", args: ["uuid"], returns: "jsonb" },
    ...(hasVariants(ctx)
      ? [
          {
            name: "create_quote_variant",
            args: ["uuid", "text", "jsonb"],
            returns: "jsonb",
          },
          { name: "list_quote_variants", args: ["uuid"], returns: "jsonb" },
          {
            name: "select_quote_variant",
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.installed("deals")
      ? [{ name: "quote_from_deal", args: ["uuid"], returns: "jsonb" }]
      : []),
    ...(quoteHolds(ctx)
      ? [{ name: "release_quote_holds", args: ["uuid"], returns: "integer" }]
      : []),
  ];
}

export const QUOTES: BlockSqlDefinition = {
  name: "quotes",
  scopes: ["tenant"],
  title: "Quotes",
  description:
    "Quotes with sections, optional lines, discounts, prices with or without tax, tax per rate and a deposit; published versions; a public link or the signed-in portal the customer accepts, rejects or asks changes through; expiry; and quotes from deals. With catalog, a line that names a product variant takes its price and title.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: [
    "document-links",
    "outbox",
    "promotions",
    "notifications",
    "numbering",
    "legal-entities",
    "deals",
    "relations",
    "catalog",
    "automations",
    "orders",
    "invoices",
    "inventory",
    "templates",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  contract,
  machines: QUOTE_MACHINES,
  build,
  contributes: {
    "document-links": quoteDocuments,
    imports: quoteImportTargets,
    templates: (own) => {
      if (!quoteTemplatesOn(own)) {
        return [];
      }

      const { schema, name } = own.tableName("quotes");

      return [
        {
          type: "quote",
          storage: "rows" as const,
          subject: "quote",
          clone: own.fn("clone_quote"),
          table: `${schema}.${name}`,
          templateColumn: own.colName("quotes", "template"),
          idColumn: own.colName("quotes", "id"),
          tenantColumn: own.colName("quotes", "tenant"),
          children: [
            {
              table: `${schema}.${own.tableName("lines").name}`,
              parent: own.colName("lines", "parent"),
            },
          ],
        },
      ];
    },
  },
  data: (ctx) =>
    [
      shippedAutomation(ctx, QUOTE_TO_ORDER, {
        module: "orders",
        entity: "order",
      }),
      shippedAutomation(ctx, DEAL_TO_QUOTE, {
        module: "quotes",
        entity: "quote",
      }),
    ]
      .filter((sql) => sql !== "")
      .join("\n\n"),
};

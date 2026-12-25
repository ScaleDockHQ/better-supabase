import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  FieldsOf,
  RowFields,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  CatalogLineInput,
  Line,
  LineInput,
  Totals,
} from "../sales-lines.ts";
import type { RecordRef } from "../sales-shared.ts";
import type { QuoteVariants } from "../sales-variants.ts";
import type { BlockTemporalOptions, TransitionActor } from "../shared.ts";
import type { QuoteTerms } from "./terms.ts";

import {
  blockFields,
  getFields,
  writeFields,
} from "../../core/block-fields.ts";
import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult } from "../../core/result.ts";
import {
  amountText,
  amountsError,
  moneyOf,
  unknownCurrency,
} from "../money-codec.ts";
import { lineAmounts, lineArg, lineOf, totalsOf } from "../sales-lines.ts";
import { attrsArg, compact, refOf } from "../sales-shared.ts";
import { quoteVariants } from "../sales-variants.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
  optionalBigintOf,
} from "../shared.ts";
import { quoteListSurface } from "./lists.ts";
import { quoteTerms } from "./terms.ts";

export type {
  CatalogLineInput,
  Line,
  LineInput,
  Totals,
} from "../sales-lines.ts";

export type { RecordRef } from "../sales-shared.ts";

export type QuoteStatus =
  | "draft"
  | "sent"
  | "viewed"
  | "accepted"
  | "rejected"
  | "changes_requested"
  | "expired"
  | "withdrawn";

const STATUSES: readonly QuoteStatus[] = [
  "draft",
  "sent",
  "viewed",
  "accepted",
  "rejected",
  "changes_requested",
  "expired",
  "withdrawn",
];

export type QuoteDecision = "accepted" | "rejected" | "changes_requested";

/** A quote line, with its place on the quote. */
export interface QuoteLine extends Line {
  /** 1-based; `selected` in a decision names lines by it. */
  readonly position: number;
  /** The heading the line sits under. */
  readonly section?: string;
  /** An optional line counts only while `selected`. */
  readonly optional: boolean;
  readonly selected: boolean;
  /** The periods a subscription line runs; its amount counts each. */
  readonly periods?: number;
  /** A subscription line with no end: it runs until cancelled. */
  readonly openEnded?: true;
  /** What one unit of the line is, such as `hour` or `day`. */
  readonly unit?: string;
  /** How the line's discount is given: a percentage or a fixed amount. */
  readonly discountKind?: "percentage" | "fixed";
  /**
   * The line's id in the latest published version (`options.versionLines`); a
   * decision's `selected` may name it.
   */
  readonly versionLineId?: string;
}

/** The totals of one tax rate (and tax code), after the document discount. */
export interface QuoteTaxLine {
  readonly taxRateBps: number;
  readonly taxCode?: string;
  readonly net: Money;
  readonly tax: Money;
  readonly gross: Money;
  /** This rate's share of the document discount. */
  readonly discount: Money;
}

/** How a quote is priced: tax-inclusive prices, a document discount, a deposit. */
export interface QuotePricing {
  /** Unit amounts include tax, so tax is counted out of them. */
  readonly pricesIncludeTax: boolean;
  /** A percentage off the whole quote, in basis points (1000 for 10%). */
  readonly discountBps: number;
  /** An amount off the whole quote, after `discountBps`. */
  readonly discountAmount: Money;
  /** The deposit asked on acceptance, in basis points of the total. */
  readonly depositBps?: number;
  /** A fixed deposit instead of `depositBps`, at most the total. */
  readonly depositAmount?: Money;
  /**
   * The customer pays the deposit before accepting: their own answer is refused
   * with `QUOTE_DEPOSIT_REQUIRED`, and the app records the acceptance with
   * `decide` once it is paid.
   */
  readonly depositRequired: boolean;
  /** The deposit, in minor units of the quote's currency. */
  readonly depositDue: Money;
}

/** A quote. `F` types the extra columns the `fields` schema describes. */
export interface Quote<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  /** Not set on a template quote (`options.templates`). */
  readonly number?: bigint;
  /** `Q-12`; every revision of a quote shares it. Not set on a template quote. */
  readonly identifier?: string;
  /** Counts up each time the quote is sent again after a change. */
  readonly revision: number;
  readonly title: string;
  readonly company?: RecordRef;
  readonly contact?: RecordRef;
  readonly ownerId?: string;
  readonly currency: string;
  readonly status: QuoteStatus;
  readonly validUntil?: Temporal.PlainDate;
  readonly terms?: string;
  readonly note?: string;
  /** The record it was made from, such as a deal. */
  readonly origin?: RecordRef;
  readonly sentAt?: Temporal.Instant;
  readonly viewedAt?: Temporal.Instant;
  readonly decidedAt?: Temporal.Instant;
  /** Who decided: the customer's name, or the member who recorded it. */
  readonly decidedBy?: string;
  readonly decisionNote?: string;
  /** The signed-in user who decided, a member or a portal guest. */
  readonly decidedUserId?: string;
  /** The customer's IP address and user agent, when they answered. */
  readonly decidedIp?: string;
  readonly decidedUserAgent?: string;
  /**
   * With `options.workingCopy`, whether staff changed the quote since it was
   * last published.
   */
  readonly unpublishedChanges?: boolean;
  readonly pricing: QuotePricing;
  readonly lines: readonly QuoteLine[];
  readonly taxLines: readonly QuoteTaxLine[];
  readonly totals: Totals;
  /**
   * The app's extra columns (the columns the app's schema files add), by column
   * name.
   */
  readonly fields: RowFields<F>;
  readonly createdAt: Temporal.Instant;
}

export interface QuoteInput<F extends object = Record<never, never>> {
  readonly title?: string;
  /** Defaults to the lines' currency, then `EUR`. */
  readonly currency?: string;
  readonly company?: RecordRef | null;
  readonly contact?: RecordRef | null;
  readonly ownerId?: string | null;
  readonly validUntil?: Temporal.PlainDate | null;
  readonly terms?: string | null;
  readonly note?: string | null;
  readonly origin?: RecordRef;
  readonly pricesIncludeTax?: boolean;
  readonly discountBps?: number;
  /** In the quote's currency. */
  readonly discountAmount?: Money;
  readonly depositBps?: number | null;
  /** A fixed deposit in the quote's currency, instead of `depositBps`. */
  readonly depositAmount?: Money | null;
  /** The customer pays the deposit before accepting. */
  readonly depositRequired?: boolean;
  /**
   * Values for the app's extra columns (the columns the app's schema files
   * add); left out keeps the stored ones.
   */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

/** A published revision: the quote exactly as it was sent then. */
export interface QuoteVersion<F extends object = Record<never, never>> {
  readonly revision: number;
  readonly publishedAt: Temporal.Instant;
  readonly quote: Quote<F>;
}

/** A published revision, without its snapshot. */
export interface QuoteVersionSummary {
  readonly revision: number;
  readonly total: Money;
  readonly publishedAt: Temporal.Instant;
  readonly publishedBy?: string;
}

/** The customer's answer. */
export interface QuoteAnswer {
  readonly name: string;
  readonly note?: string;
  /**
   * On acceptance, the positions of the optional lines the customer takes, or
   * their `versionLineId`s; the others drop out of the totals. Left out keeps
   * the current choice.
   */
  readonly selected?: readonly (number | string)[];
}

/** What a customer's answer did. */
export interface QuoteResponse {
  readonly status: QuoteStatus;
  readonly identifier: string;
  readonly revision: number;
}

/** What the customer sees through the quote's link. */
export interface PublicQuote {
  readonly identifier: string;
  readonly revision: number;
  readonly title: string;
  readonly status: QuoteStatus;
  readonly currency: string;
  readonly validUntil?: Temporal.PlainDate;
  readonly terms?: string;
  readonly pricing: QuotePricing;
  readonly totals: Totals;
  readonly lines: readonly QuoteLine[];
  readonly taxLines: readonly QuoteTaxLine[];
}

/**
 * A quote line. With the catalog block installed, a line can name a product
 * variant and take its price in the quote's currency and its title.
 */
export type QuoteLineInput = (LineInput | CatalogLineInput) & {
  readonly section?: string;
  /** Left out of the totals unless `selected`. */
  readonly optional?: boolean;
  /** Defaults to `true` for a required line and `false` for an optional one. */
  readonly selected?: boolean;
  /** The periods a subscription line runs; default 1, `null` for no end. */
  readonly periods?: number | null;
  readonly unit?: string | null;
  readonly discountKind?: "percentage" | "fixed" | "none";
};

/** Who acted, for the state machine's history. */
export interface QuoteActorOptions {
  readonly actor?: TransitionActor;
}

export interface Quotes<F extends object = Record<never, never>>
  extends QuoteVariants, QuoteTerms {
  create(input: {
    organizationId: string;
    input: QuoteInput<F> & { readonly title: string };
    lines?: readonly QuoteLineInput[] | undefined;
    /** Makes a retry return the first result (`idempotency` option). */
    idempotencyKey?: string | undefined;
  }): AsyncResult<Quote<F>>;
  /**
   * Starts a new draft from a quote you already hold (the result of `create`,
   * `update`, `revise` or a read of the table): the same customer, owner,
   * currency, pricing, terms, note, extra columns and lines, titled `<title>
   * (copy)` unless `title` says otherwise. It does not copy the validity date,
   * the origin, the status, the number or the history, so the copy takes the
   * next number and starts as a draft. `input` overrides any field. It composes
   * `create`, so `create` hooks and checks apply.
   */
  duplicate(input: {
    quote: Quote<F>;
    title?: string | undefined;
    input?: QuoteInput<F> | undefined;
  }): AsyncResult<Quote<F>>;
  /** Changes a draft, or a quote with changes requested. */
  update(input: {
    quoteId: string;
    input: QuoteInput<F>;
  }): AsyncResult<Quote<F>>;
  setLines(input: {
    quoteId: string;
    lines: readonly QuoteLineInput[];
  }): AsyncResult<Totals>;
  /**
   * Sends it: resolves to the quote and the link token, returned only now. With
   * `options.resend`, a rejected, withdrawn or expired quote is sent again in
   * the same call.
   */
  send(
    input: { quoteId: string } & QuoteActorOptions,
  ): AsyncResult<{ readonly quote: Quote<F>; readonly token: string }>;
  /**
   * With `options.workingCopy`, publishes the working copy of a quote that
   * already has a link as its next revision, on the same link.
   */
  publish(
    input: { quoteId: string } & QuoteActorOptions,
  ): AsyncResult<Quote<F>>;
  /**
   * Records the customer's answer taken another way, with their name (`by`);
   * without `by` or `actor` the answer names no one. With `actor`, the app's
   * own portal took it: the customer's details are kept with the answer, and a
   * quote past its date expires instead. The `note` is also the reason in the
   * state machine's history.
   */
  decide(input: {
    quoteId: string;
    decision: QuoteDecision;
    options?:
      | {
          readonly note?: string;
          readonly by?: string;
          readonly selected?: readonly (number | string)[];
          readonly actor?: TransitionActor;
          readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
        }
      | undefined;
  }): AsyncResult<Quote<F>>;
  /**
   * Back to draft for changes, as the next revision. The sent revision stays
   * published in `versions`; an accepted quote can't be revised. With
   * `options.workingCopy` the link stays.
   */
  revise(input: { quoteId: string } & QuoteActorOptions): AsyncResult<Quote<F>>;
  /**
   * Takes back a sent or expired quote the customer hasn't accepted. The
   * `reason` and `actor` go to the state machine's history.
   */
  withdraw(input: {
    quoteId: string;
    options?: (QuoteActorOptions & { readonly reason?: string }) | undefined;
  }): AsyncResult<Quote<F>>;
  /**
   * The quotes that name a record as their company or contact, newest first, at
   * most `limit` (default 50, up to 200). The organization comes from
   * `options.tenant` (without it the call fails with `TENANT_REQUIRED`).
   */
  list(input: {
    subject: RecordRef;
    limit?: number | undefined;
  }): AsyncResult<readonly Quote<F>[]>;
  /**
   * One keyset page of the organization's quotes, newest first. Needs
   * `quotes.read`. `filters` takes `status`, `ownerId`, `currency`, `companyId`
   * and `contactId` as lists; `q` searches the title and identifier. The
   * organization comes from `organizationId` or `options.tenant`.
   */
  page(options?: PageOptions & TenantOption): AsyncResult<ListPage<Quote<F>>>;
  /** The values of each facet and how many quotes hold each. */
  facets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many quotes match the page's filters. */
  count(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One quote by id, or a `not_found` error. */
  get(quoteId: string): AsyncResult<Quote<F>>;
  /** The revisions sent so far, oldest first. */
  versions(quoteId: string): AsyncResult<readonly QuoteVersionSummary[]>;
  /** The quote as it was sent at `revision`. */
  version(input: {
    quoteId: string;
    revision: number;
  }): AsyncResult<QuoteVersion<F>>;
  /** A draft quote from a deal, once per deal. Needs the deals module. */
  fromDeal(dealId: string): AsyncResult<Quote<F>>;
  /**
   * `fromDeal` and then, when `title`, `validUntil` or `lines` are given, the
   * draft's title and validity and its lines in one call. It calls `fromDeal`,
   * `update` and `setLines`, so their hooks see each step, and returns the
   * quote as it ends up. A deal that already has a quote fails like
   * `fromDeal`.
   */
  draftFromDeal(input: {
    dealId: string;
    title?: string | undefined;
    validUntil?: Temporal.PlainDate | undefined;
    lines?: readonly QuoteLineInput[] | undefined;
  }): AsyncResult<Quote<F>>;
  /** The quote behind a link, for the customer's page. Marks it viewed. */
  view(token: string): AsyncResult<PublicQuote>;
  /** The customer's answer through the link. */
  respond(input: {
    token: string;
    decision: QuoteDecision;
    answer: QuoteAnswer;
  }): AsyncResult<QuoteResponse>;
  /**
   * A quote shared with the signed-in guest (portal), as the customer sees it.
   * Marks it viewed. The service role passes the customer as `actor` for an
   * app's own portal.
   */
  portalView(
    input: { quoteId: string } & QuoteActorOptions,
  ): AsyncResult<PublicQuote>;
  /**
   * The signed-in guest's answer, with no token. The name defaults to the
   * guest's email.
   */
  portalRespond(input: {
    quoteId: string;
    decision: QuoteDecision;
    answer?: Partial<QuoteAnswer> | undefined;
  }): AsyncResult<QuoteResponse>;
  /** Expires sent quotes past their date. Service role only. */
  expire(): AsyncResult<number>;
}

export interface QuotesOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  readonly schema?: string;
  /**
   * A Standard Schema for the extra columns of the quotes table (columns the
   * app's schema files add to the table): writes are validated, reads parsed.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Quotes<FieldsOf<S>>>>;
  readonly logger?: Logger;
  /** Claims `create({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly mappers?: readonly ErrorMapper[];
}

const KNOWN = new Set([
  "id",
  "tenant_id",
  "number",
  "identifier",
  "variant_of",
  "variant_label",
  "is_selected",
  "revision",
  "title",
  "company_type",
  "company_id",
  "contact_type",
  "contact_id",
  "owner_id",
  "currency",
  "status",
  "valid_until",
  "terms",
  "note",
  "origin_type",
  "origin_id",
  "sent_at",
  "viewed_at",
  "decided_at",
  "decided_by",
  "decision_note",
  "decider_id",
  "decided_ip",
  "decided_user_agent",
  "prices_include_tax",
  "discount_bps",
  "discount_amount",
  "deposit_bps",
  "deposit_amount",
  "deposit_required",
  "deposit_due",
  "unpublished_changes",
  "created_by",
  "created_at",
  "updated_at",
  "list_total",
  "discount_total",
  "subtotal",
  "tax_total",
  "total",
  "lines",
  "tax_lines",
  "taxLines",
  "token",
  "fields",
  "publishedAt",
]);

function quoteLineOf(value: unknown, currency: string): QuoteLine {
  const row = recordOf(value, "quote line");
  const optional = row["optional"] === true;

  return compact<QuoteLine>({
    ...lineOf(row, currency),
    position: Number(row["position"] ?? 0),
    section: optionalText(row["section"]),
    optional,
    selected:
      typeof row["selected"] === "boolean" ? row["selected"] : !optional,
    periods:
      typeof row["periods"] === "number" && row["periods"] !== 1
        ? row["periods"]
        : undefined,
    openEnded: "periods" in row && row["periods"] === null ? true : undefined,
    unit: optionalText(row["unit"]),
    discountKind:
      row["discountKind"] === "percentage" || row["discountKind"] === "fixed"
        ? row["discountKind"]
        : undefined,
    versionLineId: optionalText(row["versionLineId"]),
  });
}

function taxLineOf(value: unknown, currency: string): QuoteTaxLine {
  const row = recordOf(value, "quote tax line");

  const at = (key: string): Money =>
    moneyOf(row[key] ?? "0", currency, `quote tax line ${key}`);

  return compact<QuoteTaxLine>({
    taxRateBps: Number(row["taxRateBps"] ?? 0),
    taxCode: optionalText(row["taxCode"]),
    net: at("net"),
    tax: at("tax"),
    gross: at("gross"),
    discount: at("discount"),
  });
}

/** Pricing from a row (snake keys) or a public quote (camel keys). */
function pricingOf(
  row: Readonly<Record<string, unknown>>,
  currency: string,
  camel: boolean,
): QuotePricing {
  const key = (snake: string, camelKey: string): unknown =>
    camel ? row[camelKey] : row[snake];

  const depositBps = key("deposit_bps", "depositBps");
  const depositAmount = key("deposit_amount", "depositAmount");

  return compact<QuotePricing>({
    pricesIncludeTax: key("prices_include_tax", "pricesIncludeTax") === true,
    discountBps: Number(key("discount_bps", "discountBps") ?? 0),
    discountAmount: moneyOf(
      key("discount_amount", "discountAmount") ?? "0",
      currency,
      "quote discountAmount",
    ),
    depositBps:
      depositBps === null || depositBps === undefined
        ? undefined
        : Number(depositBps),
    depositAmount:
      depositAmount === null || depositAmount === undefined
        ? undefined
        : moneyOf(depositAmount, currency, "quote depositAmount"),
    depositRequired: key("deposit_required", "depositRequired") === true,
    depositDue: moneyOf(
      key("deposit_due", "depositDue") ?? "0",
      currency,
      "quote depositDue",
    ),
  });
}

function responseOf(value: unknown): QuoteResponse {
  const row = recordOf(value, "quote response");

  return {
    status: enumOrThrow(row["status"], STATUSES, "quote status"),
    identifier: textOf(row["identifier"]),
    revision: Number(row["revision"] ?? 1),
  };
}

function versionSummaryOf(value: unknown): QuoteVersionSummary {
  const row = recordOf(value, "quote version");

  return compact<QuoteVersionSummary>({
    revision: Number(row["revision"]),
    total: moneyOf(row["total"], row["currency"], "quote version total"),
    publishedAt: requiredInstant(row["publishedAt"], "publishedAt"),
    publishedBy: optionalText(row["publishedBy"]),
  });
}

function quoteOf(value: unknown): Quote {
  const row = recordOf(value, "quote");
  const currency = textOf(row["currency"]);

  return compact<Quote>({
    id: textOf(row["id"]),
    organizationId: textOf(row["tenant_id"]),
    number: optionalBigintOf(row["number"], "quote number"),
    identifier: optionalText(row["identifier"]),
    revision: Number(row["revision"] ?? 1),
    title: textOf(row["title"]),
    company: refOf(row["company_type"], row["company_id"]),
    contact: refOf(row["contact_type"], row["contact_id"]),
    ownerId: optionalText(row["owner_id"]),
    currency,
    status: enumOrThrow(row["status"], STATUSES, "quote status"),
    validUntil: optionalPlainDateOf(row["valid_until"]),
    terms: optionalText(row["terms"]),
    note: optionalText(row["note"]),
    origin: refOf(row["origin_type"], row["origin_id"]),
    sentAt: optionalInstant(row["sent_at"]),
    viewedAt: optionalInstant(row["viewed_at"]),
    decidedAt: optionalInstant(row["decided_at"]),
    decidedBy: optionalText(row["decided_by"]),
    decisionNote: optionalText(row["decision_note"]),
    decidedUserId: optionalText(row["decider_id"]),
    decidedIp: optionalText(row["decided_ip"]),
    decidedUserAgent: optionalText(row["decided_user_agent"]),
    unpublishedChanges:
      typeof row["unpublished_changes"] === "boolean"
        ? row["unpublished_changes"]
        : undefined,
    pricing: pricingOf(row, currency, false),
    lines: recordsOf(row["lines"], "quote lines").map((line) =>
      quoteLineOf(line, currency),
    ),
    taxLines: recordsOf(row["taxLines"] ?? [], "quote tax lines").map((line) =>
      taxLineOf(line, currency),
    ),
    totals: totalsOf(row, false),
    // Rows from the module carry `fields`; an adopted table's rows carry
    // the app's columns next to the module's.
    fields: isRecord(row["fields"])
      ? row["fields"]
      : Object.fromEntries(
          Object.entries(row).filter(([key]) => !KNOWN.has(key)),
        ),
    createdAt: requiredInstant(row["created_at"], "createdAt"),
  });
}

function publicOf(value: unknown): PublicQuote {
  const row = recordOf(value, "public_quote");
  const currency = textOf(row["currency"]);

  return compact<PublicQuote>({
    identifier: textOf(row["identifier"]),
    revision: Number(row["revision"] ?? 1),
    title: textOf(row["title"]),
    status: enumOrThrow(row["status"], STATUSES, "quote status"),
    currency,
    validUntil: optionalPlainDateOf(row["validUntil"]),
    terms: optionalText(row["terms"]),
    pricing: pricingOf(row, currency, true),
    totals: totalsOf(
      { ...row, listTotal: row["listTotal"] ?? row["subtotal"] },
      true,
    ),
    lines: recordsOf(row["lines"], "quote lines").map((line) =>
      quoteLineOf(line, currency),
    ),
    taxLines: recordsOf(row["taxLines"] ?? [], "quote tax lines").map((line) =>
      taxLineOf(line, currency),
    ),
  });
}

/** The `actor` argument of a call, when one is given. */
const actorArg = (options: {
  readonly actor?: TransitionActor;
}): { readonly actor?: TransitionActor } =>
  options.actor === undefined ? {} : { actor: options.actor };

/**
 * The quotes block: quotes with lines, sections and optional lines, document
 * discounts and tax-inclusive prices, published versions, a public link and a
 * portal the customer answers through, expiry, and quotes made from deals.
 */
export function createQuotes<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: QuotesOptions<S>): Quotes<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "quote fields");

  const quote = <T extends { readonly fields: object }>(
    fn: string,
    args: Readonly<Record<string, unknown>>,
    then: (value: unknown) => T,
  ) => call(fn, args, then).andThen((row) => getFields(fields, row));

  const attrsOf = (
    input: QuoteInput<F>,
    checked: Readonly<Record<string, unknown>> | undefined,
  ): Record<string, unknown> => {
    const { fields: _fields, discountAmount, depositAmount, ...rest } = input;

    return {
      ...attrsArg(rest),
      ...(discountAmount === undefined
        ? {}
        : { discountAmount: amountText(discountAmount) }),
      ...(depositAmount === undefined
        ? {}
        : {
            depositAmount:
              depositAmount === null ? null : amountText(depositAmount),
          }),
      ...(checked === undefined ? {} : { fields: checked }),
    };
  };

  const quoteList = entityList<Quote, TenantOption>({
    entity: "quote",
    surface: quoteListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_quotes",
    rowOf: (row) => quoteOf(row),
  });

  const client: Quotes<F> = {
    create: ({ organizationId, input, lines, idempotencyKey }) => {
      const amounts = lineAmounts(lines ?? []);
      const invalid = amountsError(input.currency, amounts);

      if (invalid !== undefined) {
        return AsyncResult.err(invalid);
      }

      const currency = input.currency ?? amounts[0]?.currency;

      const withCurrency =
        currency === undefined ? input : { ...input, currency };

      return writeFields(fields, input.fields, (checked) => {
        const sent = {
          tenant: organizationId,
          attrs: attrsOf(withCurrency, checked),
          lines: lines === undefined ? null : lines.map(lineArg),
        };

        return idempotentCall({
          claims: options.idempotency,
          key: idempotencyKey,
          scope: organizationId,
          name: "create_quote",
          args: sent,
          run: () => call("create_quote", sent, (value) => value),
          decode: quoteOf,
        }).andThen((row) => getFields(fields, row));
      });
    },
    duplicate: ({ quote: source, title, input: overrides }) =>
      hooked.create({
        organizationId: source.organizationId,
        input: {
          currency: source.currency,
          ...(source.company === undefined ? {} : { company: source.company }),
          ...(source.contact === undefined ? {} : { contact: source.contact }),
          ...(source.ownerId === undefined ? {} : { ownerId: source.ownerId }),
          ...(source.terms === undefined ? {} : { terms: source.terms }),
          ...(source.note === undefined ? {} : { note: source.note }),
          pricesIncludeTax: source.pricing.pricesIncludeTax,
          discountBps: source.pricing.discountBps,
          discountAmount: source.pricing.discountAmount,
          ...(source.pricing.depositBps === undefined
            ? {}
            : { depositBps: source.pricing.depositBps }),
          ...(source.pricing.depositAmount === undefined
            ? {}
            : { depositAmount: source.pricing.depositAmount }),
          depositRequired: source.pricing.depositRequired,
          ...(Object.keys(source.fields).length === 0
            ? {}
            : { fields: source.fields }),
          ...overrides,
          title: title ?? overrides?.title ?? `${source.title} (copy)`,
        },
        lines: source.lines.map(
          ({ position: _position, versionLineId: _version, ...line }) => line,
        ),
      }),
    update: ({ quoteId, input }) =>
      input.currency !== undefined &&
      amountsError(input.currency, []) !== undefined
        ? AsyncResult.err(unknownCurrency(input.currency))
        : writeFields(fields, input.fields, (checked) =>
            quote(
              "update_quote",
              { quote: quoteId, attrs: attrsOf(input, checked) },
              quoteOf,
            ),
          ),
    setLines: ({ quoteId, lines }) => {
      const invalid = amountsError(undefined, lineAmounts(lines));

      return invalid === undefined
        ? call(
            "set_quote_lines",
            { parent: quoteId, lines: lines.map(lineArg) },
            (value) => totalsOf(recordOf(value, "set_quote_lines"), true),
          )
        : AsyncResult.err(invalid);
    },
    send: ({ quoteId, ...sendOptions }) =>
      call(
        "send_quote",
        { quote: quoteId, ...actorArg(sendOptions) },
        (value) => ({
          quote: quoteOf(value),
          token: textOf(recordOf(value, "send_quote")["token"]),
        }),
      ).andThen((sent) =>
        getFields(fields, sent.quote).map((parsed) => ({
          quote: parsed,
          token: sent.token,
        })),
      ),
    publish: ({ quoteId, ...publishOptions }) =>
      quote(
        "send_quote",
        { quote: quoteId, ...actorArg(publishOptions) },
        quoteOf,
      ),
    decide: ({ quoteId, decision, options: decide = {} }) =>
      writeFields(fields, decide.fields, (checked) =>
        quote(
          "decide_quote",
          {
            quote: quoteId,
            decision,
            note: decide.note ?? null,
            by: decide.by ?? null,
            selected: decide.selected ?? null,
            ...actorArg(decide),
            ...(checked === undefined ? {} : { fields: checked }),
          },
          quoteOf,
        ),
      ),
    revise: ({ quoteId, ...reviseOptions }) =>
      quote(
        "revise_quote",
        { quote: quoteId, ...actorArg(reviseOptions) },
        quoteOf,
      ),
    withdraw: ({ quoteId, options: withdrawOptions = {} }) =>
      quote(
        "withdraw_quote",
        {
          quote: quoteId,
          ...actorArg(withdrawOptions),
          ...(withdrawOptions.reason === undefined
            ? {}
            : { reason: withdrawOptions.reason }),
        },
        quoteOf,
      ),
    ...quoteVariants(call),
    ...quoteTerms(call),
    page: (page = {}) =>
      quoteList
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    facets: quoteList.facets,
    count: quoteList.count,
    // SAFETY: one row goes in, so one row comes out of the field read.
    get: (quoteId) =>
      call("get_quote", { quote: quoteId }, (value) => quoteOf(value))
        .andThen((row) => fields.rows([row]))
        .map(([first]) => first as Quote<F>),
    list: ({ subject, limit }) =>
      requireTenant(options.tenant).andThen((organizationId) =>
        call(
          "list_quotes_for_subject",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            page_size: limit ?? null,
          },
          (value) =>
            recordsOf(value, "list_quotes_for_subject").map((row) =>
              quoteOf(row),
            ),
        ).andThen(fields.rows),
      ),
    versions: (quoteId) =>
      call("quote_versions", { quote: quoteId }, (value) =>
        recordsOf(value, "quote versions").map(versionSummaryOf),
      ),
    version: ({ quoteId, revision }) =>
      call("quote_version", { quote: quoteId, revision }, (value) => {
        const row = recordOf(value, "quote version");

        return {
          revision: Number(row["revision"]),
          publishedAt: requiredInstant(row["publishedAt"], "publishedAt"),
          quote: quoteOf(row),
        };
      }).andThen((version) =>
        getFields(fields, version.quote).map((parsed) => ({
          ...version,
          quote: parsed,
        })),
      ),
    fromDeal: (dealId) => quote("quote_from_deal", { deal: dealId }, quoteOf),
    draftFromDeal: ({ dealId, title, validUntil, lines }) =>
      AsyncResult.from(async () => {
        const drafted = await hooked.fromDeal(dealId);

        if (
          !drafted.ok ||
          (title === undefined &&
            validUntil === undefined &&
            lines === undefined)
        ) {
          return drafted;
        }

        if (lines !== undefined) {
          const set = await hooked.setLines({
            quoteId: drafted.data.id,
            lines,
          });

          if (!set.ok) {
            return set;
          }
        }

        // `update` returns the whole quote, so it also reads the lines back.
        return hooked.update({
          quoteId: drafted.data.id,
          input: {
            ...(title === undefined ? {} : { title }),
            ...(validUntil === undefined ? {} : { validUntil }),
          },
        });
      }),
    view: (token) => call("public_quote", { token }, publicOf),
    respond: ({ token, decision, answer }) =>
      call(
        "respond_to_quote",
        {
          token,
          decision,
          name: answer.name,
          note: answer.note ?? null,
          selected: answer.selected ?? null,
        },
        responseOf,
      ),
    portalView: ({ quoteId, ...viewOptions }) =>
      call(
        "portal_quote",
        { quote: quoteId, ...actorArg(viewOptions) },
        publicOf,
      ),
    portalRespond: ({ quoteId, decision, answer = {} }) =>
      call(
        "respond_to_portal_quote",
        {
          quote: quoteId,
          decision,
          name: answer.name ?? null,
          note: answer.note ?? null,
          selected: answer.selected ?? null,
        },
        responseOf,
      ),
    expire: () => call("expire_quotes", {}, (value) => Number(value ?? 0)),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Quotes<F> = withBlockHooks(client, options.hooks, {
    block: "quotes",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}

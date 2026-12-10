import type { Money } from "../../commerce/money.ts";
import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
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
import type { DealBoard } from "../../sql/modules/deals-reads.ts";
import type { DealForecast } from "../deal-forecast.ts";
import type { RecordRef } from "../sales-shared.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { isCurrency, isMoney } from "../../commerce/money.ts";
import { blockFields } from "../../core/block-fields.ts";
import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { decodeRead } from "../../core/read-type.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { DEAL_BOARD_RESULT as BOARD } from "../../sql/modules/deals-reads.ts";
import { forecastOf } from "../deal-forecast.ts";
import {
  amountsError,
  amountText,
  currencyMismatch,
  moneyOf,
  optionalAmountText,
  unknownCurrency,
} from "../money-codec.ts";
import { lineArg, totalsOf } from "../sales-lines.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
  bigintOf,
} from "../shared.ts";
import { strictChanges } from "../strict-changes.ts";
import { dealListSurface } from "./lists.ts";

/** How a rep calls a deal for the period. `undefined` is "not called". */
export type ForecastCategory = "commit" | "best_case" | "pipeline" | "omit";

export type DealOutcome = "open" | "won" | "lost";

const OUTCOMES: readonly DealOutcome[] = ["open", "won", "lost"];

const FORECASTS: readonly ForecastCategory[] = [
  "commit",
  "best_case",
  "pipeline",
  "omit",
];

/** A record a deal points at: its company or a contact. */
export interface DealParty {
  readonly type: string;
  readonly id: string;
}

export interface DealContact extends DealParty {
  readonly role?: string;
  readonly primary: boolean;
}

/** A deal. `F` types the extra columns the `fields` schema describes. */
export interface Deal<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly number: bigint;
  /** `DEAL-4821`, or the numbering format. */
  readonly identifier: string;
  readonly name: string;
  readonly company?: DealParty;
  readonly ownerId?: string;
  /** `new_logo`, `expansion`, `renewal` or a configured motion. */
  readonly motion?: string;
  /** `hot`, `warm`, `cold` or a configured priority. */
  readonly priority?: string;
  readonly product?: string;
  readonly seats?: number;
  readonly amount: Money;
  /** The revenue the account already brings, for an expansion. */
  readonly existingAmount: Money;
  /** The deal's currency, which every amount on it shares. */
  readonly currency: string;
  readonly valuePeriod: "one_time" | "monthly" | "annual";
  /** `line_items` keeps the amount equal to the lines' subtotal. */
  readonly amountSource: "manual" | "line_items";
  readonly pipelineId?: string;
  readonly stageId?: string;
  readonly stageEnteredAt?: Temporal.Instant;
  readonly outcome: DealOutcome;
  /** The deal's own win probability; the stage's applies without it. */
  readonly probability?: number;
  readonly forecast?: ForecastCategory;
  readonly openedOn: Temporal.PlainDate;
  readonly closeOn: Temporal.PlainDate;
  /** The first close date, set the first time the close date moved later. */
  readonly slippedFrom?: Temporal.PlainDate;
  /** How often the close date moved later. */
  readonly pushCount: number;
  readonly closedAt?: Temporal.Instant;
  readonly nextStep?: string;
  readonly nextAt?: Temporal.Instant;
  readonly nextKind?: string;
  readonly flags: readonly string[];
  readonly source?: string;
  readonly note?: string;
  readonly lostReason?: string;
  /** A locked deal takes only its note. */
  readonly locked: boolean;
  readonly rank: string;
  readonly totals: DealTotals;
  readonly contacts: readonly DealContact[];
  readonly members: readonly {
    readonly userId: string;
    readonly role?: string;
  }[];
  /**
   * The app's extra columns (the columns the app's schema files add), by column
   * name.
   */
  readonly fields: Readonly<Record<string, unknown>> & F;
  readonly archived: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** Line totals in the deal's currency: list, discount, subtotal, tax and total. */
export interface DealTotals {
  readonly listTotal: Money;
  readonly discountTotal: Money;
  readonly subtotal: Money;
  readonly taxTotal: Money;
  readonly total: Money;
}

export interface DealInput<F extends object = Record<never, never>> {
  readonly name: string;
  readonly closeOn: Temporal.PlainDate;
  readonly amount?: Money;
  /** Defaults to the amounts' currency, then `EUR`. */
  readonly currency?: string;
  readonly company?: DealParty;
  readonly ownerId?: string;
  readonly motion?: string;
  readonly priority?: string;
  readonly product?: string;
  readonly seats?: number;
  readonly existingAmount?: Money;
  readonly valuePeriod?: Deal["valuePeriod"];
  readonly pipelineId?: string;
  readonly stageId?: string;
  readonly probability?: number;
  readonly forecast?: ForecastCategory;
  readonly nextStep?: string;
  readonly nextAt?: Temporal.Instant;
  readonly nextKind?: string;
  readonly flags?: readonly string[];
  readonly source?: string;
  readonly note?: string;
  /** Values for the extra columns, by column name. */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

/** The fields `update` writes, the shape of a grid cell edit. */
export type DealField =
  | "name"
  | "motion"
  | "priority"
  | "ownerId"
  | "product"
  | "seats"
  | "amount"
  | "existingAmount"
  | "currency"
  | "valuePeriod"
  | "amountSource"
  | "stageId"
  | "probability"
  | "forecast"
  | "closeOn"
  | "nextStep"
  | "nextAt"
  | "nextKind"
  | "flags"
  | "source"
  | "note"
  | "lostReason"
  | "company";

/** One cell edit: a field above, or an extra column by name. `null` clears it. */
export interface DealChange {
  readonly dealId: string;
  /**
   * The deal's `updatedAt` as you read it. The change is refused with a
   * `STALE_WRITE` conflict when the deal changed since.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  readonly field: DealField | (string & {});
  readonly value: unknown;
}

export interface DealChangeResult {
  readonly accepted: readonly {
    readonly dealId: string;
    readonly field: string;
  }[];
  /** Each refused change, with the error hint and message. Others still applied. */
  readonly rejected: readonly {
    readonly dealId: string;
    readonly field: string;
    readonly hint?: string;
    readonly reason: string;
  }[];
}

/** A line of a deal, in the deal's currency. */
export interface DealLineInput {
  readonly description: string;
  readonly quantity?: number;
  readonly unitAmount: Money;
  readonly discountBps?: number;
  readonly taxRateBps?: number;
  readonly taxCode?: string;
  readonly product?: DealParty;
}

export type { DealForecast } from "../deal-forecast.ts";

/** The checks a forecast review runs on an open deal. */
export interface DealHealth {
  readonly dealId: string;
  readonly identifier: string;
  readonly name: string;
  readonly daysInStage: number;
  readonly rotting: boolean;
  /** The close date moved later or passed. */
  readonly slipped: boolean;
  readonly noNextStep: boolean;
  readonly overdue: boolean;
}

/** `F` types the deals' extra columns, from the `fields` schema. */
export type { DealBoard };

export interface Deals<F extends object = Record<never, never>> {
  /**
   * The deals that name a record as their company or one of their contacts,
   * newest first, at most `limit` (default 50, up to 200). Archived deals stay
   * out. The organization comes from `options.tenant` (without it the call
   * fails with `TENANT_REQUIRED`).
   */
  list(input: {
    subject: RecordRef;
    limit?: number | undefined;
  }): AsyncResult<readonly Deal<F>[]>;
  /**
   * One keyset page of the organization's deals, newest first. `filters` takes
   * `pipelineId`, `stageId`, `outcome`, `ownerId`, `motion`, `priority`,
   * `forecast`, `currency` and `companyId` as lists; `q` searches the name and
   * identifier. It runs as the caller, so row level security decides which
   * deals show. The organization comes from `organizationId` or
   * `options.tenant`.
   */
  page(options?: PageOptions & TenantOption): AsyncResult<ListPage<Deal<F>>>;
  /** The values of each facet and how many deals hold each. */
  facets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many deals match the page's filters. */
  count(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One deal by id, or a `not_found` error. */
  get(dealId: string): AsyncResult<Deal<F>>;
  create(input: {
    organizationId: string;
    input: DealInput<F>;
    contacts?: readonly DealContact[] | undefined;
    /** Makes a retry return the first result (`idempotency` option). */
    idempotencyKey?: string | undefined;
  }): AsyncResult<Deal<F>>;
  /**
   * Applies cell edits; a refused change leaves the others applied. With
   * `strict`, the first refused change comes back as the error, with its hint
   * as the code, instead of a `rejected` entry.
   */
  update(input: {
    changes: readonly DealChange[];
    strict?: boolean | undefined;
  }): AsyncResult<DealChangeResult>;
  /**
   * Moves the deal to `stageId` and returns the refusal as the error. It is
   * `update` with one `stageId` change and `strict`, so the `update` hooks see
   * the move.
   */
  moveStage(input: { dealId: string; stageId: string }): AsyncResult<true>;
  /** Moves the deal to its pipeline's won stage. `note` is the closing note. */
  win(input: {
    dealId: string;
    note?: string | undefined;
  }): AsyncResult<Deal<F>>;
  /** Moves the deal to its pipeline's lost stage. */
  lose(input: {
    dealId: string;
    reason?: string | undefined;
  }): AsyncResult<Deal<F>>;
  /** Opens a closed deal again, in `stageId` or the first open stage. */
  reopen(input: {
    dealId: string;
    stageId?: string | undefined;
  }): AsyncResult<Deal<F>>;
  setContacts(input: {
    dealId: string;
    contacts: readonly DealContact[];
  }): AsyncResult<number>;
  /** Replaces the deal team; each member watches the deal. */
  setMembers(input: {
    dealId: string;
    members: readonly { readonly userId: string; readonly role?: string }[];
  }): AsyncResult<number>;
  setLines(input: {
    dealId: string;
    lines: readonly DealLineInput[];
  }): AsyncResult<DealTotals>;
  archive(input: {
    dealId: string;
    archived?: boolean | undefined;
  }): AsyncResult<boolean>;
  /** Brings an archived deal back and records `deal.restored`. */
  restore(dealId: string): AsyncResult<boolean>;
  /**
   * Hard-deletes a deal and records `deal.purged`. Needs `permissions.purge`
   * (`manage` unless the app names one), or the deal's owner (ADR 1293).
   */
  purge(dealId: string): AsyncResult<boolean>;
  /**
   * Deprecated: the old name of `purge`. It records `deal.purged` and the old
   * `deal.deleted`, and goes in the next minor release.
   *
   * @deprecated Use `purge`.
   */
  remove(dealId: string): AsyncResult<boolean>;
  forecast(input: {
    organizationId: string;
    period: {
      readonly since: Temporal.PlainDate;
      readonly until: Temporal.PlainDate;
      readonly currency: string;
      /** In `currency`. */
      readonly target?: Money;
      readonly pipelineId?: string;
      readonly ownerId?: string;
    };
  }): AsyncResult<DealForecast>;
  health(pipelineId: string): AsyncResult<DealHealth[]>;
  /**
   * A pipeline's stages with their deals, totals and weighted forecast, in one
   * call.
   */
  board(args: { pipelineId: string }): AsyncResult<DealBoard>;
}

export interface DealsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  readonly schema?: string;
  /**
   * A Standard Schema for the deals' extra columns (columns the app's schema
   * files add to the table), keyed by column name. It types and parses `fields`
   * on reads and validates them on writes.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Deals<FieldsOf<S>>>>;
  readonly logger?: Logger;
  /** Claims `create({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly mappers?: readonly ErrorMapper[];
}

/** The fields `update` writes, by name: any other field is an extra column. */
const BUILT_IN: ReadonlySet<string> = new Set<DealField>([
  "name",
  "motion",
  "priority",
  "ownerId",
  "product",
  "seats",
  "amount",
  "existingAmount",
  "currency",
  "valuePeriod",
  "amountSource",
  "stageId",
  "probability",
  "forecast",
  "closeOn",
  "nextStep",
  "nextAt",
  "nextKind",
  "flags",
  "source",
  "note",
  "lostReason",
  "company",
]);

const KNOWN = new Set([
  "id",
  "tenant_id",
  "number",
  "identifier",
  "name",
  "company_type",
  "company_id",
  "motion",
  "priority",
  "owner_id",
  "product",
  "seats",
  "amount",
  "existing_amount",
  "currency",
  "value_period",
  "amount_source",
  "pipeline_id",
  "stage_id",
  "stage_entered_at",
  "outcome",
  "probability",
  "forecast_category",
  "opened_on",
  "expected_close_on",
  "slipped_from",
  "push_count",
  "closed_at",
  "next_step",
  "next_at",
  "next_kind",
  "flags",
  "source",
  "note",
  "lost_reason",
  "locked",
  "rank",
  "archived_at",
  "created_by",
  "created_at",
  "updated_at",
  "list_total",
  "discount_total",
  "subtotal",
  "tax_total",
  "total",
  "contacts",
  "members",
]);

const num = (value: unknown): number | undefined =>
  typeof value === "number" ? value : undefined;

/** `T` with every optional property allowed to be `undefined`. */
type Loose<T> = { [K in keyof T]: T[K] | undefined };

/** Drops the `undefined` properties, which `exactOptionalPropertyTypes` refuses. */
function compact<T extends object>(value: Loose<T>): T {
  // SAFETY: what is left after dropping undefined keys has the shape of T.
  return Object.fromEntries(
    Object.entries(value).filter(([, item]) => item !== undefined),
  ) as T;
}

function dealOf(value: unknown): Deal {
  const row = recordOf(value, "deal");
  const companyType = optionalText(row["company_type"]);
  const companyId = optionalText(row["company_id"]);
  const forecast = optionalText(row["forecast_category"]);

  return compact<Deal>({
    id: textOf(row["id"]),
    organizationId: textOf(row["tenant_id"]),
    number: bigintOf(row["number"], "deal number"),
    identifier: textOf(row["identifier"]),
    name: textOf(row["name"]),
    company:
      companyType === undefined || companyId === undefined
        ? undefined
        : { type: companyType, id: companyId },
    ownerId: optionalText(row["owner_id"]),
    motion: optionalText(row["motion"]),
    priority: optionalText(row["priority"]),
    product: optionalText(row["product"]),
    seats: num(row["seats"]),
    amount: moneyOf(row["amount"], row["currency"], "deal amount"),
    existingAmount: moneyOf(
      row["existing_amount"],
      row["currency"],
      "deal existingAmount",
    ),
    currency: textOf(row["currency"]),
    valuePeriod: enumOrThrow(
      row["value_period"],
      ["one_time", "monthly", "annual"] as const,
      "deal value period",
    ),
    amountSource: enumOrThrow(
      row["amount_source"],
      ["manual", "line_items"] as const,
      "deal amount source",
    ),
    pipelineId: optionalText(row["pipeline_id"]),
    stageId: optionalText(row["stage_id"]),
    stageEnteredAt: optionalInstant(row["stage_entered_at"]),
    outcome: enumOrThrow(row["outcome"], OUTCOMES, "deal outcome"),
    probability: num(row["probability"]),
    forecast:
      forecast === undefined
        ? undefined
        : enumOrThrow(forecast, FORECASTS, "deal forecast"),
    openedOn:
      optionalPlainDateOf(row["opened_on"]) ??
      temporal().PlainDate.from("1970-01-01"),
    closeOn:
      optionalPlainDateOf(row["expected_close_on"]) ??
      temporal().PlainDate.from("1970-01-01"),
    slippedFrom: optionalPlainDateOf(row["slipped_from"]),
    pushCount: num(row["push_count"]) ?? 0,
    closedAt: optionalInstant(row["closed_at"]),
    nextStep: optionalText(row["next_step"]),
    nextAt: optionalInstant(row["next_at"]),
    nextKind: optionalText(row["next_kind"]),
    flags: Array.isArray(row["flags"]) ? row["flags"].map(String) : [],
    source: optionalText(row["source"]),
    note: optionalText(row["note"]),
    lostReason: optionalText(row["lost_reason"]),
    locked: row["locked"] === true,
    rank: textOf(row["rank"]),
    totals: totalsOf(row, false),
    contacts: recordsOf(row["contacts"], "deal contacts").map((contact) =>
      compact<DealContact>({
        type: textOf(contact["type"]),
        id: textOf(contact["id"]),
        role: optionalText(contact["role"]),
        primary: contact["primary"] === true,
      }),
    ),
    members: recordsOf(row["members"], "deal members").map((member) =>
      compact<Deal["members"][number]>({
        userId: textOf(member["userId"]),
        role: optionalText(member["role"]),
      }),
    ),
    fields: Object.fromEntries(
      Object.entries(row).filter(([key]) => !KNOWN.has(key)),
    ),
    archived: row["archived_at"] !== null && row["archived_at"] !== undefined,
    createdAt: requiredInstant(row["created_at"], "createdAt"),
    updatedAt: requiredInstant(row["updated_at"], "updatedAt"),
  });
}

/**
 * A value as the database reads it: dates as ISO, bigints and the minor units
 * of a `Money` as text.
 */
function valueArg(value: unknown): unknown {
  if (typeof value === "bigint") {
    return value.toString();
  }

  if (isMoney(value)) {
    return amountText(value);
  }

  if (
    value instanceof temporal().Instant ||
    value instanceof temporal().PlainDate
  ) {
    return value.toString();
  }

  return value;
}

/**
 * The deals block: deals on pipelines, with batched cell edits that reject per
 * change, won and lost through the pipeline's stages, contacts, a team, line
 * items, the forecast call and the review checks.
 */
export function createDeals<S extends StandardSchemaV1 | undefined = undefined>(
  options: DealsOptions<S>,
): Deals<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "deal fields");

  const parsed = (deal: Deal): AsyncResult<Deal<F>> =>
    AsyncResult.from(() => fields.read(deal.fields)).map((value) => ({
      ...deal,
      fields: value,
    }));

  const dealList = entityList<Deal, TenantOption>({
    entity: "deal",
    surface: dealListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_deals",
    rowOf: (row) => dealOf(row),
  });

  const client: Deals<F> = {
    page: (page = {}) =>
      dealList
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    facets: dealList.facets,
    count: dealList.count,
    // SAFETY: one row goes in, so one row comes out of the field read.
    get: (dealId) =>
      call("get_deal", { deal: dealId }, (value) => dealOf(value))
        .andThen((row) => fields.rows([row]))
        .map(([first]) => first as Deal<F>),
    create: ({ organizationId, input, contacts, idempotencyKey }) => {
      const { fields: extra, ...rest } = input;

      const invalid = amountsError(input.currency, [
        input.amount,
        input.existingAmount,
      ]);

      if (invalid !== undefined) {
        return AsyncResult.err(invalid);
      }

      const currency =
        input.currency ??
        input.amount?.currency ??
        input.existingAmount?.currency;

      return AsyncResult.from(() => fields.write({ ...extra }))
        .andThen((valid) => {
          const sent = {
            tenant: organizationId,
            attrs: Object.fromEntries(
              Object.entries({
                ...rest,
                ...(currency === undefined ? {} : { currency }),
                ...valid,
              }).map(([key, value]) => [key, valueArg(value)]),
            ),
            contacts:
              contacts === undefined
                ? null
                : contacts.map((contact) => ({ ...contact })),
          };

          return idempotentCall({
            claims: options.idempotency,
            key: idempotencyKey,
            scope: organizationId,
            name: "create_deal",
            args: sent,
            run: () => call("create_deal", sent, (value) => value),
            decode: dealOf,
          });
        })
        .andThen(parsed);
    },
    update: ({ changes, strict }) =>
      AsyncResult.from(async () => {
        for (const change of changes) {
          if (
            change.field === "currency" &&
            typeof change.value === "string" &&
            !isCurrency(change.value)
          ) {
            return err(unknownCurrency(change.value));
          }

          if (BUILT_IN.has(change.field)) {
            continue;
          }

          const valid = await fields.write({ [change.field]: change.value });

          if (!valid.ok) {
            return valid;
          }
        }

        return ok(changes);
      }).andThen((checked) =>
        call(
          "update_deals",
          {
            changes: checked.map((change) => ({
              dealId: change.dealId,
              field: change.field,
              ...(change.expectedVersion === undefined
                ? {}
                : { expectedVersion: change.expectedVersion.toString() }),
              value: isMoney(change.value)
                ? {
                    amount: amountText(change.value),
                    currency: change.value.currency,
                  }
                : valueArg(change.value),
            })),
          },
          (value) => {
            const row = recordOf(value, "update_deals");

            return {
              accepted: recordsOf(row["accepted"], "accepted").map((item) => ({
                dealId: textOf(item["dealId"]),
                field: textOf(item["field"]),
              })),
              rejected: recordsOf(row["rejected"], "rejected").map((item) =>
                compact<DealChangeResult["rejected"][number]>({
                  dealId: textOf(item["dealId"]),
                  field: textOf(item["field"]),
                  hint: optionalText(item["hint"]),
                  reason: textOf(item["reason"]),
                }),
              ),
            };
          },
        ).andThen((result) => strictChanges(result, strict)),
      ),
    moveStage: ({ dealId, stageId }) =>
      hooked
        .update({
          changes: [{ dealId, field: "stageId", value: stageId }],
          strict: true,
        })
        .map(() => true as const),
    win: ({ dealId, note }) =>
      call(
        "close_deal",
        { deal: dealId, outcome: "won", reason: note ?? null },
        dealOf,
      ).andThen(parsed),
    lose: ({ dealId, reason }) =>
      call(
        "close_deal",
        { deal: dealId, outcome: "lost", reason: reason ?? null },
        dealOf,
      ).andThen(parsed),
    reopen: ({ dealId, stageId }) =>
      call(
        "reopen_deal",
        { deal: dealId, stage: stageId ?? null },
        dealOf,
      ).andThen(parsed),
    setContacts: ({ dealId, contacts }) =>
      call(
        "set_deal_contacts",
        { deal: dealId, contacts: contacts.map((contact) => ({ ...contact })) },
        (value) => num(value) ?? 0,
      ),
    setMembers: ({ dealId, members }) =>
      call(
        "set_deal_members",
        { deal: dealId, members: members.map((member) => ({ ...member })) },
        (value) => num(value) ?? 0,
      ),
    setLines: ({ dealId, lines }) => {
      const invalid = currencyMismatch(
        undefined,
        lines.map((line) => line.unitAmount),
      );

      return invalid === undefined
        ? call(
            "set_deal_lines",
            { parent: dealId, lines: lines.map(lineArg) },
            (value) => totalsOf(recordOf(value, "set_deal_lines"), true),
          )
        : AsyncResult.err(invalid);
    },
    archive: ({ dealId, archived = true }) =>
      call(
        "archive_deal",
        { deal: dealId, archived },
        (value) => value === true,
      ),
    restore: (dealId) =>
      call(
        "archive_deal",
        { deal: dealId, archived: false },
        (value) => value === true,
      ),
    purge: (dealId) =>
      call("purge_deal", { deal: dealId }, (value) => value === true),
    // oxlint-disable-next-line typescript/no-deprecated -- implements the deprecated alias of `purge`.
    remove: (dealId) =>
      call("delete_deal", { deal: dealId }, (value) => value === true),
    forecast: ({ organizationId, period }) => {
      const invalid = amountsError(period.currency, [period.target]);

      return invalid === undefined
        ? call(
            "deal_forecast",
            {
              tenant: organizationId,
              pipeline: period.pipelineId ?? null,
              since: period.since.toString(),
              until: period.until.toString(),
              currency: period.currency,
              target: optionalAmountText(period.target),
              owner: period.ownerId ?? null,
            },
            (value) => forecastOf(value),
          )
        : AsyncResult.err(invalid);
    },
    list: ({ subject, limit }) =>
      requireTenant(options.tenant).andThen((organizationId) =>
        call(
          "list_deals_for_subject",
          {
            tenant: organizationId,
            subject_type: subject.type,
            subject_id: subject.id,
            page_size: limit ?? null,
          },
          (value) =>
            recordsOf(value, "list_deals_for_subject").map((row) =>
              dealOf(row),
            ),
        ).andThen(fields.rows),
      ),
    board: ({ pipelineId }) =>
      call("deal_board", { pipeline: pipelineId }, (value) =>
        decodeRead<DealBoard>(BOARD, value, "deal_board"),
      ),
    health: (pipelineId) =>
      call("deal_health", { pipeline: pipelineId }, (value) =>
        recordsOf(value, "deal_health").map((row) => ({
          dealId: textOf(row["dealId"]),
          identifier: textOf(row["identifier"]),
          name: textOf(row["name"]),
          daysInStage: num(row["daysInStage"]) ?? 0,
          rotting: row["rotting"] === true,
          slipped: row["slipped"] === true,
          noNextStep: row["noNextStep"] === true,
          overdue: row["overdue"] === true,
        })),
      ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Deals<F> = withBlockHooks(client, options.hooks, {
    block: "deals",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}

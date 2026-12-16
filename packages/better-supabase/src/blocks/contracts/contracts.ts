import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions, RecordRef } from "../shared.ts";
import type {
  ContractCoverage,
  CoverageInput,
  CoverageStatus,
  Entitlement,
  EntitlementPrice,
  EntitlementPriceQuery,
  EntitlementQuery,
} from "./coverage.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { optionalRecordRefOf } from "../../core/block-subjects.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { temporal } from "../../core/temporal-required.ts";
import { amountText, optionalMoneyOf } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import {
  coverageAttrs,
  coverageOf,
  entitlementOf,
  priceOf,
} from "./coverage.ts";
import { contractListSurface, obligationListSurface } from "./lists.ts";

export interface ContractsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the contract's extra columns (columns the app's
   * schema files add to the table), keyed by database name. It types and parses
   * them on reads, and validates them on `create` and `update`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Contracts<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

export type ContractStatus =
  | "draft"
  | "in_review"
  | "out_for_signature"
  | "active"
  | "expired"
  | "terminated";

/**
 * A step in the contract lifecycle. `submit` and `return` need
 * `contracts.write`; the others need `contracts.manage`.
 */
export type ContractAction =
  | "submit"
  | "return"
  | "activate"
  | "recall"
  | "terminate";

/** A contract. `F` types the extra columns the `fields` schema describes. */
export interface Contract<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly title: string;
  readonly description?: string;
  /** The other party: a registered subject, such as a party. */
  readonly counterparty?: RecordRef;
  readonly ownerId?: string;
  readonly status: ContractStatus;
  readonly value?: Money;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
  readonly autoRenew: boolean;
  /** How far an auto-renewal moves `endsOn`. */
  readonly renewalMonths: number;
  /** How many days before `endsOn` notice to cancel is due. */
  readonly noticeDays: number;
  /** `endsOn` less `noticeDays`: when the renewal reminder fires. */
  readonly noticeDeadline?: Temporal.PlainDate;
  readonly renewedCount: number;
  /** The signatures block request while it is out for signature. */
  readonly signatureRequestId?: string;
  readonly signedAt?: Temporal.Instant;
  readonly terminatedAt?: Temporal.Instant;
  readonly terminationReason?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface ContractInput<F extends object = Record<never, never>> {
  readonly title: string;
  readonly description?: string;
  readonly counterparty?: RecordRef;
  /** Default: the caller. */
  readonly ownerId?: string;
  readonly value?: Money;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
  /** Default `false`. */
  readonly autoRenew?: boolean;
  /** Default 12. */
  readonly renewalMonths?: number;
  /** Default 30. */
  readonly noticeDays?: number;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

/**
 * What `update` changes; a key left out keeps its value. An active contract
 * takes `description`, `ownerId` and the renewal terms only.
 */
export type ContractChanges<F extends object = Record<never, never>> = Partial<
  ContractInput<F>
>;

export interface ContractListOptions {
  readonly status?: ContractStatus;
  readonly counterparty?: RecordRef;
  readonly ownerId?: string;
  /** Active contracts whose notice deadline is on or before this date. */
  readonly renewingBefore?: Temporal.PlainDate;
  /** The `createdAt` of the last contract of the previous page. */
  readonly before?: Temporal.Instant;
  /**
   * The previous page's last id, with `before`, so rows that share its time are
   * neither skipped nor repeated.
   */
  readonly beforeId?: string;
  readonly pageSize?: number;
}

export interface ContractSignatureInput {
  /** Members who sign. */
  readonly signers: readonly string[];
  /** Default `parallel`. */
  readonly signOrder?: "parallel" | "sequential";
  readonly message?: string;
}

export type ObligationStatus = "open" | "done" | "waived";

/** Something a party owes under a contract, with a due date and an owner. */
export interface ContractObligation {
  readonly id: string;
  readonly organizationId: string;
  readonly contractId: string;
  readonly title: string;
  readonly description?: string;
  readonly dueOn?: Temporal.PlainDate;
  readonly ownerId?: string;
  readonly status: ObligationStatus;
  /** Open and past its due date. */
  readonly overdue: boolean;
  readonly completedAt?: Temporal.Instant;
  readonly completedBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface ObligationInput {
  readonly title: string;
  readonly description?: string;
  readonly dueOn?: Temporal.PlainDate;
  readonly ownerId?: string;
  /** Changes this obligation instead of adding one. */
  readonly obligationId?: string;
}

export interface ContractRenewals {
  readonly renewed: number;
  readonly expired: number;
}

export interface Contracts<F extends object = Record<never, never>> {
  /**
   * Whether a job for a customer on an asset is covered, by what and with which
   * response policy. The winner is the eligible coverage with the lowest
   * priority number; ties go to a coverage on the asset itself, then the
   * cheaper price rule, then the latest start. The warning is `none`,
   * `expired`, `outside_hours` or `not_covered`, and it never blocks. Needs
   * `contracts.read`.
   */
  resolveEntitlement(query: EntitlementQuery): AsyncResult<Entitlement>;
  /**
   * Prices a job line against its entitlement: included lines cost nothing,
   * discounts and the contract rate apply, and an uncovered line keeps its list
   * price. `override` needs `contracts.override` and is audited. Needs
   * `contracts.read`.
   */
  entitlementPrice(query: EntitlementPriceQuery): AsyncResult<EntitlementPrice>;
  /** Saves a draft coverage, or changes `coverageId`. Needs `contracts.write`. */
  saveCoverage(input: {
    organizationId: string;
    input: CoverageInput;
    coverageId?: string;
  }): AsyncResult<ContractCoverage>;
  /** Copies an approved or active coverage into the next draft version. */
  reviseCoverage(coverageId: string): AsyncResult<ContractCoverage>;
  /** Approves a draft. Needs `contracts.revise`. */
  approveCoverage(coverageId: string): AsyncResult<ContractCoverage>;
  /**
   * Activates an approved coverage and retires the one it replaces. Needs
   * `contracts.revise`.
   */
  activateCoverage(coverageId: string): AsyncResult<ContractCoverage>;
  /**
   * Starts a warranty of `months` on an asset, replacing its active warranty.
   * Needs `contracts.manage`.
   */
  grantWarranty(input: {
    organizationId: string;
    assetId: string;
    months: number;
    startsOn?: Temporal.PlainDate;
    slaPolicyId?: string;
    label?: string;
  }): AsyncResult<ContractCoverage>;
  /** The coverages of a contract or asset, newest first. Needs `contracts.read`. */
  coverages(input: {
    organizationId: string;
    contractId?: string;
    assetId?: string;
    status?: CoverageStatus;
    pageSize?: number;
  }): AsyncResult<readonly ContractCoverage[]>;
  /** Creates a draft. Needs `contracts.write`. */
  create(input: {
    organizationId: string;
    input: ContractInput<F>;
  }): AsyncResult<Contract<F>>;
  /**
   * A draft from an accepted quote, with its title, customer and total; `input`
   * overrides any of them. A second call returns the contract that exists. With
   * the quotes and document-links blocks. Needs `contracts.write` and
   * `quotes.read`.
   */
  fromQuote(input: {
    quoteId: string;
    input?: Partial<Omit<ContractInput<F>, "fields">> | undefined;
  }): AsyncResult<Contract<F>>;
  /** Needs `contracts.write`; fails with `CONTRACT_LOCKED` past review. */
  update(input: {
    contractId: string;
    changes: ContractChanges<F>;
  }): AsyncResult<Contract<F>>;
  /** Moves the contract one step through its lifecycle. */
  transition(input: {
    contractId: string;
    action: ContractAction;
    reason?: string | undefined;
  }): AsyncResult<Contract<F>>;
  /**
   * Freezes the contract as a version and opens a signature request on it.
   * Signing completes it to `active`; a decline returns it to review.
   */
  sendForSignature(input: {
    contractId: string;
    input: ContractSignatureInput;
  }): AsyncResult<Contract<F>>;
  /** One contract by id, or a `not_found` error. */
  get(contractId: string): AsyncResult<Contract<F>>;
  /**
   * One keyset page of the organization's contracts, newest first. It runs as
   * the caller. `filters` takes `status`, `ownerId`, `counterpartyType` and
   * `counterpartyId` as lists and `renewingBefore` as a date; `q` searches the
   * title and description.
   */
  page(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Contract<F>>>;
  /**
   * The values of each facet (`status`, `ownerId`) and how many contracts hold
   * each.
   */
  facets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many contracts match the page's filters. */
  count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /**
   * Newest first.
   *
   * A capped convenience; `page` pages by keyset (ADR 1077).
   */
  list(
    input: { organizationId: string } & ContractListOptions,
  ): AsyncResult<readonly Contract<F>[]>;
  /** The contracts with a counterparty, in every organization the caller reads. */
  forCounterparty(
    input: { counterparty: RecordRef } & Omit<
      ContractListOptions,
      "counterparty"
    >,
  ): AsyncResult<readonly Contract<F>[]>;
  /**
   * Renews the auto-renewing active contracts past their end date and expires
   * the rest. Service role only; run it daily.
   */
  runRenewals(asOf?: Temporal.PlainDate): AsyncResult<ContractRenewals>;
  /** Needs `contracts.write`. */
  saveObligation(input: {
    contractId: string;
    input: ObligationInput;
  }): AsyncResult<ContractObligation>;
  /** Needs `contracts.write`, or being the obligation's owner. */
  setObligationStatus(input: {
    obligationId: string;
    status: ObligationStatus;
  }): AsyncResult<ContractObligation>;
  deleteObligation(obligationId: string): AsyncResult<ContractObligation>;
  /**
   * One keyset page of the organization's obligations, the earliest due first.
   * `filters` takes `contractId`, `ownerId` and `status` as lists and
   * `dueBefore` as a date; `q` searches the title and description.
   */
  obligationPage(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<ContractObligation>>;
  /** The values of each facet (`status`, `contractId`) and their counts. */
  obligationFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many obligations match the page's filters. */
  obligationCount(
    options: CountOptions & RequiredTenantOption,
  ): AsyncResult<Count>;
}

const STATUSES: readonly ContractStatus[] = [
  "draft",
  "in_review",
  "out_for_signature",
  "active",
  "expired",
  "terminated",
];

const OBLIGATION_STATUSES: readonly ObligationStatus[] = [
  "open",
  "done",
  "waived",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const optionalDate = (value: unknown): Temporal.PlainDate | undefined =>
  typeof value === "string" && value !== ""
    ? temporal().PlainDate.from(value)
    : undefined;

const numberOf = (value: unknown): number =>
  typeof value === "number" ? value : Number(value ?? 0);

function contractOf(value: unknown, fn: string): Contract {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    title: textOf(row["title"]),
    status: enumOrThrow(row["status"], STATUSES, "contract status"),
    autoRenew: row["autoRenew"] === true,
    renewalMonths: numberOf(row["renewalMonths"]),
    noticeDays: numberOf(row["noticeDays"]),
    renewedCount: numberOf(row["renewedCount"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("description", optionalText(row["description"])),
    ...optional(
      "counterparty",
      optionalRecordRefOf(row["counterpartyType"], row["counterpartyId"]),
    ),
    ...optional("ownerId", optionalText(row["ownerId"])),
    ...optional(
      "value",
      optionalMoneyOf(row["value"], row["currency"], "contract value"),
    ),
    ...optional("startsOn", optionalDate(row["startsOn"])),
    ...optional("endsOn", optionalDate(row["endsOn"])),
    ...optional("noticeDeadline", optionalDate(row["noticeDeadline"])),
    ...optional("signatureRequestId", optionalText(row["signatureRequestId"])),
    ...optional("signedAt", optionalInstant(row["signedAt"])),
    ...optional("terminatedAt", optionalInstant(row["terminatedAt"])),
    ...optional("terminationReason", optionalText(row["terminationReason"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function obligationOf(value: unknown, fn: string): ContractObligation {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    contractId: textOf(row["contractId"]),
    title: textOf(row["title"]),
    status: enumOrThrow(
      row["status"],
      OBLIGATION_STATUSES,
      "obligation status",
    ),
    overdue: row["overdue"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("description", optionalText(row["description"])),
    ...optional("dueOn", optionalDate(row["dueOn"])),
    ...optional("ownerId", optionalText(row["ownerId"])),
    ...optional("completedAt", optionalInstant(row["completedAt"])),
    ...optional("completedBy", optionalText(row["completedBy"])),
  };
}

/** The attrs object create_contract and update_contract read. */
function attrsOf(input: ContractChanges<object>): Record<string, unknown> {
  const attrs: Record<string, unknown> = {};

  const set = (key: string, value: unknown): void => {
    if (value !== undefined) {
      attrs[key] = value;
    }
  };

  set("title", input.title);
  set("description", input.description);
  set("counterpartyType", input.counterparty?.type);
  set("counterpartyId", input.counterparty?.id);
  set("ownerId", input.ownerId);
  set("value", input.value === undefined ? undefined : amountText(input.value));
  set("currency", input.value?.currency);
  set("startsOn", input.startsOn?.toString());
  set("endsOn", input.endsOn?.toString());
  set("autoRenew", input.autoRenew);
  set("renewalMonths", input.renewalMonths);
  set("noticeDays", input.noticeDays);

  return attrs;
}

/** The `contracts` SQL module as typed calls. */
export function createContracts<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ContractsOptions<S>): Contracts<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(options.fields, "contract fields");

  const one = (fn: string) => (value: unknown) => contractOf(value, fn);

  const obligation = (fn: string) => (value: unknown) =>
    obligationOf(value, fn);

  const listContracts = (
    tenant: string | null,
    list: ContractListOptions,
  ): AsyncResult<readonly Contract<F>[]> =>
    call(
      "list_contracts",
      {
        tenant,
        status: list.status ?? null,
        counterparty_type: list.counterparty?.type ?? null,
        counterparty_id: list.counterparty?.id ?? null,
        owner_id: list.ownerId ?? null,
        renewing_before: list.renewingBefore?.toString() ?? null,
        before: instantArg(list.before) ?? null,
        before_id: list.beforeId ?? null,
        page_size: list.pageSize ?? null,
      },
      (value) =>
        recordsOf(value, "list_contracts").map((row) =>
          contractOf(row, "list_contracts"),
        ),
    ).andThen(fields.rows);

  const contracts = entityList<Contract, RequiredTenantOption>({
    entity: "contract",
    surface: contractListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_contracts",
    rowOf: (row, fn) => contractOf(row, fn),
  });

  const obligationList = entityList<ContractObligation, RequiredTenantOption>({
    entity: "contract obligation",
    surface: obligationListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_contract_obligations",
    rowOf: (row, fn) => obligationOf(row, fn),
  });

  const coverage = (fn: string) => (value: unknown) => coverageOf(value, fn);

  const entitlementArgs = (
    query: EntitlementQuery,
  ): Record<string, unknown> => ({
    tenant: query.organizationId,
    subject_type: query.subject?.type ?? null,
    subject_id: query.subject?.id ?? null,
    asset_id: query.assetId ?? null,
    at: instantArg(query.at) ?? null,
  });

  const client: Contracts<F> = {
    resolveEntitlement: (query) =>
      call(
        "resolve_entitlement",
        { ...entitlementArgs(query), line: query.line ?? null },
        (value) => entitlementOf(value, "resolve_entitlement"),
      ),
    entitlementPrice: (query) =>
      call(
        "entitlement_price",
        {
          ...entitlementArgs(query),
          line: query.line,
          list_price: query.listPrice.amount.toString(),
          currency: query.listPrice.currency,
          override: query.override ?? null,
        },
        (value) =>
          priceOf(value, "entitlement_price", query.listPrice.currency),
      ),
    saveCoverage: ({ organizationId, input, coverageId }) =>
      call(
        "save_contract_coverage",
        {
          tenant: organizationId,
          attrs: coverageAttrs(input),
          coverage_id: coverageId ?? null,
        },
        coverage("save_contract_coverage"),
      ),
    reviseCoverage: (coverageId) =>
      call(
        "revise_contract_coverage",
        { coverage_id: coverageId },
        coverage("revise_contract_coverage"),
      ),
    approveCoverage: (coverageId) =>
      call(
        "approve_contract_coverage",
        { coverage_id: coverageId },
        coverage("approve_contract_coverage"),
      ),
    activateCoverage: (coverageId) =>
      call(
        "activate_contract_coverage",
        { coverage_id: coverageId },
        coverage("activate_contract_coverage"),
      ),
    grantWarranty: (input) =>
      call(
        "grant_warranty",
        {
          tenant: input.organizationId,
          asset_id: input.assetId,
          months: input.months,
          starts_on: input.startsOn?.toString() ?? null,
          attrs: {
            ...(input.slaPolicyId === undefined
              ? {}
              : { slaPolicyId: input.slaPolicyId }),
            ...(input.label === undefined ? {} : { label: input.label }),
          },
        },
        coverage("grant_warranty"),
      ),
    coverages: (input) =>
      call(
        "list_contract_coverages",
        {
          tenant: input.organizationId,
          contract_id: input.contractId ?? null,
          asset_id: input.assetId ?? null,
          status: input.status ?? null,
          page_size: input.pageSize ?? null,
        },
        (value) =>
          recordsOf(value, "list_contract_coverages").map((row) =>
            coverageOf(row, "list_contract_coverages"),
          ),
      ),
    page: (page) =>
      contracts
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    facets: contracts.facets,
    count: contracts.count,
    obligationPage: obligationList.page,
    obligationFacets: obligationList.facets,
    obligationCount: obligationList.count,
    create: ({ organizationId, input }) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          call(
            "create_contract",
            {
              tenant: organizationId,
              attrs: attrsOf(input),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            one("create_contract"),
          ).andThen(fields.row),
        ),
    fromQuote: ({ quoteId, input = {} }) =>
      call(
        "contract_from_quote",
        { quote: quoteId, attrs: attrsOf(input) },
        one("contract_from_quote"),
      ).andThen(fields.row),
    update: ({ contractId, changes }) =>
      fields
        .args(changes.fields)
        .andThen((checked) =>
          call(
            "update_contract",
            {
              contract_id: contractId,
              attrs: attrsOf(changes),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            one("update_contract"),
          ).andThen(fields.row),
        ),
    transition: ({ contractId, action, reason }) =>
      call(
        "transition_contract",
        { contract_id: contractId, action, reason: reason ?? null },
        one("transition_contract"),
      ).andThen(fields.row),
    sendForSignature: ({ contractId, input }) =>
      call(
        "send_contract_for_signature",
        {
          contract_id: contractId,
          signers: input.signers,
          sign_order: input.signOrder ?? "parallel",
          message: input.message ?? null,
        },
        one("send_contract_for_signature"),
      ).andThen(fields.row),
    get: (contractId) =>
      call(
        "get_contract",
        { contract_id: contractId },
        one("get_contract"),
      ).andThen(fields.row),
    list: ({ organizationId, ...list }) => listContracts(organizationId, list),
    forCounterparty: ({ counterparty, ...list }) =>
      listContracts(null, { ...list, counterparty }),
    runRenewals: (asOf) =>
      call(
        "run_contract_renewals",
        { as_of: asOf?.toString() ?? null },
        (value) => {
          const row = recordOf(value, "run_contract_renewals");

          return {
            renewed: numberOf(row["renewed"]),
            expired: numberOf(row["expired"]),
          };
        },
      ),
    saveObligation: ({ contractId, input }) =>
      call(
        "upsert_contract_obligation",
        {
          contract_id: contractId,
          title: input.title,
          due_on: input.dueOn?.toString() ?? null,
          owner_id: input.ownerId ?? null,
          description: input.description ?? null,
          obligation_id: input.obligationId ?? null,
        },
        obligation("upsert_contract_obligation"),
      ),
    setObligationStatus: ({ obligationId, status }) =>
      call(
        "set_contract_obligation_status",
        { obligation_id: obligationId, status },
        obligation("set_contract_obligation_status"),
      ),
    deleteObligation: (obligationId) =>
      call(
        "delete_contract_obligation",
        { obligation_id: obligationId },
        obligation("delete_contract_obligation"),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "contracts",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

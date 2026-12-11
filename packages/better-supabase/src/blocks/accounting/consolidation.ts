import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { AccountType } from "./accounting.ts";

import { bigintOf, plainDateOf } from "../../core/block-helpers.ts";
import { isRecord } from "../../core/guards.ts";
import {
  enumOrThrow,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { ACCOUNT_TYPES, maybe, many, optional } from "./decode.ts";

/** Which rate a translated balance uses. */
export type ConsolidationRateType = "average" | "closing" | "historical";

const RATE_TYPES: readonly ConsolidationRateType[] = [
  "average",
  "closing",
  "historical",
];

/** How an organization consolidates. */
export interface AccountingConsolidationSettings {
  readonly organizationId: string;
  readonly presentationCurrency: string;
  /** The equity account that takes the translation difference. */
  readonly translationAccountId?: string;
  /** The rate type each account type translates at. */
  readonly rateTypes: Readonly<Record<string, ConsolidationRateType>>;
  readonly updatedAt: Temporal.Instant;
}

/** An entity kept in the books through the `entity` and `affiliate` dimensions. */
export interface AccountingEntity {
  readonly id: string;
  readonly organizationId: string;
  /** The value of the entity and affiliate dimensions. */
  readonly code: string;
  readonly name: string;
  /** The currency the entity keeps its books in. */
  readonly currency: string;
  readonly legalEntityId?: string;
  readonly createdAt: Temporal.Instant;
}

/** The accounts an entity books intercompany balances on. */
export interface InterentityAccounts {
  readonly organizationId: string;
  readonly entity: string;
  /** Absent for the entity's default for every counterparty. */
  readonly counterparty?: string;
  readonly dueFromAccountId: string;
  readonly dueToAccountId: string;
}

/** An intercompany charge booked in two entities. */
export interface InterentityLink {
  readonly id: string;
  readonly fromEntity: string;
  readonly toEntity: string;
  readonly fromEntryId: string;
  readonly toEntryId: string;
  /** Minor units of `currency`. */
  readonly amount: bigint;
  readonly currency: string;
}

/** What `postInterentity` takes. */
export interface InterentityInput {
  readonly organizationId: string;
  readonly journalId: string;
  readonly entryDate: Temporal.PlainDate;
  /** The entity that charges. */
  readonly fromEntity: string;
  /** The entity that is charged. */
  readonly toEntity: string;
  /** Minor units of `currency`, above zero. */
  readonly amount: bigint;
  readonly currency: string;
  /** The account the charging entity credits, such as intercompany revenue. */
  readonly fromAccountId: string;
  /** The account the charged entity debits, such as intercompany expense. */
  readonly toAccountId: string;
  readonly memo?: string;
  readonly reference?: string;
}

/** A consolidation rate: one unit of `base` costs `rate` units of `quote`. */
export interface ConsolidationRate {
  readonly base: string;
  readonly quote: string;
  readonly asOf: Temporal.PlainDate;
  readonly rateType: ConsolidationRateType;
  /** A decimal string. */
  readonly rate: string;
}

/** The entities whose books consolidate together. */
export interface ConsolidationGroup {
  readonly id: string;
  readonly code: string;
  readonly name: string;
  readonly members: readonly string[];
}

/** One entity's balance on an account, in its currency and translated. */
export interface ConsolidationLine {
  readonly entity: string;
  readonly currency: string;
  readonly accountId: string;
  readonly code: string;
  readonly name: string;
  readonly type: AccountType;
  /** The counterparty entity, for an intercompany line. */
  readonly affiliate?: string;
  readonly rateType: ConsolidationRateType;
  readonly rate: string;
  /** Debit positive, minor units of the entity's currency. */
  readonly local: bigint;
  /** Debit positive, minor units of the presentation currency. */
  readonly translated: bigint;
}

/** What `consolidate` returns. Nothing is posted. */
export interface ConsolidationReport {
  readonly groupCode?: string;
  readonly presentationCurrency: string;
  readonly since?: Temporal.PlainDate;
  readonly until: Temporal.PlainDate;
  /** Lines of an entity in a currency it doesn't keep its books in, left out. */
  readonly skippedLines: number;
  readonly lines: readonly ConsolidationLine[];
  /** The intercompany lines removed from the consolidated balances. */
  readonly eliminated: readonly {
    readonly entity: string;
    readonly affiliate: string;
    readonly accountId: string;
    readonly code: string;
    readonly name: string;
    readonly type: AccountType;
    readonly translated: bigint;
  }[];
  /**
   * The net of each pair of entities' intercompany lines, in presentation
   * currency.
   */
  readonly pairs: readonly {
    readonly entities: readonly [string, string];
    readonly residual: bigint;
  }[];
  /**
   * Account balances after elimination, plus nothing for the translation
   * account.
   */
  readonly consolidated: readonly {
    readonly accountId: string;
    readonly code: string;
    readonly name: string;
    readonly type: AccountType;
    readonly amount: bigint;
  }[];
  readonly translationDifference: {
    readonly accountId?: string;
    /** What restates the entities' balanced books at the rates used. */
    readonly amount: bigint;
    readonly entities: readonly {
      readonly entity: string;
      readonly amount: bigint;
    }[];
  };
  /** The net of every removed intercompany line. */
  readonly eliminationResidual: bigint;
  /**
   * What the translation account takes so the consolidated balances sum to
   * zero.
   */
  readonly translationAccountAmount: bigint;
}

/** Entities, intercompany postings and consolidation of an organization's books. */
export interface AccountingConsolidation {
  /**
   * Sets the presentation currency, the translation account and the rate type
   * per account type, and adds the `entity` and `affiliate` dimensions. Needs
   * `accounting.manage`.
   */
  setupConsolidation(input: {
    organizationId: string;
    presentationCurrency: string;
    translationAccountId?: string;
    rateTypes?: Readonly<Partial<Record<AccountType, ConsolidationRateType>>>;
  }): AsyncResult<AccountingConsolidationSettings>;
  /** The settings, or `undefined` before `setupConsolidation`. */
  consolidationSettings(
    organizationId: string,
  ): AsyncResult<AccountingConsolidationSettings | undefined>;
  /** Adds or changes an entity. Needs `accounting.manage`. */
  saveEntity(input: {
    organizationId: string;
    code: string;
    name: string;
    currency: string;
    legalEntityId?: string;
  }): AsyncResult<AccountingEntity>;
  entities(organizationId: string): AsyncResult<readonly AccountingEntity[]>;
  /** Sets an entity's due-from and due-to accounts, for one counterparty or all. */
  setInterentityAccounts(input: {
    organizationId: string;
    entity: string;
    counterparty?: string;
    dueFromAccountId: string;
    dueToAccountId: string;
  }): AsyncResult<InterentityAccounts>;
  interentityAccounts(
    organizationId: string,
  ): AsyncResult<readonly InterentityAccounts[]>;
  /**
   * Books an intercompany charge in both entities in one transaction and links
   * the two entries. Needs `accounting.post`.
   */
  postInterentity(input: InterentityInput): AsyncResult<InterentityLink>;
  interentityLinks(input: {
    organizationId: string;
    entity?: string;
  }): AsyncResult<readonly InterentityLink[]>;
  /** Stores a consolidation rate, replacing one of the same pair, type and date. */
  setConsolidationRate(input: {
    organizationId: string;
    base: string;
    quote: string;
    asOf: Temporal.PlainDate;
    rateType: ConsolidationRateType;
    rate: string;
  }): AsyncResult<ConsolidationRate>;
  consolidationRates(input: {
    organizationId: string;
    since?: Temporal.PlainDate;
    until?: Temporal.PlainDate;
  }): AsyncResult<readonly ConsolidationRate[]>;
  /** Saves a group of entities that consolidate together. */
  saveConsolidationGroup(input: {
    organizationId: string;
    code: string;
    name: string;
    members: readonly string[];
  }): AsyncResult<ConsolidationGroup>;
  consolidationGroups(
    organizationId: string,
  ): AsyncResult<readonly ConsolidationGroup[]>;
  /**
   * Translates each entity's balances, removes the intercompany lines and
   * returns the consolidated balances and the translation difference. Posts
   * nothing. Needs `accounting.consolidate`.
   */
  consolidate(input: {
    organizationId: string;
    groupCode?: string;
    since?: Temporal.PlainDate;
    until?: Temporal.PlainDate;
  }): AsyncResult<ConsolidationReport>;
}

function settingsOf(
  value: unknown,
  fn: string,
): AccountingConsolidationSettings {
  const row = recordOf(value, fn);
  const types = isRecord(row["rateTypes"]) ? row["rateTypes"] : {};

  return {
    organizationId: textOf(row["organizationId"]),
    presentationCurrency: textOf(row["presentationCurrency"]),
    rateTypes: Object.fromEntries(
      Object.entries(types).map(([type, rate]) => [
        type,
        enumOrThrow(rate, RATE_TYPES, "rate type"),
      ]),
    ),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional(
      "translationAccountId",
      optionalText(row["translationAccountId"]),
    ),
  };
}

function entityOf(value: unknown, fn: string): AccountingEntity {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    code: textOf(row["code"]),
    name: textOf(row["name"]),
    currency: textOf(row["currency"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("legalEntityId", optionalText(row["legalEntityId"])),
  };
}

function accountsOf(value: unknown, fn: string): InterentityAccounts {
  const row = recordOf(value, fn);

  return {
    organizationId: textOf(row["organizationId"]),
    entity: textOf(row["entity"]),
    dueFromAccountId: textOf(row["dueFromAccountId"]),
    dueToAccountId: textOf(row["dueToAccountId"]),
    ...optional("counterparty", optionalText(row["counterparty"])),
  };
}

function linkOf(value: unknown, fn: string): InterentityLink {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["linkId"] ?? row["id"]),
    fromEntity: textOf(row["fromEntity"]),
    toEntity: textOf(row["toEntity"]),
    fromEntryId: textOf(row["fromEntryId"]),
    toEntryId: textOf(row["toEntryId"]),
    amount: bigintOf(row["amount"], "amount"),
    currency: textOf(row["currency"]),
  };
}

function rateOf(value: unknown, fn: string): ConsolidationRate {
  const row = recordOf(value, fn);

  return {
    base: textOf(row["base"]),
    quote: textOf(row["quote"]),
    asOf: plainDateOf(row["asOf"], "asOf"),
    rateType: enumOrThrow(row["rateType"], RATE_TYPES, "rate type"),
    rate: textOf(row["rate"]),
  };
}

function groupOf(value: unknown, fn: string): ConsolidationGroup {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    code: textOf(row["code"]),
    name: textOf(row["name"]),
    members: (Array.isArray(row["members"]) ? row["members"] : []).map(
      (member) => textOf(member),
    ),
  };
}

function lineOf(value: unknown): ConsolidationLine {
  const row = recordOf(value, "consolidate_accounting");

  return {
    entity: textOf(row["entity"]),
    currency: textOf(row["currency"]),
    accountId: textOf(row["accountId"]),
    code: textOf(row["code"]),
    name: textOf(row["name"]),
    type: enumOrThrow(row["type"], ACCOUNT_TYPES, "account type"),
    rateType: enumOrThrow(row["rateType"], RATE_TYPES, "rate type"),
    rate: textOf(row["rate"]),
    local: bigintOf(row["local"], "local"),
    translated: bigintOf(row["translated"], "translated"),
    ...optional("affiliate", optionalText(row["affiliate"])),
  };
}

function reportOf(value: unknown): ConsolidationReport {
  const row = recordOf(value, "consolidate_accounting");

  const difference = recordOf(
    row["translationDifference"],
    "consolidate_accounting",
  );

  const since = optionalText(row["since"]);

  return {
    presentationCurrency: textOf(row["presentationCurrency"]),
    until: plainDateOf(row["until"], "until"),
    lines: recordsOf(row["lines"], "consolidate_accounting").map(lineOf),
    eliminated: recordsOf(row["eliminated"], "consolidate_accounting").map(
      (item) => ({
        entity: textOf(item["entity"]),
        affiliate: textOf(item["affiliate"]),
        accountId: textOf(item["accountId"]),
        code: textOf(item["code"]),
        name: textOf(item["name"]),
        type: enumOrThrow(item["type"], ACCOUNT_TYPES, "account type"),
        translated: bigintOf(item["translated"], "translated"),
      }),
    ),
    pairs: recordsOf(row["pairs"], "consolidate_accounting").map((item) => {
      const entities = Array.isArray(item["entities"]) ? item["entities"] : [];

      return {
        entities: [String(entities[0]), String(entities[1])] as const,
        residual: bigintOf(item["residual"], "residual"),
      };
    }),
    consolidated: recordsOf(row["consolidated"], "consolidate_accounting").map(
      (item) => ({
        accountId: textOf(item["accountId"]),
        code: textOf(item["code"]),
        name: textOf(item["name"]),
        type: enumOrThrow(item["type"], ACCOUNT_TYPES, "account type"),
        amount: bigintOf(item["amount"], "amount"),
      }),
    ),
    translationDifference: {
      amount: bigintOf(difference["amount"], "amount"),
      entities: recordsOf(difference["entities"], "consolidate_accounting").map(
        (item) => ({
          entity: textOf(item["entity"]),
          amount: bigintOf(item["amount"], "amount"),
        }),
      ),
      ...optional("accountId", optionalText(difference["accountId"])),
    },
    eliminationResidual: bigintOf(
      row["eliminationResidual"],
      "eliminationResidual",
    ),
    translationAccountAmount: bigintOf(
      row["translationAccountAmount"],
      "translationAccountAmount",
    ),
    skippedLines: Number(row["skippedLines"] ?? 0),
    ...optional("groupCode", optionalText(row["groupCode"])),
    ...optional(
      "since",
      since === undefined ? undefined : plainDateOf(since, "since"),
    ),
  };
}

export function accountingConsolidation(
  call: BlockCall,
): AccountingConsolidation {
  return {
    setupConsolidation: ({
      organizationId,
      presentationCurrency,
      translationAccountId,
      rateTypes,
    }) =>
      call(
        "setup_accounting_consolidation",
        {
          tenant: organizationId,
          presentation_currency: presentationCurrency,
          translation_account_id: translationAccountId ?? null,
          rate_types: rateTypes ?? null,
        },
        (value) => settingsOf(value, "setup_accounting_consolidation"),
      ),
    consolidationSettings: (organizationId) =>
      call(
        "get_accounting_consolidation",
        { tenant: organizationId },
        maybe("get_accounting_consolidation", settingsOf),
      ),
    saveEntity: ({ organizationId, code, name, currency, legalEntityId }) =>
      call(
        "upsert_accounting_entity",
        {
          tenant: organizationId,
          code,
          name,
          currency,
          legal_entity_id: legalEntityId ?? null,
        },
        (value) => entityOf(value, "upsert_accounting_entity"),
      ),
    entities: (organizationId) =>
      call(
        "list_accounting_entities",
        { tenant: organizationId },
        many("list_accounting_entities", entityOf),
      ),
    setInterentityAccounts: ({
      organizationId,
      entity,
      counterparty,
      dueFromAccountId,
      dueToAccountId,
    }) =>
      call(
        "set_accounting_interentity_accounts",
        {
          tenant: organizationId,
          entity,
          counterparty: counterparty ?? null,
          due_from_account_id: dueFromAccountId,
          due_to_account_id: dueToAccountId,
        },
        (value) => accountsOf(value, "set_accounting_interentity_accounts"),
      ),
    interentityAccounts: (organizationId) =>
      call(
        "list_accounting_interentity_accounts",
        { tenant: organizationId },
        many("list_accounting_interentity_accounts", accountsOf),
      ),
    postInterentity: (input) =>
      call(
        "post_interentity",
        {
          tenant: input.organizationId,
          journal_id: input.journalId,
          entry_date: input.entryDate.toString(),
          from_entity: input.fromEntity,
          to_entity: input.toEntity,
          amount: input.amount.toString(),
          currency: input.currency,
          from_account_id: input.fromAccountId,
          to_account_id: input.toAccountId,
          memo: input.memo ?? null,
          reference: input.reference ?? null,
        },
        (value) => linkOf(value, "post_interentity"),
      ),
    interentityLinks: ({ organizationId, entity }) =>
      call(
        "list_accounting_interentity_links",
        { tenant: organizationId, entity: entity ?? null },
        many("list_accounting_interentity_links", linkOf),
      ),
    setConsolidationRate: ({
      organizationId,
      base,
      quote,
      asOf,
      rateType,
      rate,
    }) =>
      call(
        "set_accounting_consolidation_rate",
        {
          tenant: organizationId,
          base,
          quote,
          as_of: asOf.toString(),
          rate_type: rateType,
          rate,
        },
        (value) => rateOf(value, "set_accounting_consolidation_rate"),
      ),
    consolidationRates: ({ organizationId, since, until }) =>
      call(
        "list_accounting_consolidation_rates",
        {
          tenant: organizationId,
          since: since?.toString() ?? null,
          until: until?.toString() ?? null,
        },
        many("list_accounting_consolidation_rates", rateOf),
      ),
    saveConsolidationGroup: ({ organizationId, code, name, members }) =>
      call(
        "upsert_accounting_consolidation_group",
        { tenant: organizationId, code, name, members },
        (value) => groupOf(value, "upsert_accounting_consolidation_group"),
      ),
    consolidationGroups: (organizationId) =>
      call(
        "list_accounting_consolidation_groups",
        { tenant: organizationId },
        many("list_accounting_consolidation_groups", groupOf),
      ),
    consolidate: ({ organizationId, groupCode, since, until }) =>
      call(
        "consolidate_accounting",
        {
          tenant: organizationId,
          group_code: groupCode ?? null,
          since: since?.toString() ?? null,
          until: until?.toString() ?? null,
        },
        reportOf,
      ),
  };
}

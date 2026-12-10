import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";

import { bigintOf } from "../../core/block-helpers.ts";
import {
  enumOrThrow,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { many, maybe, numberOf, optional, textRecord } from "./decode.ts";

/**
 * A dimensions filter of a report or an allocation. A string is an exact value;
 * `{ rollup: code }` also matches every value below `code`.
 */
export type DimensionFilter = Readonly<
  Record<string, string | { readonly rollup: string }>
>;

/** Where a default dimension value comes from. */
export type DimensionDefaultSource = "account" | "party" | "dimension_value";

/** Reads a dimensions filter back, keeping its `{ rollup }` values. */
export function dimensionFilterOf(value: unknown): DimensionFilter {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return {};
  }

  return Object.fromEntries(
    Object.entries(value).flatMap(
      ([key, item]): [string, DimensionFilter[string]][] => {
        if (typeof item === "string") {
          return [[key, item]];
        }

        const rollup = isRecord(item) ? item["rollup"] : undefined;

        return typeof rollup === "string" ? [[key, { rollup }]] : [];
      },
    ),
  );
}

export const DEFAULT_SOURCES: readonly DimensionDefaultSource[] = [
  "account",
  "party",
  "dimension_value",
];

/** What a dimension rule applies to. */
export type DimensionRuleScope = "account" | "account_type";

export const RULE_SCOPES: readonly DimensionRuleScope[] = [
  "account",
  "account_type",
];

/** How a rule treats a dimension on a line. */
export type DimensionRuleMode = "code_mandatory" | "same_code" | "no_code";

export const RULE_MODES: readonly DimensionRuleMode[] = [
  "code_mandatory",
  "same_code",
  "no_code",
];

/** How an allocation weighs its targets. */
export type AllocationBasis = "percentage" | "statistical";

export const BASES: readonly AllocationBasis[] = ["percentage", "statistical"];

export interface AccountingDimensionDefault {
  readonly id: string;
  readonly organizationId: string;
  readonly sourceKind: DimensionDefaultSource;
  /** The account, party or dimension value id. */
  readonly sourceKey: string;
  readonly dimensionId: string;
  readonly valueId: string;
  /** Lower wins when two sources default the same dimension. */
  readonly priority: number;
}

export interface AccountingDimensionRule {
  readonly id: string;
  readonly organizationId: string;
  readonly scopeKind: DimensionRuleScope;
  /** The account id, or the account type. */
  readonly scopeKey: string;
  readonly dimensionId: string;
  readonly mode: DimensionRuleMode;
  /** The only value a `same_code` rule allows. */
  readonly valueId?: string;
}

export interface AccountingDimensionBlock {
  readonly dimensionA: string;
  readonly codeA: string;
  readonly dimensionB: string;
  readonly codeB: string;
}

export interface AccountingAllocationTarget {
  readonly valueId: string;
  readonly code: string;
  /** A percentage or a statistical weight such as square meters, as a decimal. */
  readonly weight: string;
}

export interface AccountingAllocationRule {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly sourceAccountId: string;
  readonly sourceDimensions: Readonly<Record<string, string>>;
  readonly dimensionId: string;
  readonly basis: AllocationBasis;
  readonly active: boolean;
  readonly targets: readonly AccountingAllocationTarget[];
}

export interface AccountingAllocationRun {
  readonly id: string;
  readonly organizationId: string;
  readonly ruleId: string;
  readonly periodId: string;
  /** Missing when there was nothing to allocate. */
  readonly entryId?: string;
  /** Minor units of the functional currency. */
  readonly amount: bigint;
  /** True on a second run for the same rule and period, which books nothing. */
  readonly alreadyRun?: boolean;
}

/**
 * The accounting client's calls for dimension hierarchies, rules and
 * allocations.
 */
export interface AccountingDimensions {
  /**
   * Puts a dimension value under another value of the same dimension, or at the
   * top when `parentValueId` is missing. Needs `accounting.manage`.
   */
  setDimensionValueParent(input: {
    valueId: string;
    parentValueId?: string | undefined;
  }): AsyncResult<{
    readonly id: string;
    readonly dimensionId: string;
    readonly dimensionKey: string;
    readonly code: string;
    readonly parentId?: string;
  }>;
  /**
   * Sets the value a source gives a line that omits the dimension. A missing
   * `valueCode` removes the default and returns `undefined`. Needs
   * `accounting.manage`.
   */
  saveDimensionDefault(input: {
    organizationId: string;
    sourceKind: DimensionDefaultSource;
    sourceKey: string;
    dimensionKey: string;
    valueCode?: string | undefined;
    priority?: number | undefined;
  }): AsyncResult<AccountingDimensionDefault | undefined>;
  dimensionDefaults(
    organizationId: string,
  ): AsyncResult<readonly AccountingDimensionDefault[]>;
  /**
   * Requires (`code_mandatory`), fixes (`same_code`) or forbids (`no_code`) a
   * dimension on an account or an account type, checked when an entry posts. A
   * missing `mode` removes the rule. Needs `accounting.manage`.
   */
  saveDimensionRule(input: {
    organizationId: string;
    scopeKind: DimensionRuleScope;
    scopeKey: string;
    dimensionKey: string;
    mode?: DimensionRuleMode | undefined;
    valueCode?: string | undefined;
  }): AsyncResult<AccountingDimensionRule | undefined>;
  dimensionRules(
    organizationId: string,
  ): AsyncResult<readonly AccountingDimensionRule[]>;
  /**
   * Blocks (default) or allows a line that carries both values. Needs
   * `accounting.manage`.
   */
  saveDimensionBlock(input: {
    organizationId: string;
    dimensionA: string;
    codeA: string;
    dimensionB: string;
    codeB: string;
    blocked?: boolean | undefined;
  }): AsyncResult<AccountingDimensionBlock & { readonly blocked: boolean }>;
  dimensionBlocks(
    organizationId: string,
  ): AsyncResult<readonly AccountingDimensionBlock[]>;
  /** Adds or changes an allocation rule. Needs `accounting.manage`. */
  saveAllocationRule(input: {
    organizationId: string;
    name: string;
    sourceAccountId: string;
    dimensionKey: string;
    targets: readonly { readonly code: string; readonly weight: number }[];
    sourceDimensions?: Readonly<Record<string, string>> | undefined;
    basis?: AllocationBasis | undefined;
    active?: boolean | undefined;
    ruleId?: string | undefined;
  }): AsyncResult<AccountingAllocationRule>;
  allocationRules(
    organizationId: string,
  ): AsyncResult<readonly AccountingAllocationRule[]>;
  allocationRuns(input: {
    organizationId: string;
    ruleId?: string | undefined;
  }): AsyncResult<readonly AccountingAllocationRun[]>;
  /**
   * Books the allocation of one period, once: a second call returns the first
   * run with `alreadyRun`. Needs `accounting.post`.
   */
  runAllocation(input: {
    ruleId: string;
    periodId: string;
    journalId?: string | undefined;
  }): AsyncResult<AccountingAllocationRun>;
}

const defaultOf = (value: unknown, fn: string): AccountingDimensionDefault => {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    sourceKind: enumOrThrow(
      row["sourceKind"],
      DEFAULT_SOURCES,
      "default source",
    ),
    sourceKey: textOf(row["sourceKey"]),
    dimensionId: textOf(row["dimensionId"]),
    valueId: textOf(row["valueId"]),
    priority: numberOf(row["priority"]),
  };
};

const ruleOf = (value: unknown, fn: string): AccountingDimensionRule => {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    scopeKind: enumOrThrow(row["scopeKind"], RULE_SCOPES, "rule scope"),
    scopeKey: textOf(row["scopeKey"]),
    dimensionId: textOf(row["dimensionId"]),
    mode: enumOrThrow(row["mode"], RULE_MODES, "rule mode"),
    ...optional("valueId", optionalText(row["valueId"])),
  };
};

const blockOf = (value: unknown, fn: string): AccountingDimensionBlock => {
  const row = recordOf(value, fn);

  return {
    dimensionA: textOf(row["dimensionA"]),
    codeA: textOf(row["codeA"]),
    dimensionB: textOf(row["dimensionB"]),
    codeB: textOf(row["codeB"]),
  };
};

const allocationOf = (value: unknown, fn: string): AccountingAllocationRule => {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    sourceAccountId: textOf(row["sourceAccountId"]),
    sourceDimensions: textRecord(row["sourceDimensions"]),
    dimensionId: textOf(row["dimensionId"]),
    basis: enumOrThrow(row["basis"], BASES, "allocation basis"),
    active: row["active"] === true,
    targets: recordsOf(row["targets"] ?? [], fn).map((item) => ({
      valueId: textOf(item["valueId"]),
      code: textOf(item["code"]),
      weight: textOf(item["weight"]),
    })),
  };
};

const runOf = (value: unknown, fn: string): AccountingAllocationRun => {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ruleId: textOf(row["ruleId"]),
    periodId: textOf(row["periodId"]),
    amount: bigintOf(row["amount"], "amount"),
    ...optional("entryId", optionalText(row["entryId"])),
    ...optional(
      "alreadyRun",
      typeof row["alreadyRun"] === "boolean" ? row["alreadyRun"] : undefined,
    ),
  };
};

/**
 * The dimension hierarchy, default, rule and allocation calls over the
 * accounting client's `call`.
 */
export function accountingDimensions(call: BlockCall): AccountingDimensions {
  return {
    setDimensionValueParent: ({ valueId, parentValueId }) =>
      call(
        "set_accounting_dimension_value_parent",
        { value_id: valueId, parent_value_id: parentValueId ?? null },
        (value) => {
          const row = recordOf(value, "set_accounting_dimension_value_parent");

          return {
            id: textOf(row["id"]),
            dimensionId: textOf(row["dimensionId"]),
            dimensionKey: textOf(row["dimensionKey"]),
            code: textOf(row["code"]),
            ...optional("parentId", optionalText(row["parentId"])),
          };
        },
      ),
    saveDimensionDefault: (input) =>
      call(
        "upsert_accounting_dimension_default",
        {
          tenant: input.organizationId,
          source_kind: input.sourceKind,
          source_key: input.sourceKey,
          dimension_key: input.dimensionKey,
          value_code: input.valueCode ?? null,
          priority: input.priority ?? null,
        },
        maybe("upsert_accounting_dimension_default", defaultOf),
      ),
    dimensionDefaults: (organizationId) =>
      call(
        "list_accounting_dimension_defaults",
        { tenant: organizationId },
        many("list_accounting_dimension_defaults", defaultOf),
      ),
    saveDimensionRule: (input) =>
      call(
        "upsert_accounting_dimension_rule",
        {
          tenant: input.organizationId,
          scope_kind: input.scopeKind,
          scope_key: input.scopeKey,
          dimension_key: input.dimensionKey,
          mode: input.mode ?? null,
          value_code: input.valueCode ?? null,
        },
        maybe("upsert_accounting_dimension_rule", ruleOf),
      ),
    dimensionRules: (organizationId) =>
      call(
        "list_accounting_dimension_rules",
        { tenant: organizationId },
        many("list_accounting_dimension_rules", ruleOf),
      ),
    saveDimensionBlock: (input) =>
      call(
        "upsert_accounting_dimension_block",
        {
          tenant: input.organizationId,
          dimension_a: input.dimensionA,
          code_a: input.codeA,
          dimension_b: input.dimensionB,
          code_b: input.codeB,
          blocked: input.blocked ?? true,
        },
        (value) => ({
          ...blockOf(value, "upsert_accounting_dimension_block"),
          blocked:
            recordOf(value, "upsert_accounting_dimension_block")["blocked"] ===
            true,
        }),
      ),
    dimensionBlocks: (organizationId) =>
      call(
        "list_accounting_dimension_blocks",
        { tenant: organizationId },
        many("list_accounting_dimension_blocks", blockOf),
      ),
    saveAllocationRule: (input) =>
      call(
        "upsert_accounting_allocation_rule",
        {
          tenant: input.organizationId,
          name: input.name,
          source_account_id: input.sourceAccountId,
          dimension_key: input.dimensionKey,
          targets: input.targets.map((target) => ({
            code: target.code,
            weight: target.weight,
          })),
          source_dimensions: input.sourceDimensions ?? {},
          basis: input.basis ?? "statistical",
          active: input.active ?? true,
          rule_id: input.ruleId ?? null,
        },
        (value) => allocationOf(value, "upsert_accounting_allocation_rule"),
      ),
    allocationRules: (organizationId) =>
      call(
        "list_accounting_allocation_rules",
        { tenant: organizationId },
        many("list_accounting_allocation_rules", allocationOf),
      ),
    allocationRuns: ({ organizationId, ruleId }) =>
      call(
        "list_accounting_allocation_runs",
        { tenant: organizationId, rule_id: ruleId ?? null },
        many("list_accounting_allocation_runs", runOf),
      ),
    runAllocation: ({ ruleId, periodId, journalId }) =>
      call(
        "run_accounting_allocation",
        { rule_id: ruleId, period_id: periodId, journal_id: journalId ?? null },
        (value) => runOf(value, "run_accounting_allocation"),
      ),
  };
}

import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { AccountRole, AccountType } from "./accounting.ts";

import { recordOf, recordsOf, requiredInstant, textOf } from "../shared.ts";

/**
 * The Referentiegrootboekschema (RGS) is the Dutch standard chart of accounts.
 * An RGS code starts with `B` (balance sheet) or `W` (profit and loss) and
 * continues with letters that name the position, such as `BLimBan` for bank
 * balances.
 *
 * This file carries a small representative subset, enough to suggest a first
 * mapping and to check a code's side. It is not the reference list: the full
 * list changes with every RGS release, so a mapping accepts any well-formed
 * code and the organization keeps the list it files with.
 */
export interface RgsReference {
  readonly code: string;
  /** The Dutch name. */
  readonly name: string;
  readonly side: "balance" | "result";
}

export const RGS_REFERENCE: readonly RgsReference[] = [
  { code: "BIva", name: "Immateriële vaste activa", side: "balance" },
  { code: "BMva", name: "Materiële vaste activa", side: "balance" },
  { code: "BFva", name: "Financiële vaste activa", side: "balance" },
  { code: "BVrd", name: "Voorraden", side: "balance" },
  { code: "BVor", name: "Vorderingen", side: "balance" },
  { code: "BVorDeb", name: "Debiteuren", side: "balance" },
  { code: "BVorBtw", name: "Te vorderen omzetbelasting", side: "balance" },
  { code: "BLim", name: "Liquide middelen", side: "balance" },
  { code: "BLimBan", name: "Bank", side: "balance" },
  { code: "BLimKas", name: "Kas", side: "balance" },
  { code: "BEiv", name: "Eigen vermogen", side: "balance" },
  { code: "BLas", name: "Langlopende schulden", side: "balance" },
  { code: "BSch", name: "Kortlopende schulden", side: "balance" },
  { code: "BSchCre", name: "Crediteuren", side: "balance" },
  {
    code: "BSchBep",
    name: "Belastingen en premies sociale verzekeringen",
    side: "balance",
  },
  { code: "BSchBepBtw", name: "Verschuldigde omzetbelasting", side: "balance" },
  { code: "BSchOvr", name: "Overlopende passiva", side: "balance" },
  { code: "WOmz", name: "Netto-omzet", side: "result" },
  { code: "WKpr", name: "Kostprijs van de omzet", side: "result" },
  { code: "WPer", name: "Personeelskosten", side: "result" },
  { code: "WAfs", name: "Afschrijvingen", side: "result" },
  { code: "WBed", name: "Overige bedrijfskosten", side: "result" },
  { code: "WFbe", name: "Financiële baten en lasten", side: "result" },
  { code: "WBel", name: "Belastingen over het resultaat", side: "result" },
];

const RGS_CODE_PATTERN = /^[BW][A-Za-z]{2,29}$/;

/**
 * Whether a string has the shape of an RGS code: `B` or `W` and 2 to 29
 * letters.
 */
export const isRgsCode = (code: string): boolean => RGS_CODE_PATTERN.test(code);

/** The reference entry of a code, if it is in the subset. */
export const rgsReferenceOf = (code: string): RgsReference | undefined =>
  RGS_REFERENCE.find((item) => item.code === code);

/** Whether a code is on the balance sheet or in the profit and loss. */
export function rgsSide(code: string): "balance" | "result" | undefined {
  if (!RGS_CODE_PATTERN.test(code)) {
    return undefined;
  }

  return code.startsWith("B") ? "balance" : "result";
}

const BY_ROLE: Readonly<Partial<Record<AccountRole, string>>> = {
  bank: "BLimBan",
  receivable: "BVorDeb",
  payable: "BSchCre",
  revenue: "WOmz",
  cogs: "WKpr",
  inventory: "BVrd",
  work_in_progress: "BVrd",
  tax_payable: "BSchBepBtw",
  tax_receivable: "BVorBtw",
  deferred_revenue: "BSchOvr",
  retained_earnings: "BEiv",
  fx_gain: "WFbe",
  fx_loss: "WFbe",
  fixed_asset: "BMva",
  accumulated_depreciation: "BMva",
  depreciation_expense: "WAfs",
  expense: "WBed",
};

const BY_SUBTYPE: Readonly<Record<string, string>> = {
  bank: "BLimBan",
  cash: "BLimKas",
  receivable: "BVorDeb",
  inventory: "BVrd",
  fixed_asset: "BMva",
  payable: "BSchCre",
  tax: "BSchBep",
  current_liability: "BSch",
  long_term_liability: "BLas",
  equity: "BEiv",
  revenue: "WOmz",
  cogs: "WKpr",
  operating_expense: "WBed",
  other_expense: "WBed",
  other_income: "WFbe",
};

const BY_TYPE: Readonly<Record<AccountType, string | undefined>> = {
  asset: undefined,
  liability: undefined,
  equity: "BEiv",
  income: "WOmz",
  expense: "WBed",
};

/**
 * A first guess at the RGS code of an account, from its role, then its subtype,
 * then its type. A suspense account gets none: it should be empty, not mapped.
 * A suggestion is a starting point for a person to confirm.
 */
export function suggestRgsCode(account: {
  readonly type: AccountType;
  readonly subtype?: string | undefined;
  readonly roles: readonly AccountRole[];
}): RgsReference | undefined {
  if (account.roles.includes("suspense")) {
    return undefined;
  }

  const role = account.roles
    .map((item) => BY_ROLE[item])
    .find((code) => code !== undefined);

  const code =
    role ??
    (account.subtype === undefined ? undefined : BY_SUBTYPE[account.subtype]) ??
    BY_TYPE[account.type];

  return code === undefined ? undefined : rgsReferenceOf(code);
}

/** One account's RGS code. */
export interface RgsMapping {
  readonly organizationId: string;
  readonly accountId: string;
  readonly accountCode: string;
  readonly accountName: string;
  readonly rgsCode: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** One change of the mapping: name the account by id or by code. */
export interface RgsMappingInput {
  readonly accountId?: string;
  readonly accountCode?: string;
  /** The RGS code, or `null` to clear the account's code. */
  readonly rgsCode: string | null;
}

/** The RGS mapping of the chart of accounts. */
export interface AccountingRgs {
  /**
   * Sets or clears the RGS codes of accounts in one call, all or nothing, and
   * returns every mapping. A code starts with `B` or `W` and has 2 to 29
   * letters. Needs `accounting.manage`.
   */
  saveRgsMappings(input: {
    organizationId: string;
    mappings: readonly RgsMappingInput[];
  }): AsyncResult<readonly RgsMapping[]>;
  /** Every mapping, by account code. */
  rgsMappings(organizationId: string): AsyncResult<readonly RgsMapping[]>;
}

function mappingOf(value: unknown, fn: string): RgsMapping {
  const row = recordOf(value, fn);

  return {
    organizationId: textOf(row["organizationId"]),
    accountId: textOf(row["accountId"]),
    accountCode: textOf(row["accountCode"]),
    accountName: textOf(row["accountName"]),
    rgsCode: textOf(row["rgsCode"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

export function accountingRgs(call: BlockCall): AccountingRgs {
  const list = (fn: string) => (value: unknown) =>
    recordsOf(value, fn).map((row) => mappingOf(row, fn));

  return {
    saveRgsMappings: ({ organizationId, mappings }) =>
      call(
        "set_accounting_rgs_mappings",
        {
          tenant: organizationId,
          mappings: mappings.map((item) => ({
            ...(item.accountId === undefined
              ? {}
              : { accountId: item.accountId }),
            ...(item.accountCode === undefined
              ? {}
              : { accountCode: item.accountCode }),
            rgsCode: item.rgsCode,
          })),
        },
        list("set_accounting_rgs_mappings"),
      ),
    rgsMappings: (organizationId) =>
      call(
        "list_accounting_rgs_mappings",
        { tenant: organizationId },
        list("list_accounting_rgs_mappings"),
      ),
  };
}

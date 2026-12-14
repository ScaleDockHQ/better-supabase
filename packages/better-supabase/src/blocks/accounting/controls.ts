import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  AccountNormalSide,
  AccountRole,
  AccountType,
} from "./accounting.ts";

import {
  enumOrThrow,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { ACCOUNT_ROLES, ACCOUNT_TYPES, dateOf } from "./decode.ts";
import { rgsSide, suggestRgsCode } from "./rgs.ts";

/**
 * Control rules to run before a VAT return and before the year-end close. Each
 * finding has a severity and a fix action a screen or an agent can offer. The
 * rules are pure functions over a snapshot of the books, so a rule is tested
 * without a database; `accounting.controls` reads the snapshot from
 * `accounting_control_snapshot` and runs them.
 */

export type ControlScope = "vat_return" | "year_end";

export type ControlSeverity = "error" | "warning";

export type ControlCode =
  | "ACCOUNTING_ACCOUNT_UNMAPPED"
  | "ACCOUNTING_RGS_SIDE_MISMATCH"
  | "ACCOUNTING_SUSPENSE_NOT_ZERO"
  | "ACCOUNTING_VAT_NOT_RECONCILED"
  | "ACCOUNTING_BANK_NEGATIVE"
  | "ACCOUNTING_JOURNAL_UNBALANCED"
  | "ACCOUNTING_POSTING_IN_CLOSED_PERIOD"
  | "ACCOUNTING_DRAFT_ENTRIES";

/** What a person or an agent can do about a finding. */
export type ControlFix =
  | {
      readonly action: "map_account_to_rgs";
      readonly accountId: string;
      readonly suggestedCode?: string;
    }
  | {
      readonly action: "remap_account_to_rgs";
      readonly accountId: string;
      readonly suggestedCode?: string;
    }
  | { readonly action: "clear_suspense"; readonly accountId: string }
  | { readonly action: "review_vat_postings"; readonly difference: bigint }
  | { readonly action: "review_bank_account"; readonly accountId: string }
  | { readonly action: "correct_entry"; readonly entryId: string }
  | { readonly action: "reopen_period"; readonly periodId: string }
  | { readonly action: "post_or_delete_drafts"; readonly count: number };

export interface ControlFinding {
  readonly code: ControlCode;
  readonly severity: ControlSeverity;
  readonly message: string;
  readonly subject?: {
    readonly type: "account" | "entry" | "period";
    readonly id: string;
    readonly label?: string;
  };
  /** The amount at issue in minor units, or a count for drafts. */
  readonly amount?: bigint;
  readonly fix: ControlFix;
}

export interface ControlAccount {
  readonly id: string;
  readonly code: string;
  readonly name: string;
  readonly type: AccountType;
  readonly subtype?: string | undefined;
  readonly normalSide: AccountNormalSide;
  readonly roles: readonly AccountRole[];
  readonly rgsCode?: string | undefined;
  readonly active: boolean;
  /** Whether any posted line sits on the account. */
  readonly used: boolean;
  /** Debits less credits of posted entries up to the end of the range. */
  readonly balance: bigint;
}

export interface ControlSnapshot {
  readonly since: Temporal.PlainDate;
  readonly until: Temporal.PlainDate;
  readonly accounts: readonly ControlAccount[];
  /** Entries whose debits and credits differ. */
  readonly unbalancedEntries: readonly {
    readonly id: string;
    readonly number?: string;
    readonly entryDate: Temporal.PlainDate;
    readonly status: string;
    readonly debit: bigint;
    readonly credit: bigint;
  }[];
  /** Posted entries whose period was already closed when they were posted. */
  readonly lateEntries: readonly {
    readonly id: string;
    readonly number?: string;
    readonly entryDate: Temporal.PlainDate;
    readonly postedAt: Temporal.Instant;
    readonly periodId: string;
    readonly closedAt: Temporal.Instant;
  }[];
  readonly draftEntries: number;
  /**
   * The net tax of the period by the tax report, and the net credit movement of
   * the tax accounts (payable plus receivable) in the same period. Missing when
   * the books have no tax codes to reconcile.
   */
  readonly vat?: {
    readonly reportNetTax: bigint;
    readonly ledgerNetTax: bigint;
  };
}

export interface ControlsInput {
  readonly scope: ControlScope;
  readonly snapshot: ControlSnapshot;
  /** A VAT difference up to this many minor units still reconciles. Default 0. */
  readonly tolerance?: bigint;
}

export interface ControlsResult {
  readonly scope: ControlScope;
  readonly since: Temporal.PlainDate;
  readonly until: Temporal.PlainDate;
  /** Errors first, then warnings, each in the order of the rules. */
  readonly findings: readonly ControlFinding[];
  readonly errors: number;
  readonly warnings: number;
  /** True when there is no error. Warnings do not fail a run. */
  readonly passed: boolean;
}

const label = (account: ControlAccount): string =>
  `${account.code} ${account.name}`;

const absolute = (value: bigint): bigint => (value < 0n ? -value : value);

const isBank = (account: ControlAccount): boolean =>
  account.roles.includes("bank") ||
  account.subtype === "bank" ||
  account.subtype === "cash";

/** Runs every control rule over the snapshot. */
export function runControls(input: ControlsInput): ControlsResult {
  const { scope, snapshot } = input;
  const yearEnd = scope === "year_end";
  const findings: ControlFinding[] = [];
  const active = snapshot.accounts.filter((account) => account.active);

  for (const account of active) {
    if (account.used && account.rgsCode === undefined) {
      const suggestion = suggestRgsCode(account);

      findings.push({
        code: "ACCOUNTING_ACCOUNT_UNMAPPED",
        severity: yearEnd ? "error" : "warning",
        message: `Account ${label(account)} has postings and no RGS code.`,
        subject: { type: "account", id: account.id, label: label(account) },
        fix: {
          action: "map_account_to_rgs",
          accountId: account.id,
          ...(suggestion ? { suggestedCode: suggestion.code } : {}),
        },
      });
    }
  }

  for (const account of active) {
    const side =
      account.rgsCode === undefined ? undefined : rgsSide(account.rgsCode);

    const balanceSheet =
      account.type === "asset" ||
      account.type === "liability" ||
      account.type === "equity";

    if (side !== undefined && (side === "balance") !== balanceSheet) {
      const suggestion = suggestRgsCode(account);

      findings.push({
        code: "ACCOUNTING_RGS_SIDE_MISMATCH",
        severity: "warning",
        message: `Account ${label(account)} is a ${account.type} account but its RGS code ${account.rgsCode} is on the ${side === "balance" ? "balance sheet" : "profit and loss"}.`,
        subject: { type: "account", id: account.id, label: label(account) },
        fix: {
          action: "remap_account_to_rgs",
          accountId: account.id,
          ...(suggestion ? { suggestedCode: suggestion.code } : {}),
        },
      });
    }
  }

  for (const account of active) {
    if (account.roles.includes("suspense") && account.balance !== 0n) {
      findings.push({
        code: "ACCOUNTING_SUSPENSE_NOT_ZERO",
        severity: "error",
        message: `Suspense account ${label(account)} holds ${account.balance} and should be empty.`,
        subject: { type: "account", id: account.id, label: label(account) },
        amount: account.balance,
        fix: { action: "clear_suspense", accountId: account.id },
      });
    }
  }

  if (snapshot.vat) {
    const difference = snapshot.vat.ledgerNetTax - snapshot.vat.reportNetTax;

    if (absolute(difference) > (input.tolerance ?? 0n)) {
      findings.push({
        code: "ACCOUNTING_VAT_NOT_RECONCILED",
        severity: "error",
        message: `The VAT accounts moved ${snapshot.vat.ledgerNetTax} in the period and the tax report says ${snapshot.vat.reportNetTax}.`,
        amount: difference,
        fix: { action: "review_vat_postings", difference },
      });
    }
  }

  for (const account of active) {
    if (
      isBank(account) &&
      account.normalSide === "debit" &&
      account.balance < 0n
    ) {
      findings.push({
        code: "ACCOUNTING_BANK_NEGATIVE",
        severity: "warning",
        message: `Bank account ${label(account)} is overdrawn by ${-account.balance}.`,
        subject: { type: "account", id: account.id, label: label(account) },
        amount: account.balance,
        fix: { action: "review_bank_account", accountId: account.id },
      });
    }
  }

  for (const entry of snapshot.unbalancedEntries) {
    findings.push({
      code: "ACCOUNTING_JOURNAL_UNBALANCED",
      severity: "error",
      message: `Entry ${entry.number ?? entry.id} has debits of ${entry.debit} and credits of ${entry.credit}.`,
      subject: {
        type: "entry",
        id: entry.id,
        ...(entry.number ? { label: entry.number } : {}),
      },
      amount: absolute(entry.debit - entry.credit),
      fix: { action: "correct_entry", entryId: entry.id },
    });
  }

  for (const entry of snapshot.lateEntries) {
    findings.push({
      code: "ACCOUNTING_POSTING_IN_CLOSED_PERIOD",
      severity: "error",
      message: `Entry ${entry.number ?? entry.id} dated ${entry.entryDate.toString()} was posted after its period closed.`,
      subject: {
        type: "entry",
        id: entry.id,
        ...(entry.number ? { label: entry.number } : {}),
      },
      fix: { action: "reopen_period", periodId: entry.periodId },
    });
  }

  if (snapshot.draftEntries > 0) {
    findings.push({
      code: "ACCOUNTING_DRAFT_ENTRIES",
      severity: yearEnd ? "error" : "warning",
      message: `${snapshot.draftEntries} draft ${snapshot.draftEntries === 1 ? "entry is" : "entries are"} dated in the range and not in the books yet.`,
      amount: BigInt(snapshot.draftEntries),
      fix: { action: "post_or_delete_drafts", count: snapshot.draftEntries },
    });
  }

  const ordered = [
    ...findings.filter((item) => item.severity === "error"),
    ...findings.filter((item) => item.severity === "warning"),
  ];

  const errors = ordered.filter((item) => item.severity === "error").length;

  return {
    scope,
    since: snapshot.since,
    until: snapshot.until,
    findings: ordered,
    errors,
    warnings: ordered.length - errors,
    passed: errors === 0,
  };
}

/** Runs the control rules over the books of a range. */
export interface AccountingControls {
  /**
   * Runs the controls before a VAT return (`vat_return`) or the year-end close
   * (`year_end`) over `since` to `until`. Errors block the filing or the close;
   * warnings advise. Every finding names a fix action. Needs
   * `accounting.read`.
   */
  controls(input: {
    organizationId: string;
    scope: ControlScope;
    since: Temporal.PlainDate;
    until: Temporal.PlainDate;
    /** A VAT difference up to this many minor units still reconciles. Default 0. */
    tolerance?: bigint;
  }): AsyncResult<ControlsResult>;
}

const NORMAL_SIDES: readonly AccountNormalSide[] = ["debit", "credit"];

const amount = (value: unknown): bigint => BigInt(textOf(value ?? "0"));

function snapshotOf(value: unknown, fn: string): ControlSnapshot {
  const row = recordOf(value, fn);
  const vat = isRecord(row["vat"]) ? row["vat"] : undefined;

  return {
    since: dateOf(row["since"]),
    until: dateOf(row["until"]),
    accounts: recordsOf(row["accounts"], fn).map((item) => {
      const subtype = optionalText(item["subtype"]);
      const rgsCode = optionalText(item["rgsCode"]);

      return {
        id: textOf(item["id"]),
        code: textOf(item["code"]),
        name: textOf(item["name"]),
        type: enumOrThrow(item["type"], ACCOUNT_TYPES, "account type"),
        normalSide: enumOrThrow(
          item["normalSide"],
          NORMAL_SIDES,
          "normal side",
        ),
        roles: (Array.isArray(item["roles"]) ? item["roles"] : []).map((role) =>
          enumOrThrow(role, ACCOUNT_ROLES, "account role"),
        ),
        active: item["active"] !== false,
        used: item["used"] === true,
        balance: amount(item["balance"]),
        ...(subtype ? { subtype } : {}),
        ...(rgsCode ? { rgsCode } : {}),
      };
    }),
    unbalancedEntries: recordsOf(row["unbalancedEntries"], fn).map((item) => {
      const number = optionalText(item["number"]);

      return {
        id: textOf(item["id"]),
        entryDate: dateOf(item["entryDate"]),
        status: textOf(item["status"]),
        debit: amount(item["debit"]),
        credit: amount(item["credit"]),
        ...(number ? { number } : {}),
      };
    }),
    lateEntries: recordsOf(row["lateEntries"], fn).map((item) => {
      const number = optionalText(item["number"]);

      return {
        id: textOf(item["id"]),
        entryDate: dateOf(item["entryDate"]),
        postedAt: requiredInstant(item["postedAt"], "postedAt"),
        periodId: textOf(item["periodId"]),
        closedAt: requiredInstant(item["closedAt"], "closedAt"),
        ...(number ? { number } : {}),
      };
    }),
    draftEntries: Number(row["draftEntries"] ?? 0),
    ...(vat
      ? {
          vat: {
            reportNetTax: amount(vat["reportNetTax"]),
            ledgerNetTax: amount(vat["ledgerNetTax"]),
          },
        }
      : {}),
  };
}

export function accountingControlsClient(call: BlockCall): AccountingControls {
  return {
    controls: ({ organizationId, scope, since, until, tolerance }) =>
      call(
        "accounting_control_snapshot",
        {
          tenant: organizationId,
          since: since.toString(),
          until: until.toString(),
        },
        (value) => snapshotOf(value, "accounting_control_snapshot"),
      ).map((snapshot) =>
        runControls({
          scope,
          snapshot,
          ...(tolerance === undefined ? {} : { tolerance }),
        }),
      ),
  };
}

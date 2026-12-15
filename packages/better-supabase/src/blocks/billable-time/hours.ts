import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RecordRef } from "../../schema/types.ts";

import { temporal } from "../../core/temporal-required.ts";
import {
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** A prepaid hours card (strippenkaart) with the hours it has left. */
export interface HoursCard {
  readonly id: string;
  readonly organizationId: string;
  readonly subject?: RecordRef;
  readonly name: string;
  /** The hours the customer bought, as text with two decimals. */
  readonly hours: string;
  readonly usedSeconds: number;
  /** Seconds left. Never below zero: a debit that would overdraw is refused. */
  readonly balanceSeconds: number;
  readonly expiresOn?: Temporal.PlainDate;
  readonly closedAt?: Temporal.Instant;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface HoursCardInput {
  /** The hours bought, above zero. */
  readonly hours: number;
  readonly name?: string;
  /** The customer record. Without it the card takes any entry. */
  readonly subject?: RecordRef;
  readonly expiresOn?: Temporal.PlainDate;
}

export interface HoursCardQuery {
  readonly subject?: RecordRef;
  /** Leave out closed and expired cards. */
  readonly openOnly?: boolean;
  readonly pageSize?: number;
}

export type HoursApprovalStatus = "pending" | "approved" | "rejected";

/** The customer's approval of hours before they are invoiced. */
export interface HoursApproval {
  readonly id: string;
  readonly organizationId: string;
  readonly subject?: RecordRef;
  readonly status: HoursApprovalStatus;
  readonly note?: string;
  readonly requestedBy?: string;
  readonly requestedAt: Temporal.Instant;
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly decisionNote?: string;
  readonly entryIds: readonly string[];
  readonly seconds: number;
}

export interface HoursApprovalInput {
  readonly entryIds: readonly string[];
  /** The customer record whose guests may answer. */
  readonly subject?: RecordRef;
  readonly note?: string;
}

/** The hours card and customer approval methods of the billable-time client. */
export interface BillableTimeHours {
  /** Sells an hours card. Needs `billable_time.manage`. */
  createHoursCard(input: HoursCardInput): AsyncResult<HoursCard>;
  /** The cards with their balances, newest first. Needs `billable_time.read`. */
  hoursCards(query?: HoursCardQuery): AsyncResult<readonly HoursCard[]>;
  /** Closes a card so it takes no more debits. Needs `billable_time.manage`. */
  closeHoursCard(cardId: string): AsyncResult<HoursCard>;
  /**
   * Debits entries from a card, once each. Fails with
   * `TIME_HOURS_CARD_EXHAUSTED` when the card lacks the hours. Needs
   * `billable_time.manage`.
   */
  debitHoursCard(input: {
    readonly cardId: string;
    readonly entryIds: readonly string[];
  }): AsyncResult<HoursCard>;
  /** Gives debited entries back to their cards. Needs `billable_time.manage`. */
  creditHoursCard(input: {
    readonly entryIds: readonly string[];
  }): AsyncResult<readonly HoursCard[]>;
  /**
   * Asks the customer to approve hours. Until they answer the entries stay out
   * of `invoice`. Needs `billable_time.invoice`.
   */
  requestHoursApproval(input: HoursApprovalInput): AsyncResult<HoursApproval>;
  /**
   * Answers an approval. A member needs `billable_time.approve`; a guest who
   * represents the approval's record answers through the portal.
   */
  decideHoursApproval(input: {
    readonly approvalId: string;
    readonly decision: "approved" | "rejected";
    readonly note?: string;
  }): AsyncResult<HoursApproval>;
  /** The approvals a caller may see, newest first. */
  hoursApprovals(query?: {
    readonly status?: HoursApprovalStatus;
    readonly pageSize?: number;
  }): AsyncResult<readonly HoursApproval[]>;
}

function refOf(row: Record<string, unknown>): RecordRef | undefined {
  const type = optionalText(row["subjectType"]);
  const id = optionalText(row["subjectId"]);

  return type === undefined || id === undefined ? undefined : { type, id };
}

function count(value: unknown, field: string): number {
  const number = Number(value);

  if (!Number.isInteger(number)) {
    throw new TypeError(`${field} is not an integer`);
  }

  return number;
}

function cardOf(value: unknown, fn: string): HoursCard {
  const row = recordOf(value, fn);
  const subject = refOf(row);
  const expires = optionalText(row["expiresOn"]);
  const closedAt = optionalInstant(row["closedAt"]);
  const createdBy = optionalText(row["createdBy"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    hours: textOf(row["hours"]),
    usedSeconds: count(row["usedSeconds"], "usedSeconds"),
    balanceSeconds: count(row["balanceSeconds"], "balanceSeconds"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(subject === undefined ? {} : { subject }),
    ...(expires === undefined
      ? {}
      : { expiresOn: temporal().PlainDate.from(expires) }),
    ...(closedAt === undefined ? {} : { closedAt }),
    ...(createdBy === undefined ? {} : { createdBy }),
  };
}

function approvalOf(value: unknown, fn: string): HoursApproval {
  const row = recordOf(value, fn);
  const subject = refOf(row);
  const note = optionalText(row["note"]);
  const requestedBy = optionalText(row["requestedBy"]);
  const decidedBy = optionalText(row["decidedBy"]);
  const decidedAt = optionalInstant(row["decidedAt"]);
  const decisionNote = optionalText(row["decisionNote"]);
  const entryIds = row["entryIds"];

  if (!Array.isArray(entryIds)) {
    throw new TypeError("entryIds is not a list");
  }

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    // SAFETY: the SQL check allows exactly these three statuses.
    status: textOf(row["status"]) as HoursApprovalStatus,
    requestedAt: requiredInstant(row["requestedAt"], "requestedAt"),
    entryIds: entryIds.map((id) => textOf(id)),
    seconds: count(row["seconds"], "seconds"),
    ...(subject === undefined ? {} : { subject }),
    ...(note === undefined ? {} : { note }),
    ...(requestedBy === undefined ? {} : { requestedBy }),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
    ...(decisionNote === undefined ? {} : { decisionNote }),
  };
}

/** The hours card and approval methods over a block call. */
export function hoursMethods(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): BillableTimeHours {
  return {
    createHoursCard: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_hours_card",
          {
            tenant: organizationId,
            attrs: {
              hours: input.hours,
              ...(input.name === undefined ? {} : { name: input.name }),
              ...(input.subject === undefined
                ? {}
                : {
                    subjectType: input.subject.type,
                    subjectId: input.subject.id,
                  }),
              ...(input.expiresOn === undefined
                ? {}
                : { expiresOn: input.expiresOn.toString() }),
            },
          },
          (value) => cardOf(value, "create_hours_card"),
        ),
      ),
    hoursCards: (query = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_hours_cards",
          {
            tenant: organizationId,
            subject_type: query.subject?.type ?? null,
            subject_id: query.subject?.id ?? null,
            open_only: query.openOnly ?? false,
            page_size: query.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_hours_cards").map((row) =>
              cardOf(row, "list_hours_cards"),
            ),
        ),
      ),
    closeHoursCard: (cardId) =>
      call("close_hours_card", { card_id: cardId }, (value) =>
        cardOf(value, "close_hours_card"),
      ),
    debitHoursCard: ({ cardId, entryIds }) =>
      call(
        "debit_hours_card",
        { card_id: cardId, entry_ids: entryIds },
        (value) => cardOf(value, "debit_hours_card"),
      ),
    creditHoursCard: ({ entryIds }) =>
      tenant().andThen((organizationId) =>
        call(
          "credit_hours_card",
          { tenant: organizationId, entry_ids: entryIds },
          (value) =>
            recordsOf(value, "credit_hours_card").map((row) =>
              cardOf(row, "credit_hours_card"),
            ),
        ),
      ),
    requestHoursApproval: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "request_hours_approval",
          {
            tenant: organizationId,
            attrs: {
              entryIds: input.entryIds,
              ...(input.subject === undefined
                ? {}
                : {
                    subjectType: input.subject.type,
                    subjectId: input.subject.id,
                  }),
              ...(input.note === undefined ? {} : { note: input.note }),
            },
          },
          (value) => approvalOf(value, "request_hours_approval"),
        ),
      ),
    decideHoursApproval: ({ approvalId, decision, note }) =>
      call(
        "decide_hours_approval",
        { approval_id: approvalId, decision, note: note ?? null },
        (value) => approvalOf(value, "decide_hours_approval"),
      ),
    hoursApprovals: (query = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_hours_approvals",
          {
            tenant: organizationId,
            status: query.status ?? null,
            page_size: query.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_hours_approvals").map((row) =>
              approvalOf(row, "list_hours_approvals"),
            ),
        ),
      ),
  };
}

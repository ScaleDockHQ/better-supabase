import type { Money } from "../../commerce/money.ts";
import type {
  ParsedBankAccount,
  ParsedBankStatement,
  ParsedBankTransaction,
} from "./statement.ts";

import { negateMoney, parseMoney } from "../../commerce/money.ts";
import { belgianIban, formatOgm, isOgm } from "./references.ts";

const IBAN = /^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/;
const BBAN = /^\d{12}$/;

/** `slice` for the 1-based, inclusive positions the CODA guide uses. */
const at = (line: string, from: number, to: number): string =>
  line.slice(from - 1, to);

/** DDMMYY as YYYY-MM-DD; `undefined` for an empty or zero date. */
function dateOf(ddmmyy: string): string | undefined {
  const value = ddmmyy.trim();

  if (!/^\d{6}$/.test(value) || value === "000000") {
    return undefined;
  }

  return `20${value.slice(4)}-${value.slice(2, 4)}-${value.slice(0, 2)}`;
}

/** The amount of a 15 digit field with three decimals, in `currency`. */
function amountOf(digits: string, currency: string): Money {
  const value = digits.trim();

  if (!/^\d{15}$/.test(value)) {
    throw new TypeError(`Not a CODA amount: "${digits}"`);
  }

  const whole = value.slice(0, 12).replace(/^0+(?=\d)/, "");
  const fraction = value.slice(12).replace(/0+$/, "");

  return parseMoney(fraction === "" ? whole : `${whole}.${fraction}`, currency);
}

/** The IBAN of a counterparty or account field, from an IBAN or a Belgian BBAN. */
function ibanOf(field: string): string | undefined {
  const value = field.trim().split(/\s+/)[0]?.toUpperCase() ?? "";

  if (IBAN.test(value)) {
    return value;
  }

  return BBAN.test(value) ? belgianIban(value) : undefined;
}

function accountOf(line: string): ParsedBankAccount {
  const structure = at(line, 2, 2);

  const currency =
    (structure === "0" ? at(line, 19, 21) : at(line, 40, 42)).trim() || "EUR";

  if (structure === "0") {
    const bban = at(line, 6, 17).trim();
    const iban = BBAN.test(bban) ? belgianIban(bban) : undefined;

    return iban === undefined
      ? { identification: bban, currency }
      : { iban, currency };
  }

  const number = (structure === "2" ? at(line, 6, 21) : at(line, 6, 39)).trim();
  const iban = ibanOf(number);

  return iban === undefined
    ? { identification: number, currency }
    : { iban, currency };
}

interface Movement {
  readonly sequence: string;
  readonly detail: string;
  readonly amount: Money;
  readonly valueOn?: string;
  readonly bookedOn?: string;
  structured?: string;
  free: string;
  counterpartyIban?: string;
  counterpartyName?: string;
}

interface Statement {
  readonly account: ParsedBankAccount;
  readonly paperSequence: string;
  readonly opening: Money;
  readonly openedOn?: string;
  closing?: Money;
  closedOn?: string;
  readonly movements: Movement[];
}

const signed = (amount: Money, sign: string): Money =>
  sign === "1" ? negateMoney(amount) : amount;

/** The structured communication of record 2.1, as a bank prints it. */
function structuredOf(line: string): string | undefined {
  const type = at(line, 63, 65);
  const message = at(line, 66, 77);

  if (!/^\d{12}$/.test(message)) {
    return undefined;
  }

  return type === "101" && isOgm(message) ? formatOgm(message) : message;
}

function movementOf(line: string, currency: string): Movement {
  const structured = at(line, 62, 62) === "1";
  const message = structured ? structuredOf(line) : undefined;
  const value = dateOf(at(line, 48, 53));
  const booked = dateOf(at(line, 116, 121));

  return {
    sequence: at(line, 3, 6),
    detail: at(line, 7, 10),
    amount: signed(amountOf(at(line, 33, 47), currency), at(line, 32, 32)),
    ...(value ? { valueOn: value } : {}),
    ...(booked ? { bookedOn: booked } : {}),
    ...(message ? { structured: message } : {}),
    free: structured ? "" : at(line, 63, 115).trim(),
  };
}

function statementsOf(text: string): Statement[] {
  const statements: Statement[] = [];
  let current: Statement | undefined;
  let movement: Movement | undefined;
  let header = false;

  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trimEnd();

    if (line === "") {
      continue;
    }

    switch (line.charAt(0)) {
      case "0": {
        header = true;
        break;
      }

      case "1": {
        const account = accountOf(line);
        const opening = amountOf(at(line, 44, 58), account.currency);
        const openedOn = dateOf(at(line, 59, 64));

        current = {
          account,
          paperSequence: at(line, 3, 5),
          opening: signed(opening, at(line, 43, 43)),
          ...(openedOn ? { openedOn } : {}),
          movements: [],
        };
        statements.push(current);
        movement = undefined;
        break;
      }

      case "2": {
        if (current === undefined) {
          throw new TypeError("A CODA movement comes before its old balance");
        }

        const part = line.charAt(1);

        if (part === "1") {
          movement = movementOf(line, current.account.currency);
          current.movements.push(movement);
        } else if (part === "2" && movement) {
          movement.free = `${movement.free} ${at(line, 11, 63).trim()}`.trim();
        } else if (part === "3" && movement) {
          const iban = ibanOf(at(line, 11, 44));
          const name = at(line, 48, 82).trim();
          const rest = at(line, 83, 125).trim();

          if (iban) {
            movement.counterpartyIban = iban;
          }

          if (name) {
            movement.counterpartyName = name;
          }

          if (rest && movement.structured === undefined) {
            movement.free = `${movement.free} ${rest}`.trim();
          }
        }

        break;
      }

      case "8": {
        if (current) {
          current.closing = signed(
            amountOf(at(line, 43, 57), current.account.currency),
            at(line, 42, 42),
          );

          const closedOn = dateOf(at(line, 58, 63));

          if (closedOn) {
            current.closedOn = closedOn;
          }
        }

        break;
      }

      default:
      // Records 3 (information), 4 (free message) and 9 (trailer) add nothing
      // the statement types carry.
    }
  }

  if (!header) {
    throw new TypeError("No CODA header record (0) in the text");
  }

  return statements;
}

function transactionOf(
  statement: Statement,
  movement: Movement,
): ParsedBankTransaction {
  const booked = movement.bookedOn ?? movement.valueOn ?? statement.closedOn;

  if (booked === undefined) {
    throw new TypeError("A CODA movement has no entry date or value date");
  }

  const remittance = movement.free.replaceAll(/\s+/g, " ").trim();

  return {
    // The entry date and the statement and movement numbers name a movement
    // the same way each time a bank delivers its statement again.
    externalId: `${booked}:${statement.paperSequence}:${movement.sequence}:${movement.detail}`,
    bookedOn: booked,
    amount: movement.amount,
    ...(movement.valueOn ? { valueOn: movement.valueOn } : {}),
    ...(movement.counterpartyName
      ? { counterpartyName: movement.counterpartyName }
      : {}),
    ...(movement.counterpartyIban
      ? { counterpartyIban: movement.counterpartyIban }
      : {}),
    ...(remittance ? { remittance } : {}),
    ...(movement.structured
      ? { structuredReference: movement.structured }
      : {}),
  };
}

/**
 * Reads a CODA file, the Belgian bank statement standard (version 2): one
 * statement per old balance record (1) and new balance record (8), with
 * movements (2.1) signed by their debit or credit code, the counterparty (2.3)
 * and the communication. A structured communication of type 101 is a Belgian
 * OGM and comes out as `+++123/4567/89012+++` in `structuredReference`, which
 * the banking block's matching compares with the invoice number; any other
 * structured type comes out as its 12 digits. `externalId` is the entry date,
 * statement number and movement number, so a statement delivered twice imports
 * once. Information records (3), free messages (4) and the trailer (9) are
 * skipped. Throws a `TypeError` for a file it can't read.
 */
export function parseCoda(text: string): ParsedBankStatement[] {
  const statements = statementsOf(text);

  if (statements.length === 0) {
    throw new TypeError("No CODA statement (old balance record 1) in the text");
  }

  return statements.map((statement) => {
    const transactions = statement.movements.map((movement) =>
      transactionOf(statement, movement),
    );

    const { account, closing, closedOn, openedOn, opening } = statement;

    return {
      format: "coda",
      account,
      reference: `${statement.paperSequence}@${closedOn ?? openedOn ?? "undated"}`,
      ...(openedOn ? { fromOn: openedOn } : {}),
      ...(closedOn ? { untilOn: closedOn } : {}),
      openingBalance: opening,
      ...(closing ? { closingBalance: closing } : {}),
      transactions,
    };
  });
}

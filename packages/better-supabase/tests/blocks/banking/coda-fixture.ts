/** Builds 128 character CODA records from the 1-based positions of the guide. */
export function record(fields: readonly (readonly [number, string])[]): string {
  const chars = Array.from({ length: 128 }, () => " ");

  for (const [position, value] of fields) {
    for (const [offset, char] of value.split("").entries()) {
      chars[position - 1 + offset] = char;
    }
  }

  return chars.join("");
}

const digits = (value: number, width: number): string =>
  String(value).padStart(width, "0");

export interface CodaMovement {
  readonly sequence: number;
  readonly detail?: number;
  /** In cents; negative is a debit. */
  readonly cents: number;
  readonly valueDate: string;
  readonly entryDate: string;
  /** Twelve digits of a structured communication, with its type. */
  readonly structured?: { readonly type: string; readonly message: string };
  readonly free?: string;
  readonly counterparty?: { readonly account: string; readonly name: string };
}

function movementRecords(move: CodaMovement, statement: number): string[] {
  const out = [
    record([
      [1, "21"],
      [3, digits(move.sequence, 4)],
      [7, digits(move.detail ?? 0, 4)],
      [11, `BANKREF${digits(move.sequence, 14)}`],
      [32, move.cents < 0 ? "1" : "0"],
      [33, digits(Math.abs(move.cents) * 10, 15)],
      [48, move.valueDate],
      [62, move.structured ? "1" : "0"],
      ...(move.structured
        ? ([
            [63, move.structured.type],
            [66, move.structured.message],
          ] as const)
        : ([[63, move.free ?? ""]] as const)),
      [116, move.entryDate],
      [122, digits(statement, 3)],
    ]),
  ];

  if (move.counterparty) {
    out.push(
      record([
        [1, "23"],
        [3, digits(move.sequence, 4)],
        [7, digits(move.detail ?? 0, 4)],
        [11, move.counterparty.account],
        [48, move.counterparty.name],
      ]),
    );
  }

  return out;
}

export interface CodaStatement {
  readonly paper: number;
  readonly iban: string;
  /** A Belgian account number: the record uses account structure 0. */
  readonly bban?: string;
  readonly openingCents: number;
  readonly openedOn: string;
  readonly closingCents: number;
  readonly closedOn: string;
  readonly movements: readonly CodaMovement[];
}

/** A CODA file: header, statements and trailer. */
export function codaFile(statements: readonly CodaStatement[]): string {
  const lines = [
    record([
      [1, "00000"],
      [6, "051026"],
      [12, "539"],
      [25, "0000000001"],
      [35, "ACME NV"],
      [128, "2"],
    ]),
  ];

  for (const statement of statements) {
    lines.push(
      record([
        [1, statement.bban ? "10" : "12"],
        [3, digits(statement.paper, 3)],
        ...(statement.bban
          ? ([
              [6, statement.bban],
              [19, "EUR"],
            ] as const)
          : ([
              [6, statement.iban],
              [40, "EUR"],
            ] as const)),
        [43, statement.openingCents < 0 ? "1" : "0"],
        [44, digits(Math.abs(statement.openingCents) * 10, 15)],
        [59, statement.openedOn],
        [65, "ACME NV"],
        [126, digits(statement.paper, 3)],
      ]),
      ...statement.movements.flatMap((move) =>
        movementRecords(move, statement.paper),
      ),
      record([
        [1, "8"],
        [2, digits(statement.paper, 3)],
        [5, statement.iban],
        [42, statement.closingCents < 0 ? "1" : "0"],
        [43, digits(Math.abs(statement.closingCents) * 10, 15)],
        [58, statement.closedOn],
      ]),
    );
  }

  lines.push(record([[1, "9"]]));

  return `${lines.join("\r\n")}\r\n`;
}

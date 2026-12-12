import type { BlockSqlContext } from "../context.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import { sqlIdent } from "../../core/template.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;

/** The phone columns of one subject type calls are linked to. */
export interface TelephonyParty {
  readonly subject: RegisteredSubject;
  /** The quoted phone columns, in the order they are tried. */
  readonly columns: readonly string[];
}

export interface TelephonyNames {
  readonly fn: (name: string) => string;
  readonly t: (table: string) => string;
  readonly c: (column: string) => string;
  readonly p: (column: string) => string;
  readonly read: string;
  readonly write: string;
  readonly manage: string;
  readonly parties: readonly TelephonyParty[];
}

function partyOf(
  type: string,
  value: unknown,
  subjects: readonly RegisteredSubject[],
): TelephonyParty {
  const where = `blocks.telephony.options.parties.${type}`;
  const subject = subjects.find((candidate) => candidate.type === type);

  if (subject?.tenant === undefined) {
    throw new TypeError(
      `${where}: the subject type must be in config.recordTypes with a tenant column`,
    );
  }

  const isObject =
    typeof value === "object" && value !== null && !Array.isArray(value);

  // SAFETY: an object checked above; `phone` is checked as it is read.
  const phone = isObject
    ? (value as { readonly phone?: unknown }).phone
    : undefined;

  const names = typeof phone === "string" ? [phone] : phone;

  if (
    !Array.isArray(names) ||
    names.length === 0 ||
    !names.every((name) => typeof name === "string" && COLUMN.test(name))
  ) {
    throw new TypeError(
      `${where}.phone must be a column name or a list of column names`,
    );
  }

  return { subject, columns: names.map((name: string) => sqlIdent(name)) };
}

/** The names, permissions and linked subject types telephony SQL is built from. */
export function telephonyNames(ctx: BlockSqlContext): TelephonyNames {
  const keys = moduleOperations("telephony");
  const option = ctx.option("parties");

  if (
    option !== undefined &&
    (typeof option !== "object" || option === null || Array.isArray(option))
  ) {
    throw new TypeError("blocks.telephony.options.parties must be an object");
  }

  const subjects = registeredSubjects(ctx.subjects, ctx.naming);

  return {
    fn: (name) => ctx.fn(name),
    t: (table) => ctx.table(table),
    c: (name) => ctx.col("calls", name),
    p: (name) => ctx.col("numbers", name),
    read: ctx.permission("read", keys.read),
    write: ctx.permission("write", keys.write),
    manage: ctx.permission("manage", keys.manage),
    parties: Object.entries(option ?? {}).map(([type, value]) =>
      partyOf(type, value, subjects),
    ),
  };
}
